"""Prediction selection, datums, harmonic curves and one-link NOAA offsets."""
from __future__ import annotations

import math
import hashlib
import json
from calendar import monthrange
from datetime import date, datetime, timezone
from dataclasses import dataclass
from collections.abc import Mapping, Sequence
from typing import Any, NoReturn, TypeVar, Callable
from .. import _errors as X
from .._enums import ExtremeType, CurrentEventType, PredictionMethod
from .._models import Station, freeze, _subordinate_offset_models
from ._astro import AstroTable, instant, utc, angle
from ._harmonic import Sum, DailySum, events, RAD, _unrounded_events
from ._results import (HeightPoint, Extreme, CurrentPoint, CurrentEvent, HeightSeries, ExtremeList, CurrentSeries,
                      CurrentEventList, DatumInfo, DatumLevel, Ranges, DatumSources, DatumPredictionBinding,
                      DatumDeclaration, DatumAlternativePath)


def _validate_offset_arguments(offset_id, set_id):
    if offset_id is not None and not isinstance(offset_id, str):
        raise X.InvalidArgumentError('offset_id must be a string')
    if offset_id is not None and set_id is not None:
        raise X.InvalidArgumentError('set_id and offset_id are mutually exclusive')


def _validate_all_sets(all_sets):
    if not isinstance(all_sets, bool):
        raise X.InvalidArgumentError('all_sets must be a boolean')


def _validate_astro_table_id(id):
    if id is not None and not isinstance(id, str):
        raise X.InvalidArgumentError('astro table id must be a string')


@dataclass
class _Context:
    station: Any
    constants: Any
    table: Any
    method: str = 'harmonic'
    reference: Any = None
    reference_bin: Any = None
    bin_number: Any = None
    offsets: Any = None
    selected_offset_id: Any = None
    total: Any = None
    minor: Any = None
    current_bin: Any = None
    sigma: float = 1.0
    datum_name: Any = None
    datum_kind: Any = None
    datum_uncertainty: Any = None
    datum_method: Any = None
    datum_flags: tuple[str, ...] = ()
    omitted: Any = None


def astro_table(release, id=None) -> AstroTable | None:
    release._check_open()
    _validate_astro_table_id(id)
    if id is None:
        id = next((c.raw.get('astro_table_id') for c in release.conventions if c.raw.get('astro_table_id')), None)
    if id is None:
        return None
    cached = release._astro_cache.get(id)
    if cached is not None:
        return cached
    raw = next((t for t in release._meta.get('astro_tables') or () if t.get('astro_table_id') == id), None)
    if raw is None:
        return None
    table = AstroTable(raw)
    release._astro_cache[id] = table
    return table


def _station(release, station):
    release._check_open()
    if isinstance(station, str):
        return release.require_station(station)
    if not isinstance(station, Station):
        raise X.InvalidArgumentError('station must be a Station or station id')
    # Resolve through this release, including effective recommendations.
    actual = release._active_station(station.station_id)
    if actual is None or actual.raw != station.raw:
        raise X.InvalidArgumentError('station is not from this release')
    return actual


def _options(set_id, datum=None, bin_number=None):
    if set_id is not None and not isinstance(set_id, str):
        raise X.InvalidArgumentError('set_id must be a string')
    if datum is not None and not isinstance(datum, str):
        raise X.InvalidArgumentError('datum must be a string')
    if bin_number is not None and (not isinstance(bin_number, int) or isinstance(bin_number, bool) or not 1 <= bin_number <= 2**53 - 1):
        raise X.InvalidArgumentError('bin_number must be an integer from 1 to 2^53 - 1')


_NO_STEP = object()

def _window(start, stop, step_s=_NO_STEP):
    start, stop = instant(start), instant(stop)
    if start > stop:
        raise X.InvalidArgumentError('start must not be after stop')
    if step_s is not _NO_STEP and (not isinstance(step_s, int) or isinstance(step_s, bool) or step_s <= 0):
        raise X.InvalidArgumentError('step_s must be a positive integer')
    return start, stop


def _licence_reading_disallowed(release, constants):
    fallback = constants.raw.get('fallback') or {}
    return release._commercial_only and release._commercial_basis == 'strict' and fallback.get('reason') == 'licence_reading'


def _chosen(release, station, set_id):
    if set_id is None:
        recommended = station.recommended_set
        if recommended is None or not _licence_reading_disallowed(release, recommended):
            return recommended
        if recommended.quantity is None:
            return None
        for status in ('ok', 'flagged'):
            for row in station.raw.get('constant_sets') or ():
                candidate = station.constant_set(row.get('set_id'))
                if (candidate is not None and candidate.quantity == recommended.quantity and candidate.qc_status == status
                        and candidate.licence.commercial_use is True and not _licence_reading_disallowed(release, candidate)):
                    return candidate
        return None
    constants = station.constant_set(set_id)
    if constants is None:
        raise X.InvalidArgumentError(f'set_id {set_id!r} is not a set of {station.station_id}')
    if release._commercial_only and (constants.licence.commercial_use is not True or _licence_reading_disallowed(release, constants)):
        raise X.InvalidArgumentError(f'commercial_only refuses set_id {set_id!r}')
    return constants


def _default_event_offset_id(station):
    """Eligible user-default events reuse the ordinary NOAA offset path and its guards."""
    constants = station.recommended_set
    offsets = station.raw.get('subordinate_offsets')
    if (station.type != 'subordinate' or constants is None or constants.source != 'fes2022'
            or constants.source_type != 'model' or constants.quantity != 'water_level'
            or constants.qc_status != 'flagged' or constants.raw.get('fallback') is None
            or not offsets or offsets.get('offset_id') is not None or offsets.get('vintage') is not None):
        return None
    return next((identity for identity, model in _subordinate_offset_models(station.raw).items()
                 if model is offsets), None)


def _table(release, constants):
    correction = constants.raw.get('astronomy_correction')
    if correction not in (None, 'source_daily_utc_noon') or (correction is not None and constants.quantity != 'water_level'):
        raise X.UnsupportedError('unsupported astronomy correction')
    convention = constants.convention
    if convention.v0_model != 'schureman_tcd' or convention.nodal_handling != 'f_u_at_prediction':
        raise X.UnsupportedConventionError(f'unsupported convention {convention.convention_id}')
    ident = convention.raw.get('astro_table_id') or ''
    table = astro_table(release, ident)
    if table is None:
        raise X.NoAstroTableError(f'release {release.datestamp} has no astro table "{ident}" for convention "{convention.convention_id}". Format 1.0 requires astro_tables when a convention uses f_u_at_prediction; this file was written before that revision or is invalid.')
    if (table._raw.get('v0_model') != convention.v0_model
            or (convention.raw.get('tables_sha256') is not None
                and convention.raw['tables_sha256'] != table._raw.get('tables_sha256'))):
        raise X.UnsupportedConventionError(f'astro table "{ident}" does not match convention "{convention.convention_id}"')
    return table


def _unavailable(missing) -> NoReturn:
    raise X.DatumUnavailableError(f'datum is missing {missing}', missing=missing)


def _published_model_anchor(station, constants, table, fields, epoch):
    """Find an accepted own-model tidal statistic over this publisher epoch."""
    model = constants.raw
    digest = hashlib.sha256(json.dumps(model, sort_keys=True, separators=(',', ':'),
                                       ensure_ascii=False, default=dict).encode()).hexdigest()
    try:
        first, last = (int(year) for year in epoch.split('-'))
        start, end = instant(datetime(first, 1, 1, tzinfo=timezone.utc)), instant(datetime(last + 1, 1, 1, tzinfo=timezone.utc))
    except (ValueError, TypeError, X.InvalidArgumentError):
        return None
    for key in ('MTL', 'MHW', 'MLW', 'MHHW', 'MLLW'):
        published = table.get(key)
        field = fields.get(key) or {}
        if (not isinstance(published, (int, float)) or isinstance(published, bool) or not math.isfinite(published)
                or field.get('name') != key or field.get('value') != published):
            continue
        method = ('sdk_harmonic_extremes_monthly_tidal_day_means_v1' if key in ('MHHW', 'MLLW')
                  else 'sdk_harmonic_extremes_event_means_v1')
        candidates = []
        for source in station.raw.get('source_records') or ():
            source_name = {'ticon': 'ticon-4', 'gesla': 'gesla-fit'}.get(source.get('source'), source.get('source'))
            if (source_name != model.get('source') or model.get('set_id') not in (source.get('published_set_ids') or ())
                    or any(source.get(name) != model.get(name) for name in ('source_record_id', 'source_version', 'source_model'))):
                continue
            for candidate in source.get('retained_datums') or ():
                binding, window = candidate.get('input_binding') or {}, candidate.get('window') or {}
                value = (candidate.get('values') or {}).get(key.lower())
                if (candidate.get('kind') != 'computed' or candidate.get('method') != method or candidate.get('units') != 'm'
                        or 'published_anchor_alignment_only' not in ((candidate.get('reliability') or {}).get('limitations') or ())
                        or (candidate.get('frame') or {}).get('kind') != 'harmonic_mean'
                        or candidate.get('source_record_id') != source.get('source_record_id')
                        or candidate.get('set_id') != model.get('set_id') or binding.get('set_id') != model.get('set_id')
                        or binding.get('constant_set_sha256') != digest
                        or binding.get('algorithm') != 'otc-predict-1'
                        or binding.get('convention_id') != model.get('convention_id')
                        or binding.get('astro_table_id') != constants.convention.raw.get('astro_table_id')
                        or any(not isinstance(binding.get(name), str) or len(binding[name]) != 64
                               or any(char not in '0123456789abcdef' for char in binding[name])
                               for name in ('request_sha256', 'results_sha256', 'native_sha256', 'binary_sha256'))
                        or not isinstance(value, (int, float)) or isinstance(value, bool) or not math.isfinite(value)):
                    continue
                try:
                    if (instant(datetime.fromisoformat(window['start'].replace('Z', '+00:00'))) != start
                            or instant(datetime.fromisoformat(window['end'].replace('Z', '+00:00'))) != end):
                        continue
                except (KeyError, ValueError, TypeError, X.InvalidArgumentError):
                    continue
                candidates.append((value, candidate))
        if candidates:
            if any(value != candidates[0][0] for value, _ in candidates):
                return None
            return key, candidates[0][0], candidates[0][1]
    return None


def _published_msl_datums(station, constants, raw):
    """Bind an authenticated publisher table to model mean, with the assumption explicit."""
    if constants is None or constants.quantity != 'water_level':
        return raw
    named, basis = dict(raw.get('named') or {}), dict(raw.get('basis') or {})
    additions, superseded_additions = {}, {}
    endpoint = 'https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/'
    height_keys = {'stnd', 'navd88', 'vivd09', 'msl', 'mhhw', 'mhw', 'mtl', 'dtl',
                   'mlw', 'mllw', 'hat', 'lat', 'mhwn', 'mlwn', 'mhws', 'mlws'}
    for source in station.raw.get('source_records') or ():
        ident = source.get('source_record_id')
        if source.get('source') != 'noaa' or not isinstance(ident, str) or not ident.isdigit():
            continue
        metadata = source.get('original_metadata') or {}
        for candidate in source.get('retained_datums') or ():
            binding, frame = candidate.get('input_binding') or {}, candidate.get('frame') or {}
            proof = candidate.get('basis') or {}
            epoch, digest = proof.get('epoch'), binding.get('sha256')
            resource = ('supersededdatums' if binding.get('source_url') == endpoint + ident + '/supersededdatums.json?units=metric'
                        else 'datums')
            superseded = resource == 'supersededdatums'
            if (candidate.get('kind') != 'published' or candidate.get('units') != 'm'
                    or candidate.get('source_record_id') != ident
                    or frame.get('kind') != 'gauge_zero' or frame.get('name') != 'STND'
                    or frame.get('tie_status') != 'source_declared'
                    or not isinstance(epoch, str) or not epoch
                    or not isinstance(digest, str) or len(digest) != 64
                    or any(c not in '0123456789abcdef' for c in digest)
                    or binding.get('source_url') != endpoint + ident + '/' + resource + '.json?units=metric'):
                continue
            source_metadata = proof.get('source_metadata') or {}
            if superseded and (proof.get('historical') is not True or binding.get('source_resource') != resource
                    or binding.get('identity_station_id') != ident
                    or source_metadata.get('self') != endpoint + ident + '/supersededdatums.json'
                    or source_metadata.get('units') != 'meters' or source_metadata.get('epoch') != epoch):
                continue
            values, fields = candidate.get('values') or {}, proof.get('source_fields') or {}
            table = values
            response = metadata.get(resource + '_response_json')
            # Original source provenance describes the older metadata capture;
            # later published tables carry their own acquisition receipt binding.
            if response is None:
                receipt = binding.get('receipt_sha256')
                if (not isinstance(receipt, str) or len(receipt) != 64
                        or any(c not in '0123456789abcdef' for c in receipt)):
                    continue
            if response is not None:
                if (not isinstance(response, str) or hashlib.sha256(response.encode()).hexdigest() != digest
                        or metadata.get(resource + '_response_sha256') != digest):
                    continue
                try:
                    body = json.loads(response)
                except (ValueError, TypeError):
                    continue
                if (not isinstance(body, dict) or body.get('self') != endpoint + ident + '/' + resource + '.json'
                        or body.get('units') != 'meters' or body.get('epoch') != epoch):
                    continue
                table = {row.get('name'): row.get('value') for row in body.get('datums') or ()
                         if isinstance(row, dict)}
            msl, anchor = table.get('MSL'), None
            if msl is None:
                anchor = _published_model_anchor(station, constants, table, fields, epoch)
                if anchor is None:
                    continue
                msl = table[anchor[0]]
            elif (not isinstance(msl, (int, float)) or isinstance(msl, bool) or not math.isfinite(msl)
                    or (response is None and (fields.get('MSL') or {}).get('value') != msl)):
                continue
            if not isinstance(msl, (int, float)):
                continue
            try:
                identity = json.loads(metadata.get('identity_binding_json') or '{}')
            except (ValueError, TypeError):
                continue
            model = constants.raw
            same_gauge = (model.get('source') == 'noaa' and model.get('source_record_id') == ident)
            original = identity.get('original_inventory_source_tuple') or {}
            same_gauge = same_gauge or (identity.get('same_gauge_asserted') is True
                and original.get('source') == 'gesla' and model.get('source') == 'gesla-fit'
                and all(original.get(key) == model.get(key) for key in ('source_record_id', 'source_version')))
            flags = ['low' if superseded or not same_gauge else 'medium',
                     f'bound via published MSL; assumes model mean = agency MSL (epoch {epoch})']
            if anchor is not None:
                key, _, computed = anchor
                proof_binding = computed['input_binding']
                flags = ['low', f'aligned via published {key} ({epoch}); model-computed {key} matched',
                         'assumes published and modeled tidal anchors coincide; no surveyed tie or accuracy asserted',
                         'never default; explicit named datum only',
                         f"model anchor set {model['set_id']}; model SHA256 {proof_binding['constant_set_sha256']}",
                         f"model anchor request SHA256 {proof_binding['request_sha256']}; results SHA256 {proof_binding['results_sha256']}"]
            if superseded:
                flags.extend((f"superseded NOAA epoch{epoch.replace('-', '–')}, published",
                              'no current-epoch or current-profile tie is asserted',
                              'never default; explicit named datum only'))
            if not same_gauge:
                flags.append('different-model binding; no same-gauge or surveyed frame tie asserted')
            model_epoch = ((raw.get('basis') or {}).get('msl') or {}).get('epoch')
            if anchor is None and model_epoch != epoch:
                flags.append('model and agency MSL epochs differ or model epoch is unknown')
            mean_in_zero = 0.0 if raw.get('zero') == 'harmonic_mean' else raw.get('msl_offset_m')
            for key, value in values.items():
                name = key.lower()
                field = fields.get(key) or {}
                if superseded and name != 'stnd':
                    continue
                if anchor is not None and name not in ('stnd', 'navd88'):
                    continue
                if (name not in height_keys or name in named
                        or not isinstance(value, (int, float)) or isinstance(value, bool) or not math.isfinite(value)
                        or field.get('name') != key or field.get('value') != value or table.get(key) != value):
                    continue
                # Keep DatumLevel.value_m and above_chart_m in the selected
                # model's existing zero whenever that zero is established.
                level = value - msl + (anchor[1] if anchor is not None else 0.0) + (mean_in_zero if mean_in_zero is not None else 0.0)
                target = superseded_additions if superseded else additions
                target.setdefault(name, []).append((level, {
                    'kind': 'published', 'method': 'published_anchor_binding' if anchor is not None else 'published_msl_binding', 'source_name': 'NOAA ' + ident,
                    'epoch': epoch, 'uncertainty_m': None, 'flags': tuple(flags),
                    **({'data_span': anchor[2]['window']} if anchor is not None else {}),
                    '_retained': True, '_retained_mean': mean_in_zero is None}))
    for key, candidates in additions.items():
        candidates = [item for item in candidates if item[1]['method'] == 'published_msl_binding'] or candidates
        if len(candidates) == 1:
            named[key], basis[key] = candidates[0]
    if 'stnd' not in named and not additions.get('stnd'):
        candidates = superseded_additions.get('stnd') or ()
        candidates = [item for item in candidates if item[1]['method'] == 'published_msl_binding'] or candidates
        if len(candidates) == 1:
            named['stnd'], basis['stnd'] = candidates[0]
    return dict(raw, named=named, basis=basis)


def _observed_datum_candidates(station, constants):
    """Use only an exported binding to an unchanged original and this own gauge model."""
    additions = {}
    if constants is None:
        return additions
    model = constants.raw
    datum, provenance = model.get('datum') or {}, model.get('provenance') or {}
    zero = datum.get('msl_offset_m')
    if (model.get('source') != 'gesla-fit' or model.get('quantity') != 'water_level'
            or not isinstance(zero, (int, float)) or isinstance(zero, bool) or not math.isfinite(zero)
            or not isinstance(model.get('time_base'), Mapping) or not model['time_base'].get('published')):
        return additions
    convention = constants.convention.raw
    if (convention.get('phase_reference') != 'greenwich_utc' or convention.get('v0_model') != 'schureman_tcd'
            or convention.get('nodal_handling') != 'f_u_at_prediction'):
        return additions

    def digest(value):
        return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(',', ':'),
                                         ensure_ascii=False, default=dict).encode()).hexdigest()

    model_sha = digest(model)
    fields = ('constant_set_sha256', 'model_tcd_sha256', 'source_candidate_sha256')
    for source in station.raw.get('source_records') or ():
        if (source.get('source') != 'gesla' or model.get('set_id') not in (source.get('published_set_ids') or ())
                or any(source.get(key) != model.get(key) for key in ('source_record_id', 'source_version', 'source_model'))):
            continue
        for candidate in source.get('retained_datums') or ():
            proof = candidate.get('input_binding') or {}
            frame = candidate.get('frame') or {}
            if not isinstance(proof, Mapping) or not isinstance(frame, Mapping):
                continue
            if (candidate.get('kind') != 'observed' or candidate.get('method') != 'first_reduction'
                    or candidate.get('units') != 'm' or frame.get('kind') != 'gauge_zero'
                    or candidate.get('set_id') != model.get('set_id')
                    or candidate.get('source_record_id') != source.get('source_record_id')
                    or candidate.get('uncertainty_m') is not None
                    or any(not isinstance(proof.get(key), str) or len(proof[key]) != 64
                           for key in fields + ('fit_sha256', 'tcd_sha256', 'member_sha256'))
                    or proof.get('constant_set_sha256') != model_sha):
                continue
            if (proof.get('station_id') != station.station_id or proof.get('set_id') != model.get('set_id')
                    or proof.get('source_record_id') != source.get('source_record_id')
                    or proof.get('member_sha256') not in (provenance.get('input_sha256') or ())
                    or proof.get('model_tcd_sha256') != provenance.get('tcd_sha256')
                    or proof.get('model_tcd_sha256') != convention.get('tables_sha256')
                    or proof.get('time_base') != model.get('time_base')
                    or proof.get('fit_segment') != model.get('fit_segment')):
                continue
            original_zero = proof.get('original_zero') or {}
            if not isinstance(original_zero, Mapping) or any(
                    key not in original_zero or original_zero[key] != datum.get(key)
                    for key in ('zero', 'zero_name', 'msl_offset_m')):
                continue
            original = dict(candidate, input_binding={key: value for key, value in proof.items() if key not in fields})
            if (digest(original) != proof['source_candidate_sha256']
                    or not any(row == original for row in source.get('retained_datums') or ())):
                continue
            window = candidate.get('window') or {}
            basis = candidate.get('basis') or {}
            months = basis.get('counted_months') or () if isinstance(basis, Mapping) else ()
            try:
                if not months or tuple(months) != tuple(sorted(set(months))):
                    continue
                first, last = (date.fromisoformat(month + '-01') for month in (months[0], months[-1]))
                if (date.fromisoformat(window['start']) != first
                        or date.fromisoformat(window['end']) != last.replace(day=monthrange(last.year, last.month)[1])):
                    continue
            except (KeyError, TypeError, ValueError):
                continue
            reliability = candidate.get('reliability') or {}
            flags = list(reliability.get('limitations') or ()) + [
                'observed gauge_zero converted using authenticated own-model zero; no surveyed tie asserted',
                f"observed window {window['start']} to {window['end']}",
            ]
            local = dict(candidate, _observed_bound=True,
                         reliability=dict(reliability, limitations=flags))
            for key, value in (candidate.get('values') or {}).items():
                if isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value):
                    additions.setdefault(key, []).append((value, local))
    return additions


def _ticon_msl_datums(station, constants, raw):
    """Expose the labelled same-table MSL assumption only for missing named heights."""
    if constants is None or constants.source != 'ticon-4' or constants.quantity != 'water_level':
        return raw
    model = constants.raw
    if ((model.get('datum') or {}).get('msl_offset_m') is not None
            or not isinstance(model.get('time_base'), Mapping) or not model['time_base'].get('published')):
        return raw
    named, basis = dict(raw.get('named') or {}), dict(raw.get('basis') or {})
    additions = {}
    label = 'assumes model mean = observed MSL (TICON same-frame), not an exact tie'
    for source in station.raw.get('source_records') or ():
        if (source.get('source') != 'ticon' or model.get('set_id') not in (source.get('published_set_ids') or ())
                or any(source.get(key) != model.get(key) for key in ('source_record_id', 'source_version', 'source_model'))):
            continue
        for candidate in source.get('retained_datums') or ():
            proof, frame = candidate.get('input_binding') or {}, candidate.get('frame') or {}
            original_zero = proof.get('original_zero') or {}
            if (candidate.get('kind') != 'observed' or candidate.get('method') != 'first_reduction'
                    or candidate.get('units') != 'm' or frame.get('kind') != 'gauge_zero'
                    or candidate.get('set_id') != model.get('set_id')
                    or candidate.get('source_record_id') != source.get('source_record_id')
                    or candidate.get('uncertainty_m') is not None
                    or proof.get('station_id') != station.station_id or proof.get('set_id') != model.get('set_id')
                    or proof.get('source_record_id') != source.get('source_record_id')
                    or proof.get('time_base') != model.get('time_base')
                    or proof.get('fit_segment') != model.get('fit_segment')
                    or any(key not in original_zero or original_zero[key] is not None
                           for key in ('zero', 'zero_name', 'msl_offset_m'))
                    or any(not isinstance(proof.get(key), str) or len(proof[key]) != 64
                           or any(c not in '0123456789abcdef' for c in proof[key])
                           for key in ('member_sha256', 'fit_sha256'))):
                continue
            values = candidate.get('values') or {}
            msl = values.get('msl')
            if not isinstance(msl, (int, float)) or isinstance(msl, bool) or not math.isfinite(msl):
                continue
            flags = ('low', label, 'never default; explicit named datum only') + tuple(
                (candidate.get('reliability') or {}).get('limitations') or ())
            for key in ('mhhw', 'mllw'):
                value = values.get(key)
                if (key not in named and isinstance(value, (int, float))
                        and not isinstance(value, bool) and math.isfinite(value)):
                    additions.setdefault(key, []).append((value - msl, {
                        'kind': 'observed', 'method': 'ticon_observed_msl_binding',
                        'source_name': 'TICON ' + source['source_record_id'],
                        'data_span': candidate.get('window'), 'uncertainty_m': None, 'flags': flags,
                        '_retained': True, '_retained_mean': True}))
    for key, candidates in additions.items():
        if len(candidates) == 1:
            named[key], basis[key] = candidates[0]
    return dict(raw, named=named, basis=basis)


def _chs_mwl_datums(release, station, constants, raw):
    """Use the labelled CHS MWL assumption without relabelling it as MSL."""
    if constants is None or constants.quantity != 'water_level' or 'llwlt' in (raw.get('named') or {}):
        return raw
    label = 'bound via CHS MWL; assumes model mean = CHS MWL; frame/epoch undeclared by CHS'
    type_ids = {'mwl': '5cec2eba3d0f4a04cc64d5d2', 'llwlt': '5cec2eba3d0f4a04cc64d5d3'}
    bridges = []
    for source in station.raw.get('source_records') or ():
        ident = source.get('source_record_id')
        if source.get('source') != 'chs-iwls' or not isinstance(ident, str) or not ident:
            continue
        licence = release.licence(source.get('licence_id'))
        if release._commercial_only and (licence is None or licence.commercial_use is not True):
            continue
        metadata = source.get('original_metadata') or {}
        response = metadata.get('metadata_response_json')
        digest = metadata.get('metadata_response_sha256')
        url = 'https://api-iwls.dfo-mpo.gc.ca/api/v1/stations/' + ident + '/metadata'
        inputs = (source.get('provenance') or {}).get('input_sha256') or ()
        if (not isinstance(response, str) or hashlib.sha256(response.encode()).hexdigest() != digest
                or digest not in inputs or metadata.get('metadata_response_url') != url):
            continue
        try:
            body = json.loads(response)
        except (ValueError, TypeError):
            continue
        if (not isinstance(body, dict) or body.get('id') != ident
                or body.get('code') != metadata.get('station_code') or not isinstance(body.get('heights'), list)):
            continue
        pair = {key: [] for key in type_ids}
        for candidate in source.get('retained_datums') or ():
            proof, basis = candidate.get('input_binding') or {}, candidate.get('basis') or {}
            source_response = proof.get('source_response') or {}
            registry, units = proof.get('height_type_registry') or {}, proof.get('unit_registry') or {}
            height_type, phenomenon = registry.get('height_type') or {}, units.get('phenomenon') or {}
            frame = candidate.get('frame') or {}
            row_index = source_response.get('source_row_index')
            if (candidate.get('kind') != 'published' or candidate.get('units') != 'm'
                    or candidate.get('source_record_id') != ident or candidate.get('uncertainty_m') is not None
                    or frame.get('kind') != 'unknown' or frame.get('tie_status') != 'unknown'
                    or basis.get('epoch') is not None or basis.get('reference') is not None
                    or basis.get('source_licence_id') != source.get('licence_id')
                    or source_response.get('sha256') != digest or source_response.get('source_url') != url
                    or source_response.get('source_field') != 'heights'
                    or not isinstance(row_index, int) or isinstance(row_index, bool)
                    or not 0 <= row_index < len(body['heights'])
                    or registry.get('sha256') not in inputs or units.get('sha256') not in inputs
                    or phenomenon.get('unit') != 'm' or phenomenon.get('code') != 'wl'
                    or height_type.get('phenomenonId') != phenomenon.get('id')):
                continue
            row = body['heights'][row_index]
            if not isinstance(row, dict) or row != basis.get('source_fields'):
                continue
            for key, type_id in type_ids.items():
                value = (candidate.get('values') or {}).get(key)
                if (basis.get('source_name') == key.upper() and height_type.get('code') == key.upper()
                        and height_type.get('id') == type_id and row.get('heightTypeId') == type_id
                        and isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)
                        and isinstance(row.get('value'), (int, float)) and not isinstance(row['value'], bool)
                        and value == row['value']):
                    pair[key].append((value, candidate))
        if any(len(candidates) != 1 for candidates in pair.values()):
            continue
        mwl, mwl_candidate = pair['mwl'][0]
        target, target_candidate = pair['llwlt'][0]
        if mwl_candidate.get('frame') != target_candidate.get('frame'):
            continue
        flags = ['low', label, 'never default; explicit named datum only']
        for candidate in (mwl_candidate, target_candidate):
            flags.extend((candidate.get('reliability') or {}).get('limitations') or ())
            rights = (candidate.get('basis') or {}).get('rights_limitation')
            if isinstance(rights, str) and rights:
                flags.append(rights)
            encoded = json.dumps(candidate, sort_keys=True, separators=(',', ':'), ensure_ascii=False, default=dict)
            flags.append('CHS source ' + ident + '; candidate SHA256 ' + hashlib.sha256(encoded.encode()).hexdigest())
        mean_in_zero = 0.0 if raw.get('zero') == 'harmonic_mean' else raw.get('msl_offset_m')
        bridges.append((target - mwl + (mean_in_zero if mean_in_zero is not None else 0.0), {
            'kind': 'published', 'method': 'chs_mwl_binding', 'source_name': 'CHS ' + body['code'],
            'epoch': None, 'uncertainty_m': None, 'flags': tuple(dict.fromkeys(filter(None, flags))),
            '_retained': True, '_retained_mean': mean_in_zero is None}))
    if len(bridges) != 1:
        return raw
    value, provenance = bridges[0]
    return dict(raw, named=dict(raw.get('named') or {}, llwlt=value),
                basis=dict(raw.get('basis') or {}, llwlt=provenance))


def _own_series_stnd(station, constants, raw):
    """Name only an authenticated literal Station Datum in this own GESLA series."""
    zero = raw.get('msl_offset_m')
    if (constants is None or constants.source != 'gesla-fit' or constants.quantity != 'water_level'
            or 'stnd' in (raw.get('named') or {}) or raw.get('zero') not in (None, 'gauge_zero')
            or raw.get('zero_name') not in (None, 'Station Datum')
            or not isinstance(zero, (int, float)) or isinstance(zero, bool) or not math.isfinite(zero)):
        return raw
    model = constants.raw
    labels = ('Station Datum', 'USGS Station Datum (see station page for tie to geocentric datum)')
    matches = []
    for source in station.raw.get('source_records') or ():
        if (source.get('source') != 'gesla' or model.get('set_id') not in (source.get('published_set_ids') or ())
                or any(source.get(key) != model.get(key) for key in ('source_record_id', 'source_version', 'source_model'))):
            continue
        metadata = source.get('original_metadata') or {}
        label = metadata.get('DATUM INFORMATION')
        member = metadata.get('original_member_sha256')
        if (label not in labels
                or metadata.get('FILE NAME') != model.get('source_record_id')
                or not isinstance(member, str) or len(member) != 64
                or any(character not in '0123456789abcdef' for character in member)
                or member not in ((model.get('provenance') or {}).get('input_sha256') or ())):
            continue
        try:
            header = json.loads(metadata.get('original_row_json') or '{}')
        except (ValueError, TypeError):
            continue
        if (not isinstance(header, dict) or header.get('DATUM INFORMATION') != label
                or header.get('FILE NAME') != model.get('source_record_id')):
            continue
        matches.append({'kind': 'published', 'method': 'own_series_station_datum',
                        'source_name': 'GESLA own series ' + source['source_record_id'], 'epoch': None,
                        'uncertainty_m': None, '_retained': True, '_retained_mean': False,
                        'flags': ('OWN-SERIES ' + label + '; authenticated GESLA series origin',
                                  'NOAA STND or surveyed-plane equivalence is not established',
                                  'uncertainty unproved; no numeric uncertainty asserted',
                                  'never default; explicit named datum only', 'own series member SHA256 ' + member)
                                 + (('geocentric tie is not established; source wording retained without inferring a transform',)
                                    if label == labels[1] else ())})
    if len(matches) != 1:
        return raw
    return dict(raw, named=dict(raw.get('named') or {}, stnd=0.0),
                basis=dict(raw.get('basis') or {}, stnd=matches[0]))


def _retained_datum(release, station, constants=None, offsets=None):
    """An effective named view; retained values never alter the release or its defaults."""
    model = constants.raw if constants is not None else {}
    raw = (offsets if offsets is not None else model).get('datum') or {}
    named, basis = dict(raw.get('named') or {}), dict(raw.get('basis') or {})
    additions = {}
    for source in station.raw.get('source_records') or ():
        for candidate in source.get('retained_datums') or ():
            if candidate.get('kind') != 'computed' or candidate.get('units') != 'm':
                continue
            if 'published_anchor_alignment_only' in ((candidate.get('reliability') or {}).get('limitations') or ()):
                continue
            if candidate.get('source_record_id') != source.get('source_record_id'):
                continue
            frame = candidate.get('frame') or {}
            binding = candidate.get('input_binding') or {}
            if offsets is None:
                source_name = {'ticon': 'ticon-4', 'gesla': 'gesla-fit'}.get(source.get('source'), source.get('source'))
                if (not model or frame.get('kind') != 'harmonic_mean' or candidate.get('set_id') != model.get('set_id')
                        or source_name != model.get('source')
                        or any(source.get(key) != model.get(key) for key in
                               ('source_record_id', 'source_version', 'source_model'))):
                    continue
                digest = hashlib.sha256(json.dumps(model, sort_keys=True, separators=(',', ':'),
                                                    ensure_ascii=False, default=dict).encode()).hexdigest()
                if binding.get('set_id') != model.get('set_id') or binding.get('constant_set_sha256') != digest:
                    continue
            else:
                method = candidate.get('method')
                if (method not in ('noaa_subordinate_reference_datums_v1', 'noaa_subordinate_mtl_msl_proxy_v1')
                        or frame.get('kind') != 'unknown' or frame.get('name') != 'NOAA subordinate MLLW'
                        or (offsets.get('datum') or {}).get('zero_name') != 'MLLW'):
                    continue
                native = (candidate.get('basis') or {}).get('native_offsets') or {}
                keys = ('reference_station_id', 'height_adjusted_type', 'height_offset_high',
                        'height_offset_low', 'time_offset_high_min', 'time_offset_low_min')
                if any(key not in native or native[key] != offsets.get(key) for key in keys):
                    continue
                if offsets.get('source_record_id') is not None and any(
                        offsets.get(key) != source.get(key) for key in ('source', 'source_record_id', 'source_version')):
                    continue
                own, reference = binding.get('published_offsets') or {}, binding.get('published_reference') or {}
                if (any(own.get(key) != source.get(key) for key in ('source', 'source_record_id', 'source_version'))
                        or reference.get('native_station_id') != offsets.get('reference_station_id')):
                    continue
                reference_station = release._active_station(reference['native_station_id'])
                if reference_station is None or not any(
                        record.get('source') == reference.get('source')
                        and record.get('source_record_id') == reference.get('source_record_id')
                        and any(datum.get('kind') == 'published'
                                and (datum.get('input_binding') or {}).get('sha256') == reference.get('sha256')
                                and (datum.get('input_binding') or {}).get('source_url') == reference.get('source_url')
                                for datum in record.get('retained_datums') or ())
                        for record in reference_station.raw.get('source_records') or ()):
                    continue
                if not all(isinstance(proof.get('response_json'), str)
                           and hashlib.sha256(proof['response_json'].encode()).hexdigest() == proof.get('sha256')
                           for proof in (own, reference)):
                    continue
                try:
                    published = json.loads(own['response_json'])
                    reference_body = json.loads(reference['response_json'])
                except (ValueError, TypeError):
                    continue
                endpoint = 'https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/'
                if (not isinstance(published, dict) or not isinstance(reference_body, dict)
                        or own.get('source_url') != endpoint + source['source_record_id'] + '/tidepredoffsets.json'
                        or published.get('refStationId') != reference.get('source_record_id')
                        or own.get('reference_source_record_id') != reference.get('source_record_id')
                        or reference_body.get('self') != endpoint + reference['source_record_id'] + '/datums.json'
                        or reference_body.get('units') != 'meters'
                        or (candidate.get('basis') or {}).get('reference_epoch') != reference_body.get('epoch')):
                    continue
                operation = published.get('heightAdjustedType')
                factor = 0.3048 if operation == 'F' else 1.0
                adjustments = (('height_offset_high', 'heightOffsetHighTide', factor),
                               ('height_offset_low', 'heightOffsetLowTide', factor),
                               ('time_offset_high_min', 'timeOffsetHighTide', 1.0),
                               ('time_offset_low_min', 'timeOffsetLowTide', 1.0))
                if (operation not in ('R', 'F') or offsets.get('height_adjusted_type') != ('A' if operation == 'F' else 'R')
                        or any(not isinstance(published.get(field), (int, float))
                               or isinstance(published[field], bool)
                               or not math.isclose(published[field] * scale, offsets[native_key], rel_tol=0, abs_tol=1e-12)
                               for native_key, field, scale in adjustments)):
                    continue
                if method == 'noaa_subordinate_mtl_msl_proxy_v1':
                    proof_basis = candidate.get('basis') or {}
                    if (proof_basis.get('approximation') != 'approximation: MTL used as MSL proxy, subordinate-derived'
                            or proof_basis.get('proxy_of') != 'derived_mtl' or proof_basis.get('never_default') is not True
                            or (candidate.get('reliability') or {}).get('status') != 'low'):
                        continue
            for key, value in (candidate.get('values') or {}).items():
                # Units and the proven computational frame admit named heights;
                # tidal ranges and elapsed intervals are separate quantities.
                if key in ('mn', 'gt', 'dhq', 'dlq', 'hwi', 'lwi'):
                    continue
                if key in named or not isinstance(value, (int, float)) or isinstance(value, bool) or not math.isfinite(value):
                    continue
                additions.setdefault(key, []).append((value, candidate))
    if offsets is None:
        for key, candidates in _observed_datum_candidates(station, constants).items():
            additions.setdefault(key, candidates)
    for key, candidates in additions.items():
        if key in named or key in ('mn', 'gt', 'dhq', 'dlq', 'hwi', 'lwi'):
            continue
        # Only provenance may differ between equivalent computed estimates.
        if len(candidates) != 1:
            semantic = lambda candidate: {field: value for field, value in candidate.items()
                                           if field != 'input_binding'}
            if (any(candidate.get('kind') != 'computed' for _, candidate in candidates)
                    or any(value != candidates[0][0] or semantic(candidate) != semantic(candidates[0][1])
                           for value, candidate in candidates)):
                continue
            encoded = sorted(json.dumps(candidate, sort_keys=True, separators=(',', ':'),
                                        ensure_ascii=False, default=dict) for _, candidate in candidates)
            provenance = tuple('retained source ' + candidates[0][1]['source_record_id']
                               + '; candidate SHA256 ' + hashlib.sha256(value.encode()).hexdigest()
                               for value in encoded)
            value, candidate = min(candidates, key=lambda item: json.dumps(
                item[1], sort_keys=True, separators=(',', ':'), ensure_ascii=False, default=dict))
            reliability = candidate.get('reliability') or {}
            candidate = dict(candidate, reliability=dict(reliability,
                limitations=tuple(reliability.get('limitations') or ()) + provenance))
            candidates = [(value, candidate)]
        value, candidate = candidates[0]
        reliability = candidate.get('reliability') or {}
        limitations = tuple(reliability.get('limitations') or ())
        label = (candidate.get('basis') or {}).get('approximation')
        flags = tuple(filter(None, (reliability.get('status'), label))) + limitations
        named[key] = value
        basis[key] = {'kind': candidate['kind'], 'method': candidate.get('method'),
                      'uncertainty_m': candidate.get('uncertainty_m'), 'flags': flags,
                      'data_span': candidate.get('window'), '_retained': True,
                      '_retained_mean': offsets is None and not candidate.get('_observed_bound')}
    effective = dict(raw, named=named, basis=basis)
    if offsets is None:
        effective = _ticon_msl_datums(station, constants, _published_msl_datums(station, constants, effective))
        return _own_series_stnd(station, constants, _chs_mwl_datums(release, station, constants, effective))
    return effective


def _datum_metadata(context, key, basis):
    context.datum_name, context.datum_kind, context.datum_uncertainty = key, basis.get('kind'), basis.get('uncertainty_m')
    if basis.get('_retained'):
        context.datum_method = basis.get('method')
        context.datum_flags = tuple(basis.get('flags') or ())


def _datum(raw, datum, context, *, published=False):
    datum = 'mean_level' if datum is None else datum
    if datum == 'mean_level' and not published:
        context.datum_name = datum
        return 0.0
    d = raw or {}
    named, basis = d.get('named') or {}, d.get('basis') or {}
    if not published and datum in named and (basis.get(datum) or {}).get('_retained_mean'):
        _datum_metadata(context, datum, basis[datum])
        return -named[datum]
    harmonic_mean = d.get('zero') == 'harmonic_mean' and not published
    if d.get('msl_offset_m') is None and not harmonic_mean:
        _unavailable('msl_offset_m')
    mean_term = 0.0 if harmonic_mean else d['msl_offset_m']
    if datum == 'zero' and not published:
        context.datum_name = d.get('zero_name') or d.get('zero') or 'unknown'
        return mean_term
    key = d.get('chart_datum') if datum == 'chart' else datum
    if datum == 'chart' and key is None:
        _unavailable('chart_datum')
    if key not in named:
        _unavailable(key)
    b = basis.get(key) or {}
    if published and b.get('kind') != 'published':
        _unavailable('published chart datum')
    _datum_metadata(context, key, b)
    return mean_term - named[key]


def _subdatum(offsets, datum, context):
    d = offsets.get('datum') or {}
    named, basis = d.get('named') or {}, d.get('basis') or {}
    chart = d.get('chart_datum')
    key = chart if datum is None or datum == 'chart' else datum
    if datum is None or datum == 'chart':
        term = 0.0
    elif key in named:
        term = named.get(chart, 0.0) - named[key]
    else:
        _unavailable(datum)
    b = basis.get(key) or {}
    _datum_metadata(context, key, b)
    return term


def _reference(release, offsets, quantity, bin_number=None):
    ident = offsets.get('reference_station_id')
    station = release._active_station(ident)
    constants = None
    if station is not None:
        candidates = (s for s in station.constant_sets(include_no_constants=True) if s.quantity == quantity and s.qc_status in ('ok', 'flagged') and
                      ((s.source == 'noaa') if quantity == 'water_level' else any(b.get('bin') == bin_number for b in s.raw.get('current_bins') or ())))
        constants = next(candidates, None)
        if constants is not None and release._commercial_only and release._commercial_basis == 'strict' and (
                constants.licence.commercial_use is not True or _licence_reading_disallowed(release, constants)):
            constants = next((s for s in candidates if s.licence.commercial_use is True and
                              not _licence_reading_disallowed(release, s)), constants)
    if constants is None:
        raise X.ReferenceUnavailableError(f'reference {ident} has no usable set', reference_station_id=ident)
    if _licence_reading_disallowed(release, constants):
        raise X.ReferenceUnavailableError(f'commercial_only refuses reference set {constants.set_id}', reference_station_id=ident)
    if release._commercial_only:
        for licence_id in (offsets.get('licence_id'), constants.licence.licence_id):
            licence = release.licence(licence_id) if licence_id else None
            if licence_id is not None and (licence is None or licence.commercial_use is not True):
                raise X.ReferenceUnavailableError(f'commercial_only refuses reference licence {licence_id}', reference_station_id=ident)
    return station, constants


def _bin(station, bins, requested):
    chosen = requested if requested is not None else station.raw.get('default_current_bin')
    if chosen is None and bins:
        chosen = min(b['bin'] for b in bins)
    row = next((b for b in bins if b.get('bin') == chosen), None)
    if row is None:
        raise X.BinNotFoundError(f'bin_number {chosen} is not available')
    return row


def _current(context, row):
    context.current_bin = row
    azimuth, flood = row.get('azimuth_deg', 0.0), row.get('mean_flood_dir_deg')
    context.sigma = 1.0 if flood is None or math.cos((azimuth - flood) * RAD) >= 0 else -1.0
    context.total = Sum(context.table, row.get('constituents') or (), amplitude='major_amplitude_ms', phase='major_phase_deg', mean=row.get('mean_major_ms', 0.0))
    context.minor = Sum(context.table, row.get('constituents') or (), amplitude='minor_amplitude_ms', phase='minor_phase_deg', mean=row.get('mean_minor_ms', 0.0))


def _observed_monthly_profiles(station):
    """Authenticated full retained windows, ordered longest then most recent."""
    profiles, ambiguous = {}, set()
    for source in station.raw.get('source_records') or ():
        model_source = {'ticon': 'ticon-4', 'gesla': 'gesla-fit'}.get(source.get('source'))
        if model_source is None:
            continue
        for candidate in source.get('retained_datums') or ():
            binding = candidate.get('input_binding') or {}
            model = station.constant_set(candidate.get('set_id'))
            if (candidate.get('kind') != 'observed' or candidate.get('method') != 'monthly_tabulation'
                    or candidate.get('units') != 'm' or candidate.get('uncertainty_m') is not None
                    or (candidate.get('frame') or {}).get('kind') != 'gauge_zero' or model is None
                    or model.source != model_source or model.quantity != 'water_level'
                    or model.set_id not in (source.get('published_set_ids') or ())
                    or any(source.get(key) != model.raw.get(key) for key in ('source_record_id', 'source_version', 'source_model'))
                    or candidate.get('source_record_id') != source.get('source_record_id')
                    or binding.get('station_id') != station.station_id or binding.get('set_id') != model.set_id
                    or binding.get('source_record_id') != source.get('source_record_id')
                    or binding.get('time_base') != model.raw.get('time_base')
                    or binding.get('fit_segment') != model.raw.get('fit_segment')
                    or any(key not in (binding.get('original_zero') or {}) or binding['original_zero'][key] is not None
                           for key in ('zero', 'zero_name', 'msl_offset_m'))
                    or any(not isinstance(binding.get(key), str) or len(binding[key]) != 64
                           or any(c not in '0123456789abcdef' for c in binding[key])
                           for key in ('member_sha256', 'fit_sha256'))):
                continue
            window = candidate.get('window') or {}
            try:
                start, end = date.fromisoformat(window['start']), date.fromisoformat(window['end'])
                if (start.day != 1 or end != start.replace(day=monthrange(start.year, start.month)[1])
                        or tuple((candidate.get('basis') or {}).get('counted_months') or ()) != (start.strftime('%Y-%m'),)):
                    continue
            except (KeyError, TypeError, ValueError):
                continue
            msl = (candidate.get('values') or {}).get('msl')
            if not isinstance(msl, (int, float)) or isinstance(msl, bool) or not math.isfinite(msl):
                continue
            identity = dict(set_id=model.set_id, window=window,
                            **{key: source.get(key) for key in ('source', 'source_record_id', 'source_version', 'source_model')},
                            **{key: binding[key] for key in ('member_sha256', 'fit_sha256')})
            digest = hashlib.sha256(json.dumps(identity, sort_keys=True, separators=(',', ':'), ensure_ascii=False, default=dict).encode()).hexdigest()
            handle = station.station_id + '/observed-monthly/' + digest
            profile = {'offset_id': handle, 'model': model, 'source': source, 'candidate': candidate, 'msl': msl,
                       'order': (-(end - start).days, -end.toordinal(), model.set_id != station.raw.get('recommended_set_id'), model.set_id)}
            if handle in profiles and profiles[handle]['candidate'] != candidate:
                ambiguous.add(handle)
            profiles[handle] = profile
    return sorted((profile for handle, profile in profiles.items() if handle not in ambiguous), key=lambda profile: profile['order'])


def _context(release, station, quantity, set_id, datum=None, bin_number=None, series=False, offset_id=None):
    station = _station(release, station)
    _options(set_id, datum, bin_number)
    _validate_offset_arguments(offset_id, set_id)
    constants = _chosen(release, station, set_id)
    monthly = None
    if isinstance(offset_id, str) and offset_id.startswith(station.station_id + '/observed-monthly/'):
        monthly = next((profile for profile in _observed_monthly_profiles(station) if profile['offset_id'] == offset_id), None)
        if monthly is None:
            raise X.InvalidArgumentError(f'offset_id {offset_id!r} is not an authenticated monthly profile of {station.station_id}')
        if quantity != 'water_level':
            raise X.QuantityMismatchError('monthly observed offsets need water_level')
        constants = _chosen(release, station, monthly['model'].set_id)
        licence = release.licence(monthly['source'].get('licence_id'))
        if release._commercial_only and (licence is None or licence.commercial_use is not True):
            raise X.InvalidArgumentError(f'commercial_only refuses offset_id {offset_id!r}')
    usable = constants is not None and constants.qc_status in ('ok', 'flagged')
    tide_offsets, current_offsets = station.raw.get('subordinate_offsets'), station.raw.get('current_offsets')
    if offset_id is not None and monthly is None:
        tide_offsets = _subordinate_offset_models(station.raw).get(offset_id)
        if tide_offsets is None:
            raise X.InvalidArgumentError(f'offset_id {offset_id!r} is not a profile of {station.station_id}')
        usable = False  # explicit selection chooses the held profile over an ordinary recommendation
    historical = tide_offsets is not None and tide_offsets.get('offset_id') is not None
    if (quantity == 'current' and set_id is None and offset_id is None and not current_offsets
            and not (usable and constants.quantity == 'current')):
        for source in station.source_records:
            metadata = source.original_metadata
            if (source.source in ('chs-current-metadata', 'chs-tide-current-tables')
                    and metadata.get('quantity') == 'current'
                    and metadata.get('published_harmonics') is False
                    and metadata.get('runtime_provider') == 'CHS IWLS'
                    and metadata.get('runtime_status') in ('available', 'identity_unresolved')):
                fields = ('runtime_provider', 'runtime_station_id', 'runtime_provider_station_id',
                          'historical_current_station_id', 'runtime_status')
                details = '; '.join(f'{key}={metadata[key]}' for key in fields
                                    if metadata.get(key) is not None)
                raise X.NoConstantsError('No bundled current constants; ' + details + '. '
                                         + str(metadata.get('runtime_licence_note', '')))
    blocked_better = historical and offset_id is None and release._better_historical_path(release._by_id[station.station_id])
    mixed_current_path = False
    if quantity == 'current' and set_id is None and current_offsets:
        harmonic_bins = (constants.raw.get('current_bins') or ()) if usable and constants.quantity == 'current' else ()
        effective_bin = bin_number if bin_number is not None else station.raw.get('default_current_bin')
        if effective_bin is None:
            effective_bin = min(row['bin'] for row in harmonic_bins or current_offsets)
        mixed_current_path = (not any(row.get('bin') == effective_bin for row in harmonic_bins)
                              and any(row.get('bin') == effective_bin for row in current_offsets))
    selected_tide_offset = offset_id is not None and monthly is None
    if mixed_current_path or (set_id is None and not usable and (station.type == 'subordinate' or selected_tide_offset)
                              and ((tide_offsets and not blocked_better) or current_offsets)):
        if tide_offsets:
            if quantity != 'water_level':
                raise X.QuantityMismatchError('tide offsets need water_level')
            kind = tide_offsets.get('height_adjusted_type')
            if kind not in ('R', 'A'):
                raise X.InvalidArgumentError(f'height_adjusted_type {kind!r} is not R or A')
            if historical and release.historical_offsets_policy == 'exclude':
                raise X.HistoricalOffsetsExcludedError('historical_offsets_policy=exclude refuses historical prediction')
            reference, constants = _reference(release, tide_offsets, quantity)
            if historical:
                from .._historical_offsets import require_historical_offset
                require_historical_offset(tide_offsets, policy=release.historical_offsets_policy,
                    licences=release._lic_by_id, selected_reference=constants, better_path=blocked_better,
                    selection='explicit' if offset_id is not None else 'auto', commercial_only=release._commercial_only)
            table = _table(release, constants)
            context = _Context(station, constants, table, reference=reference, offsets=tide_offsets,
                               selected_offset_id=offset_id)
            # Validate all constituents before datum checks.
            sum_type = DailySum if constants.raw.get('astronomy_correction') else Sum
            sum_type(table, constants.raw.get('constituents') or ())
            reference_term = _datum(constants.raw.get('datum'), 'chart', _Context(reference, constants, table), published=True)
            subordinate_term = _subdatum(dict(tide_offsets, datum=_retained_datum(
                release, station, offsets=tide_offsets)), datum, context)
            if offset_id is not None and not historical:
                basis = ((tide_offsets.get('datum') or {}).get('basis') or {}).get(context.datum_name) or {}
                fallback = basis.get('fallback') or {}
                if fallback.get('otc_finding'):
                    context.datum_method = basis.get('method')
                    context.datum_flags = (*context.datum_flags, fallback['otc_finding'])
            high_time, low_time = (tide_offsets.get('time_offset_' + k + '_min', 0.0) or 0.0 for k in ('high', 'low'))
            identity = 1.0 if kind == 'R' else 0.0
            high_height, low_height = (identity if tide_offsets.get('height_offset_' + k) is None else tide_offsets['height_offset_' + k] for k in ('high', 'low'))
            if kind == 'R' and (high_height <= 0 or low_height <= 0):
                raise X.InvalidArgumentError('height_offset ratio must be positive')
            if high_time == low_time and high_height == low_height:
                context.method = 'folded_offsets'
                multiplier = high_height if kind == 'R' else 1.0
                add = high_height if kind == 'A' else 0.0
                context.total = sum_type(table, constants.raw.get('constituents') or (), mean=multiplier * reference_term + add + subordinate_term, multiplier=multiplier, shift_hours=high_time / 60.0)
            else:
                context.method = 'offsets'
                context.total = sum_type(table, constants.raw.get('constituents') or (), mean=reference_term)
                context.offsets = dict(tide_offsets, _subterm=subordinate_term)
                if series:
                    raise X.ExtremesOnlyError('high and low water offsets differ, so the station has no exact curve')
            return context
        if quantity != 'current':
            raise X.QuantityMismatchError('current offsets need current')
        entry = _bin(station, current_offsets, bin_number)
        reference, constants = _reference(release, entry, quantity, entry.get('reference_bin'))
        table = _table(release, constants)
        context = _Context(station, constants, table, method='offsets', reference=reference, reference_bin=entry.get('reference_bin'), bin_number=entry['bin'], offsets=entry)
        row = _bin(reference, constants.raw.get('current_bins') or (), context.reference_bin)
        _current(context, row)
        if series:
            raise X.ExtremesOnlyError('subordinate currents provide events only')
        return context
    if not usable:
        status = constants.raw.get('qc_status') if constants is not None else None
        raise X.NoConstantsError(f'no usable constants: {status!r}' + (' (commercial_only)' if release._commercial_only else ''))
    if constants.quantity != quantity:
        raise X.QuantityMismatchError(f'{quantity} requires that quantity of constants')
    table = _table(release, constants)
    context = _Context(station, constants, table)
    if quantity == 'water_level':
        sum_type = DailySum if constants.raw.get('astronomy_correction') else Sum
        context.total = sum_type(table, constants.raw.get('constituents') or ())
        if monthly is None:
            context.total.mean = _datum(_retained_datum(release, station, constants), datum, context)
        else:
            candidate = monthly['candidate']
            window = candidate['window']
            flags = ('low', f"model mean = this window’s MSL; window {window['start']} to {window['end']} disclosed; not a tidal-epoch datum",
                     'never default; explicit offset_id only', 'offset_id ' + monthly['offset_id'],
                     'source member SHA256 ' + candidate['input_binding']['member_sha256'],
                     'source fit SHA256 ' + candidate['input_binding']['fit_sha256']) + tuple((candidate.get('reliability') or {}).get('limitations') or ())
            provenance = {'kind': 'observed', 'method': 'monthly_observed_msl_binding', 'uncertainty_m': None,
                          'flags': flags, '_retained': True, '_retained_mean': True}
            named = {key: value - monthly['msl'] for key, value in (candidate.get('values') or {}).items()
                     if key not in ('mn', 'gt', 'dhq', 'dlq', 'hwi', 'lwi')
                     and isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)}
            context.selected_offset_id = monthly['offset_id']
            context.datum_method, context.datum_flags = provenance['method'], flags
            context.total.mean = _datum({'zero': 'harmonic_mean', 'named': named, 'basis': {key: provenance for key in named}}, datum, context)
    else:
        row = _bin(station, constants.raw.get('current_bins') or (), bin_number)
        context.bin_number = row['bin']
        _current(context, row)
    return context


_ResultT = TypeVar('_ResultT', HeightSeries, ExtremeList, CurrentSeries, CurrentEventList)

def _result(release, context, cls: type[_ResultT], items, datum=None) -> _ResultT:
    fields: dict[str, Any] = dict(items=tuple(items), station_id=context.station.station_id, timezone=context.station.timezone,
                  method=PredictionMethod(context.method), set_id=context.constants.set_id, source=context.constants.source,
                  convention_id=context.constants.convention.convention_id, astro_table_id=context.table._raw['astro_table_id'],
                  reference_station_id=context.reference.station_id if context.reference is not None else None,
                  reference_bin=context.reference_bin, datum=datum, datum_name=context.datum_name,
                  datum_kind=context.datum_kind, datum_uncertainty_m=context.datum_uncertainty,
                  release=release.datestamp, algorithm='otc-predict-1')
    constructor: Callable[..., _ResultT] = cls
    if cls in (CurrentSeries, CurrentEventList):
        fields['bin_number'] = context.bin_number
    if cls in (HeightSeries, ExtremeList) and context.datum_method:
        fields['source_note'] = '; '.join((f'Retained datum method: {context.datum_method}',
                                          *context.datum_flags))
    if cls in (HeightSeries, ExtremeList) and context.selected_offset_id is not None and context.offsets is None:
        fields['offset_id'] = context.selected_offset_id
    if cls in (HeightSeries, ExtremeList) and context.selected_offset_id is not None and context.offsets is not None and context.offsets.get('offset_id') is None:
        fields.update(set_id=None, source=context.offsets.get('source') or context.constants.source, offset_id=context.selected_offset_id,
                      reference_set_id=context.constants.set_id,
                      reference_source_version=context.constants.source_version)
        fields['source_note'] = '; '.join(filter(None, (
            fields.get('source_note'),
            'OTC subordinate-offset calculation; explicitly selected preserved profile; no transfer to own harmonic model.')))
    if cls is CurrentEventList:
        fields['omitted_event_types'] = context.omitted
    if cls in (HeightSeries, ExtremeList) and context.offsets is not None and context.offsets.get('offset_id') is not None:
        offsets = context.offsets
        vintage = offsets['vintage']
        fields.update(set_id=None, offset_id=offsets['offset_id'], offset_source=offsets['source'],
                      offset_source_version=offsets['source_version'], historical_offsets=True,
                      current_validity=vintage['current_validity'], current_accuracy=vintage['current_accuracy'],
                      reference_set_id=context.constants.set_id, reference_source_version=context.constants.source_version,
                      reference_2020_equivalence=vintage['reference_2020_equivalence'],
                      source_note='OTC historical-offset calculation using NOAA2020 parameters; retired NOAA profile; current validity unestablished; current accuracy unverified.')
    return constructor(**fields)


def heights(release, station, *, start, stop, step_s=600, datum=None, set_id=None, offset_id=None) -> HeightSeries:
    start, stop = _window(start, stop, step_s)
    context = _context(release, station, 'water_level', set_id, datum, series=True, offset_id=offset_id)
    return _result(release, context, HeightSeries, (HeightPoint(utc(t), context.total.value(t)) for t in range(start, stop, step_s)), datum)


def heights_at(release, station, times, *, datum=None, set_id=None, offset_id=None) -> HeightSeries:
    if isinstance(times, (str, bytes)) or not isinstance(times, Sequence):
        raise X.InvalidArgumentError('times must be a sequence of aware datetimes')
    seconds = [instant(t) for t in times]
    context = _context(release, station, 'water_level', set_id, datum, series=True, offset_id=offset_id)
    return _result(release, context, HeightSeries, (HeightPoint(utc(t), context.total.value(t)) for t in seconds), datum)


def extremes(release, station, *, start, stop, datum=None, set_id=None, offset_id=None) -> ExtremeList:
    start, stop = _window(start, stop)
    context = _context(release, station, 'water_level', set_id, datum, offset_id=offset_id)
    if context.method == 'offsets' and start != stop:
        offsets = context.offsets
        margin = max(120.0, max(abs(offsets.get('time_offset_high_min') or 0), abs(offsets.get('time_offset_low_min') or 0)) + 60.0) * 60.0
        candidates = events(context.total, start - margin, stop + margin)
        shifted = []
        for root, kind, value in candidates:
            time = root + (offsets.get('time_offset_' + kind + '_min') or 0) * 60.0
            height = offsets.get('height_offset_' + kind)
            if offsets['height_adjusted_type'] == 'R':
                value *= 1.0 if height is None else height
            else:
                value += 0.0 if height is None else height
            shifted.append((time, kind, value + offsets['_subterm']))
        candidates = sorted(shifted, key=lambda c: math.floor(c[0] + 0.5))
    else:
        candidates = events(context.total, start, stop)
    items = [Extreme(utc(math.floor(t + 0.5)), ExtremeType(kind), value) for t, kind, value in candidates if start <= math.floor(t + 0.5) < stop]
    return _result(release, context, ExtremeList, items, datum)


def _unrounded_current_events(context, start, stop, *, event_source=_unrounded_events):
    # W is flood-positive, while U/V retain the geographic axis orientation.
    total = Sum(context.table, context.current_bin.get('constituents') or (), amplitude='major_amplitude_ms', phase='major_phase_deg', multiplier=context.sigma, mean=context.sigma * context.current_bin.get('mean_major_ms', 0.0))
    candidates = []
    for t, kind, value in event_source(total, start, stop):
        if kind == 'high' and value > 0:
            candidates.append((t, 'max_flood', value, context.current_bin.get('mean_flood_dir_deg')))
        elif kind == 'low' and value < 0:
            candidates.append((t, 'max_ebb', value, context.current_bin.get('mean_ebb_dir_deg')))
    candidates.extend((t, kind, 0.0, None) for t, kind, value in event_source(total, start, stop, slack=True))
    return sorted(candidates, key=lambda c: c[0])


def _current_events(context, start, stop):
    return [c for c in _unrounded_current_events(context, start, stop)
            if start <= math.floor(c[0] + 0.5) < stop]


def currents(release, station, *, start, stop, step_s=600, bin_number=None, set_id=None) -> CurrentSeries:
    start, stop = _window(start, stop, step_s)
    context = _context(release, station, 'current', set_id, bin_number=bin_number, series=True)
    theta = context.current_bin.get('azimuth_deg', 0.0) * RAD
    items = []
    for t in range(start, stop, step_s):
        major, minor = context.total.value(t), context.minor.value(t)
        east = major * math.sin(theta) + minor * math.sin(theta + math.pi / 2.0)
        north = major * math.cos(theta) + minor * math.cos(theta + math.pi / 2.0)
        speed = math.hypot(east, north)
        direction = None if speed < 1e-9 else angle(math.atan2(east, north) / RAD)
        items.append(CurrentPoint(utc(t), context.sigma * major, context.sigma * minor, speed, direction))
    return _result(release, context, CurrentSeries, items)


def current_events(release, station, *, start, stop, bin_number=None, set_id=None) -> CurrentEventList:
    start, stop = _window(start, stop)
    context = _context(release, station, 'current', set_id, bin_number=bin_number)
    if context.method == 'offsets':
        entry = context.offsets
        kinds = ('max_flood', 'max_ebb', 'slack_before_flood', 'slack_before_ebb')
        kept = [kind for kind in kinds if entry.get('time_adj_' + kind + '_min') is not None and (kind.startswith('slack') or entry.get('flood_amp_ratio' if kind == 'max_flood' else 'ebb_amp_ratio') is not None)]
        context.omitted = tuple(CurrentEventType(k) for k in kinds if k not in kept)
        margin = max(120.0, max((abs(entry['time_adj_' + kind + '_min']) for kind in kept), default=0.0) + 60.0) * 60.0
        candidates = _current_events(context, start - margin, stop + margin) if start != stop else []
        shifted = []
        for root, kind, value, direction in candidates:
            if kind not in kept:
                continue
            time = root + entry['time_adj_' + kind + '_min'] * 60.0
            if kind in ('max_flood', 'max_ebb'):
                value *= entry['flood_amp_ratio' if kind == 'max_flood' else 'ebb_amp_ratio']
                direction = entry.get('mean_flood_dir_deg' if kind == 'max_flood' else 'mean_ebb_dir_deg')
            shifted.append((time, kind, value, direction))
        candidates = sorted(shifted, key=lambda c: math.floor(c[0] + 0.5))
    else:
        candidates = _current_events(context, start, stop)
    items = [CurrentEvent(utc(math.floor(t + 0.5)), CurrentEventType(kind), value, direction) for t, kind, value, direction in candidates if start <= math.floor(t + 0.5) < stop]
    return _result(release, context, CurrentEventList, items)


def _datum_info(set_id, d):
    d = d or {}
    named, basis = d.get('named') or {}, d.get('basis') or {}
    chart = named.get(d.get('chart_datum'))
    levels = []
    for key in sorted(named):
        b = basis.get(key) or {}
        control = b.get('control') or {}
        epoch = b.get('epoch')
        if isinstance(epoch, str) and epoch:
            epoch = {'name': epoch}
        levels.append(DatumLevel(key, named[key], None if chart is None else named[key] - chart,
                                b.get('kind'), b.get('method'), b.get('source_name'), freeze(epoch),
                                freeze(b.get('data_span')), control.get('station_id'), control.get('set_id'), control.get('source_id'),
                                b.get('uncertainty_m'), b.get('uncertainty_basis'), tuple(b.get('flags') or ()),
                                fallback=b.get('fallback')))
    return DatumInfo(set_id, d.get('zero'), d.get('zero_name'), d.get('chart_datum'), d.get('msl_offset_m'), tuple(levels))


def datums(release, station, set_id=None, all_sets=False) -> DatumInfo | tuple[DatumInfo, ...] | None:
    station = _station(release, station)
    _options(set_id)
    _validate_all_sets(all_sets)
    if all_sets:
        infos = tuple(_datum_info(s.set_id, _retained_datum(release, station, s))
                      for s in station.constant_sets(include_no_constants=True))
        offsets = station.raw.get('subordinate_offsets')
        if offsets:
            effective = _retained_datum(release, station, offsets=offsets)
            if any(b.get('_retained') for b in effective['basis'].values()):
                return infos + (_datum_info(None, effective),)
        return infos
    constants = _chosen(release, station, set_id)
    if constants is not None:
        return _datum_info(constants.set_id, _retained_datum(release, station, constants))
    offsets = station.raw.get('subordinate_offsets')
    return _datum_info(None, _retained_datum(release, station, offsets=offsets)) if offsets else None


def _datum_limitations(datum):
    datum = datum or {}
    basis = (datum.get('basis') or {}).get(datum.get('chart_datum')) or {}
    limitations = []
    for item in (datum, basis):
        if item is basis and basis.get('kind') != 'published':
            kind = basis.get('kind')
            if isinstance(kind, str) and kind:
                limitations.append(kind)
        for field in ('flags', 'limitations'):
            values = item.get(field)
            if isinstance(values, (list, tuple)):
                limitations.extend(value for value in values if isinstance(value, str) and value)
        reliability = item.get('reliability') or {}
        values = reliability.get('limitations')
        if isinstance(values, (list, tuple)):
            limitations.extend(value for value in values if isinstance(value, str) and value)
        reason = (item.get('fallback') or {}).get('reason')
        if isinstance(reason, str) and reason:
            limitations.append(reason)
    return tuple(dict.fromkeys(limitations))


def _datum_field(path, key):
    return path + '[' + json.dumps(key, ensure_ascii=False) + ']'


def _datum_metadata_declarations(metadata, path):
    """The eight closed retained metadata paths, in their common declaration order."""
    if not isinstance(metadata, Mapping):
        return
    paths = (('DATUM INFORMATION',), ('source_header', 'DATUM INFORMATION'),
             ('original_row_json', 'DATUM INFORMATION'),
             ('source_parsed_harmonics', 'station', 'datum_elevation_cm'),
             ('source_parsed_harmonics', 'station', 'msl_above_datum_cm'),
             ('source_parsed_harmonics', 'station', 'msl_elevation_cm'))
    for segments in paths:
        value, location = metadata, path
        for key in segments:
            value = value.get(key) if isinstance(value, Mapping) else None
            location = _datum_field(location, key)
            if key == 'original_row_json':
                try:
                    value = json.loads(value) if isinstance(value, str) else None
                except ValueError:
                    value = None
                if not isinstance(value, dict):
                    value = None
                location += '::json'
        if value is not None:
            yield location, value
    encoded = metadata.get('harmonic_models_json')
    try:
        models = json.loads(encoded) if isinstance(encoded, str) else None
    except ValueError:
        models = None
    if isinstance(models, list):
        for segments in (('datum',), ('source_observations', 'declared_input', 'measurement', 'datum')):
            for index, model in enumerate(models):
                value = model
                location = _datum_field(path, 'harmonic_models_json') + f'::json[{index}]'
                for key in segments:
                    value = value.get(key) if isinstance(value, Mapping) else None
                    location = _datum_field(location, key)
                if value is not None:
                    yield location, value


def _datum_qualifications(release, route, path, owner=None, owner_path=None):
    qualifications = []

    def add(location, value, nonempty=False):
        if value is None or (nonempty and isinstance(value, (str, tuple, list, Mapping)) and not value):
            return
        item = freeze({'field_path': location, 'value': value})
        if item not in qualifications:
            qualifications.append(item)

    if route.get('qc_status') != 'ok':
        add(_datum_field(path, 'qc_status'), route.get('qc_status'))
    add(_datum_field(path, 'qc_flags'), route.get('qc_flags'), True)
    for key in ('fallback', 'vintage'):
        add(_datum_field(path, key), route.get(key))
    datum = route.get('datum') or {}
    datum_path = _datum_field(path, 'datum')
    for key in ('flags', 'limitations', 'reliability', 'fallback'):
        add(_datum_field(datum_path, key), datum.get(key), True)
    for key, basis in sorted((datum.get('basis') or {}).items()):
        if not isinstance(basis, Mapping):
            continue
        basis_path = _datum_field(_datum_field(datum_path, 'basis'), key)
        if basis.get('kind') != 'published':
            add(_datum_field(basis_path, 'kind'), basis.get('kind'))
        for field in ('flags', 'limitations', 'reliability', 'fallback'):
            add(_datum_field(basis_path, field), basis.get(field), True)
    if owner is not None and owner.get('disposition') != 'retained':
        add(_datum_field(owner_path, 'disposition'), owner.get('disposition'))
    for field in ('licence_id', 'upstream_licence_id'):
        for index, licence in enumerate(release._meta.get('licences') or ()):
            if (route.get(field) is not None and licence.get('licence_id') == route[field]
                    and 'commercial_use' in licence and licence['commercial_use'] is not True):
                add(f'$release["licences"][{index}]["commercial_use"]', licence['commercial_use'])
    return tuple(qualifications)


def datum_sources(release, station, set_id=None) -> DatumSources:
    station = _station(release, station)
    _options(set_id)
    selected = _chosen(release, station, set_id)
    sources = station.raw.get('source_records') or ()
    models = station.raw.get('constant_sets') or ()
    declarations, alternatives = [], []
    missing = object()

    def owner_of(model):
        aliases = {'gesla': 'gesla-fit', 'ticon': 'ticon-4'}
        matches = [(index, record) for index, record in enumerate(sources)
                   if aliases.get(record.get('source'), record.get('source')) == model.get('source')
                   and all(record.get(key, missing) == model.get(key, missing)
                           for key in ('source_record_id', 'source_version', 'source_model'))
                   and model['set_id'] in (record.get('published_set_ids') or ())]
        return matches[0] if len(matches) == 1 else (None, None)

    def declare(scope, identity, source, path, candidate):
        if set_id is not None and (scope == 'offset' or (scope == 'set' and identity != set_id)):
            return
        declarations.append(DatumDeclaration(scope, identity,
            source.get('source'), source.get('source_record_id'), source.get('source_version'),
            source.get('disposition'), source.get('licence_id'), source.get('upstream_licence_id'),
            tuple(source.get('published_set_ids') or ()), path, freeze(candidate), freeze(source.get('provenance'))))

    for index, source in enumerate(sources):
        for number, candidate in enumerate(source.get('retained_datums') or ()):
            identity = candidate.get('set_id')
            model = next((model for model in models if model['set_id'] == identity), None) if identity else None
            bound = (model is not None and owner_of(model)[1] is source
                     and ('source_record_id' not in candidate or candidate['source_record_id'] == source.get('source_record_id'))
                     and ('set_id' not in (candidate.get('input_binding') or {})
                          or candidate['input_binding']['set_id'] == identity))
            declare('set' if bound else 'station', identity if bound else None, source,
                    f'$["source_records"][{index}]["retained_datums"][{number}]', candidate)
        for path, candidate in _datum_metadata_declarations(source.get('original_metadata'),
                f'$["source_records"][{index}]["original_metadata"]'):
            declare('station', None, source, path, candidate)

    for index, model in enumerate(models):
        datum = model.get('datum')
        owner_index, owner = owner_of(model)
        source = dict(model, disposition=owner.get('disposition') if owner is not None else None,
                      published_set_ids=owner.get('published_set_ids') if owner is not None else (),
                      provenance=model.get('provenance', owner.get('provenance') if owner is not None else None))
        path = f'$["constant_sets"][{index}]'
        if datum is not None:
            declare('set', model['set_id'], source, _datum_field(path, 'datum'), datum)
        qualifications = _datum_qualifications(release, model, path, owner,
                            f'$["source_records"][{owner_index}]' if owner is not None else None)
        alternatives.append(DatumAlternativePath('set', model['set_id'], None, None,
                            (datum or {}).get('chart_datum'), freeze(datum), qualifications))

    offsets = station.raw.get('subordinate_offsets')
    offset_routes = []
    if offsets is not None:
        reference = offsets.get('reference_station_id')
        identity = offsets.get('offset_id')
        if identity is None:
            identity = station.station_id + '/subordinate-offsets/' + reference if reference else None
        offset_routes.append((offsets, identity, '$["subordinate_offsets"]'))
    offset_routes.extend((wrapper['offsets'], wrapper.get('offset_id'),
                          f'$["subordinate_offset_alternatives"][{index}]["offsets"]')
                         for index, wrapper in enumerate(station.raw.get('subordinate_offset_alternatives') or ()))
    for route, identity, path in offset_routes:
        datum = route.get('datum')
        qualifications = _datum_qualifications(release, route, path)
        alternatives.append(DatumAlternativePath('offset', None, identity, route.get('reference_station_id'),
                            (datum or {}).get('chart_datum'), freeze(datum), qualifications))
        if datum is not None:
            declare('offset', None, route, _datum_field(path, 'datum'), datum)

    effective = ((selected.raw if selected is not None else offsets or {}).get('datum') or {})
    chart = effective.get('chart_datum')
    def finite(value):
        return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)
    bound = isinstance(chart, str) and bool(chart) and (
        (effective.get('zero') == 'chart_datum') if selected is None else
        (finite((effective.get('named') or {}).get(chart))
         and (finite(effective.get('msl_offset_m')) or effective.get('zero') == 'harmonic_mean')))
    limitations = list(_datum_limitations(effective))
    if not bound and selected is not None and selected.source == 'fes2022':
        limitations.append('model_zero_not_bound_to_chart_datum')
    limitations = tuple(dict.fromkeys(limitations))
    binding = (DatumPredictionBinding(chart, 'qualified' if limitations else 'bound', limitations) if bound else
               DatumPredictionBinding(None, 'unbound', limitations))
    return DatumSources(station.station_id, selected.set_id if selected is not None else None,
                        binding, tuple(declarations), tuple(alternatives))


def ranges(release, station, set_id=None) -> Ranges:
    info = datums(release, station, set_id)
    levels = {l.key: l for l in info.levels} if isinstance(info, DatumInfo) else {}
    def difference(a, b):
        high, low = levels.get(a), levels.get(b)
        if high is None or low is None or high.value_m is None or low.value_m is None or high.kind is None or high.kind != low.kind or high.epoch != low.epoch:
            return None
        return high.value_m - low.value_m
    return Ranges(difference('mhw', 'mlw'), difference('mhhw', 'mllw'), difference('mhhw', 'mhw'), difference('mlw', 'mllw'))

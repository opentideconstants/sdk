/** Native retained-source view used by synchronous metadata and harmonic selection. */
import type { Release, Station, ConstantSet } from '../release.js';
import { arr, obj, str, val, time, daysInMonth, bindingHash, bindingJson, bindingWithout, bindingTextHash, isObject, type Json, type JsonObject } from '../json.js';

const object = (raw: JsonObject | null | undefined, key: string): JsonObject => obj(raw, key) ?? {};
const rows = (raw: JsonObject | null | undefined, key: string): JsonObject[] => arr(raw, key).filter(isObject);
const finite = (value: Json | undefined): value is number => typeof value === 'number' && Number.isFinite(value);
const hash = (value: Json | undefined): value is string => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value);
const intervals = new Set(['mn', 'gt', 'dhq', 'dlq', 'hwi', 'lwi']);
const ownership = ['source_record_id', 'source_version', 'source_model'];
const zeroKeys = ['zero', 'zero_name', 'msl_offset_m'];
const endpoint = 'https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/';
function lexical(left: string, right: string): number {
    const a = Array.from(left), b = Array.from(right);
    for (let index = 0; index < Math.min(a.length, b.length); index++) {
        const difference = (a[index]?.codePointAt(0) ?? 0) - (b[index]?.codePointAt(0) ?? 0);
        if (difference) return difference;
    }
    return a.length - b.length;
}
type Pair = readonly [number, JsonObject];
const add = (items: Map<string, Pair[]>, key: string, pair: Pair): void => { const list = items.get(key) ?? []; list.push(pair); items.set(key, list); };
function same(left: Json | undefined, right: Json | undefined): boolean {
    if (left === right || left == null && right == null) return true;
    if (Array.isArray(left) && Array.isArray(right)) return left.length === right.length && left.every((value, index) => same(value, right[index]));
    if (isObject(left) && isObject(right)) return Object.keys(left).length === Object.keys(right).length && Object.keys(left).every(key => Object.hasOwn(right, key) && same(left[key], right[key]));
    return false;
}
function parsed(value: Json | undefined): JsonObject | null {
    if (typeof value !== 'string') return null;
    try { const body: unknown = JSON.parse(value); return isObject(body) ? body : null; } catch { return null; }
}
const sourceName = (source: JsonObject) => ({ticon: 'ticon-4', gesla: 'gesla-fit'}[str(source, 'source') ?? ''] ?? val(source, 'source'));
function owns(source: JsonObject, model: JsonObject, expected: string | null = null): boolean {
    return (expected === null ? sourceName(source) === model['source'] : source['source'] === expected)
        && arr(source, 'published_set_ids').includes(val(model, 'set_id'))
        && ownership.every(key => same(source[key], model[key]));
}
function calendar(value: Json | undefined): readonly [number, number, number] | null {
    if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
    const [year = 0, month = 0, day = 0] = value.split('-').map(Number);
    return year >= 1 && year <= 9999 && month >= 1 && month <= 12 && day >= 1 && day <= daysInMonth(year, month) ? [year, month, day] : null;
}
function monthWindow(candidate: JsonObject, single: boolean): boolean {
    const window = object(candidate, 'window'), start = calendar(window['start']), end = calendar(window['end']);
    const months = arr(object(candidate, 'basis'), 'counted_months');
    if (!start || !end || !months.length || start[2] !== 1 || end[2] !== daysInMonth(end[0], end[1])) return false;
    if (single) return start[0] === end[0] && start[1] === end[1] && same(months as Json[], [String(window['start']).slice(0, 7)]);
    return months.every((month, index) => typeof month === 'string' && (index === 0 || typeof months[index - 1] === 'string' && String(months[index - 1]) < month))
        && months[0] === String(window['start']).slice(0, 7) && months[months.length - 1] === String(window['end']).slice(0, 7);
}

function publishedModelAnchor(station: Station, constants: ConstantSet, table: JsonObject, fields: JsonObject, epoch: string): readonly [string, number, JsonObject] | null {
    const model = constants.raw, digest = bindingHash(model), years = /^(\d+)-(\d+)$/.exec(epoch);
    if (!years) return null;
    const first = Number(years[1]), last = Number(years[2]);
    if (first < 1 || first > 9999 || last < 1 || last >= 9999) return null;
    const start = Date.parse(`${String(first).padStart(4, '0')}-01-01T00:00:00+00:00`), end = Date.parse(`${String(last + 1).padStart(4, '0')}-01-01T00:00:00+00:00`);
    for (const key of ['MTL', 'MHW', 'MLW', 'MHHW', 'MLLW']) {
        const published = table[key], field = object(fields, key), candidates: Pair[] = [];
        if (!finite(published) || field['name'] !== key || field['value'] !== published) continue;
        const method = ['MHHW', 'MLLW'].includes(key) ? 'sdk_harmonic_extremes_monthly_tidal_day_means_v1' : 'sdk_harmonic_extremes_event_means_v1';
        for (const source of rows(station.raw, 'source_records')) {
            if (!owns(source, model)) continue;
            for (const candidate of rows(source, 'retained_datums')) {
                const binding = object(candidate, 'input_binding'), window = object(candidate, 'window'), value = object(candidate, 'values')[key.toLowerCase()];
                if (candidate['kind'] !== 'computed' || candidate['method'] !== method || candidate['units'] !== 'm'
                    || !arr(object(candidate, 'reliability'), 'limitations').includes('published_anchor_alignment_only')
                    || object(candidate, 'frame')['kind'] !== 'harmonic_mean' || candidate['source_record_id'] !== source['source_record_id']
                    || candidate['set_id'] !== model['set_id'] || binding['set_id'] !== model['set_id'] || binding['constant_set_sha256'] !== digest
                    || binding['algorithm'] !== 'otc-predict-1' || binding['convention_id'] !== model['convention_id']
                    || binding['astro_table_id'] !== constants.convention.raw['astro_table_id']
                    || ['request_sha256', 'results_sha256', 'native_sha256', 'binary_sha256'].some(name => !hash(binding[name]))
                    || !finite(value) || typeof window['start'] !== 'string' || typeof window['end'] !== 'string'
                    || Math.floor((time(window['start'])?.getTime() ?? NaN) / 1000) !== start / 1000 || Math.floor((time(window['end'])?.getTime() ?? NaN) / 1000) !== end / 1000) continue;
                candidates.push([value, candidate]);
            }
        }
        if (candidates.length) {
            const chosen = candidates[0] as Pair;
            return candidates.some(([value]) => value !== chosen[0]) ? null : [key, chosen[0], chosen[1]];
        }
    }
    return null;
}

function publishedMslDatums(station: Station, constants: ConstantSet | null, raw: JsonObject): JsonObject {
    if (!constants || constants.quantity !== 'water_level') return raw;
    const named = {...object(raw, 'named')}, basis = {...object(raw, 'basis')}, additions = new Map<string, Pair[]>(), supersededAdditions = new Map<string, Pair[]>();
    const heightKeys = new Set(['stnd', 'navd88', 'vivd09', 'msl', 'mhhw', 'mhw', 'mtl', 'dtl', 'mlw', 'mllw', 'hat', 'lat', 'mhwn', 'mlwn', 'mhws', 'mlws']);
    for (const source of rows(station.raw, 'source_records')) {
        const ident = str(source, 'source_record_id');
        if (source['source'] !== 'noaa' || !ident || !/^\d+$/.test(ident)) continue;
        const metadata = object(source, 'original_metadata');
        for (const candidate of rows(source, 'retained_datums')) {
            const binding = object(candidate, 'input_binding'), frame = object(candidate, 'frame'), proof = object(candidate, 'basis');
            const epoch = str(proof, 'epoch'), digest = binding['sha256'];
            const resource = binding['source_url'] === endpoint + ident + '/supersededdatums.json?units=metric' ? 'supersededdatums' : 'datums', superseded = resource === 'supersededdatums';
            if (candidate['kind'] !== 'published' || candidate['units'] !== 'm' || candidate['source_record_id'] !== ident
                || frame['kind'] !== 'gauge_zero' || frame['name'] !== 'STND' || frame['tie_status'] !== 'source_declared'
                || !epoch || !hash(digest) || binding['source_url'] !== endpoint + ident + '/' + resource + '.json?units=metric') continue;
            const sourceMetadata = object(proof, 'source_metadata');
            if (superseded && (proof['historical'] !== true || binding['source_resource'] !== resource || binding['identity_station_id'] !== ident
                || sourceMetadata['self'] !== endpoint + ident + '/supersededdatums.json' || sourceMetadata['units'] !== 'meters' || sourceMetadata['epoch'] !== epoch)) continue;
            const values = object(candidate, 'values'), fields = object(proof, 'source_fields'), response = metadata[resource + '_response_json'];
            let table = values;
            if (response == null && !hash(binding['receipt_sha256'])) continue;
            if (response != null) {
                if (typeof response !== 'string' || bindingTextHash(response) !== digest || metadata[resource + '_response_sha256'] !== digest) continue;
                const body = parsed(response);
                if (!body || body['self'] !== endpoint + ident + '/' + resource + '.json' || body['units'] !== 'meters' || body['epoch'] !== epoch) continue;
                table = Object.fromEntries(rows(body, 'datums').map(row => [String(row['name']), val(row, 'value')]));
            }
            let msl = table['MSL'], anchor: ReturnType<typeof publishedModelAnchor> = null;
            if (msl == null) {
                anchor = publishedModelAnchor(station, constants, table, fields, epoch);
                if (!anchor) continue;
                msl = table[anchor[0]];
            } else if (!finite(msl) || response == null && object(fields, 'MSL')['value'] !== msl) continue;
            if (!finite(msl)) continue;
            const identity = parsed(metadata['identity_binding_json'] ?? '{}');
            if (!identity) continue;
            const model = constants.raw, original = object(identity, 'original_inventory_source_tuple');
            const sameGauge = model['source'] === 'noaa' && model['source_record_id'] === ident
                || identity['same_gauge_asserted'] === true && original['source'] === 'gesla' && model['source'] === 'gesla-fit'
                    && ['source_record_id', 'source_version'].every(key => same(original[key], model[key]));
            let flags: Json[] = [superseded || !sameGauge ? 'low' : 'medium', `bound via published MSL; assumes model mean = agency MSL (epoch ${epoch})`];
            if (anchor) {
                const proofBinding = object(anchor[2], 'input_binding');
                flags = ['low', `aligned via published ${anchor[0]} (${epoch}); model-computed ${anchor[0]} matched`,
                    'assumes published and modeled tidal anchors coincide; no surveyed tie or accuracy asserted', 'never default; explicit named datum only',
                    `model anchor set ${String(model['set_id'])}; model SHA256 ${String(proofBinding['constant_set_sha256'])}`,
                    `model anchor request SHA256 ${String(proofBinding['request_sha256'])}; results SHA256 ${String(proofBinding['results_sha256'])}`];
            }
            if (superseded) flags.push(`superseded NOAA epoch${epoch.replaceAll('-', '–')}, published`, 'no current-epoch or current-profile tie is asserted', 'never default; explicit named datum only');
            if (!sameGauge) flags.push('different-model binding; no same-gauge or surveyed frame tie asserted');
            if (!anchor && object(object(raw, 'basis'), 'msl')['epoch'] !== epoch) flags.push('model and agency MSL epochs differ or model epoch is unknown');
            const mean = raw['zero'] === 'harmonic_mean' ? 0 : val(raw, 'msl_offset_m');
            for (const [key, value] of Object.entries(values)) {
                const name = key.toLowerCase(), field = object(fields, key);
                if (superseded && name !== 'stnd' || anchor && !['stnd', 'navd88'].includes(name)) continue;
                if (!heightKeys.has(name) || Object.hasOwn(named, name) || !finite(value) || field['name'] !== key || field['value'] !== value || table[key] !== value) continue;
                add(superseded ? supersededAdditions : additions, name, [value - msl + (anchor?.[1] ?? 0) + (typeof mean === 'number' ? mean : 0), {
                    kind: 'published', method: anchor ? 'published_anchor_binding' : 'published_msl_binding', source_name: 'NOAA ' + ident,
                    epoch, uncertainty_m: null, flags, ...(anchor ? {data_span: val(anchor[2], 'window')} : {}), _retained: true, _retained_mean: mean === null}]);
            }
        }
    }
    for (const [key, candidates] of additions) {
        const msl = candidates.filter(([, item]) => item['method'] === 'published_msl_binding'), selected = msl.length ? msl : candidates;
        if (selected.length === 1) [named[key], basis[key]] = selected[0] as Pair;
    }
    if (!Object.hasOwn(named, 'stnd') && !additions.get('stnd')?.length) {
        const candidates = supersededAdditions.get('stnd') ?? [], msl = candidates.filter(([, item]) => item['method'] === 'published_msl_binding'), selected = msl.length ? msl : candidates;
        if (selected.length === 1) [named['stnd'], basis['stnd']] = selected[0] as Pair;
    }
    return {...raw, named, basis};
}

function observedDatumCandidates(station: Station, constants: ConstantSet | null): Map<string, Pair[]> {
    const additions = new Map<string, Pair[]>();
    if (!constants) return additions;
    const model = constants.raw, datum = object(model, 'datum'), provenance = object(model, 'provenance'), zero = datum['msl_offset_m'];
    if (model['source'] !== 'gesla-fit' || model['quantity'] !== 'water_level' || !finite(zero) || !object(model, 'time_base')['published']) return additions;
    const convention = constants.convention.raw;
    if (convention['phase_reference'] !== 'greenwich_utc' || convention['v0_model'] !== 'schureman_tcd' || convention['nodal_handling'] !== 'f_u_at_prediction') return additions;
    const modelSha = bindingHash(model), fields = ['constant_set_sha256', 'model_tcd_sha256', 'source_candidate_sha256'];
    for (const source of rows(station.raw, 'source_records')) {
        if (!owns(source, model, 'gesla')) continue;
        for (const candidate of rows(source, 'retained_datums')) {
            const proof = object(candidate, 'input_binding'), frame = object(candidate, 'frame');
            if (candidate['kind'] !== 'observed' || candidate['method'] !== 'first_reduction' || candidate['units'] !== 'm' || frame['kind'] !== 'gauge_zero'
                || candidate['set_id'] !== model['set_id'] || candidate['source_record_id'] !== source['source_record_id'] || candidate['uncertainty_m'] != null
                || [...fields, 'fit_sha256', 'tcd_sha256', 'member_sha256'].some(key => typeof proof[key] !== 'string' || String(proof[key]).length !== 64)
                || proof['constant_set_sha256'] !== modelSha || proof['station_id'] !== station.station_id || proof['set_id'] !== model['set_id']
                || proof['source_record_id'] !== source['source_record_id'] || !arr(provenance, 'input_sha256').includes(val(proof, 'member_sha256'))
                || proof['model_tcd_sha256'] !== provenance['tcd_sha256'] || proof['model_tcd_sha256'] !== convention['tables_sha256']
                || !same(proof['time_base'], model['time_base']) || !same(proof['fit_segment'], model['fit_segment'])) continue;
            const originalZero = object(proof, 'original_zero');
            if (zeroKeys.some(key => !Object.hasOwn(originalZero, key) || !same(originalZero[key], datum[key]))) continue;
            const original = bindingWithout(candidate, ['input_binding']);
            original['input_binding'] = bindingWithout(proof, fields);
            if (bindingHash(original) !== proof['source_candidate_sha256'] || !rows(source, 'retained_datums').some(row => same(row, original)) || !monthWindow(candidate, false)) continue;
            const reliability = object(candidate, 'reliability'), window = object(candidate, 'window');
            const flags = [...arr(reliability, 'limitations'), 'observed gauge_zero converted using authenticated own-model zero; no surveyed tie asserted', `observed window ${String(window['start'])} to ${String(window['end'])}`];
            const local = {...candidate, _observed_bound: true, reliability: {...reliability, limitations: flags}};
            for (const [key, value] of Object.entries(object(candidate, 'values'))) if (finite(value)) add(additions, key, [value, local]);
        }
    }
    return additions;
}

function ticonMslDatums(station: Station, constants: ConstantSet | null, raw: JsonObject): JsonObject {
    if (!constants || constants.source !== 'ticon-4' || constants.quantity !== 'water_level') return raw;
    const model = constants.raw;
    if (object(model, 'datum')['msl_offset_m'] != null || !object(model, 'time_base')['published']) return raw;
    const named = {...object(raw, 'named')}, basis = {...object(raw, 'basis')}, additions = new Map<string, Pair[]>();
    for (const source of rows(station.raw, 'source_records')) {
        if (!owns(source, model, 'ticon')) continue;
        for (const candidate of rows(source, 'retained_datums')) {
            const proof = object(candidate, 'input_binding'), originalZero = object(proof, 'original_zero');
            if (candidate['kind'] !== 'observed' || candidate['method'] !== 'first_reduction' || candidate['units'] !== 'm' || object(candidate, 'frame')['kind'] !== 'gauge_zero'
                || candidate['set_id'] !== model['set_id'] || candidate['source_record_id'] !== source['source_record_id'] || candidate['uncertainty_m'] != null
                || proof['station_id'] !== station.station_id || proof['set_id'] !== model['set_id'] || proof['source_record_id'] !== source['source_record_id']
                || !same(proof['time_base'], model['time_base']) || !same(proof['fit_segment'], model['fit_segment'])
                || zeroKeys.some(key => !Object.hasOwn(originalZero, key) || originalZero[key] !== null)
                || ['member_sha256', 'fit_sha256'].some(key => !hash(proof[key]))) continue;
            const values = object(candidate, 'values'), msl = values['msl'];
            if (!finite(msl)) continue;
            const flags = ['low', 'assumes model mean = observed MSL (TICON same-frame), not an exact tie', 'never default; explicit named datum only', ...arr(object(candidate, 'reliability'), 'limitations')];
            for (const key of ['mhhw', 'mllw']) {
                const value = values[key];
                if (!Object.hasOwn(named, key) && finite(value)) add(additions, key, [value - msl, {
                    kind: 'observed', method: 'ticon_observed_msl_binding', source_name: 'TICON ' + String(source['source_record_id']),
                    data_span: val(candidate, 'window'), uncertainty_m: null, flags, _retained: true, _retained_mean: true}]);
            }
        }
    }
    for (const [key, candidates] of additions) if (candidates.length === 1) [named[key], basis[key]] = candidates[0] as Pair;
    return {...raw, named, basis};
}

function chsMwlDatums(release: Release, station: Station, constants: ConstantSet | null, raw: JsonObject): JsonObject {
    if (!constants || constants.quantity !== 'water_level' || Object.hasOwn(object(raw, 'named'), 'llwlt')) return raw;
    const typeIds: Record<string, string> = {mwl: '5cec2eba3d0f4a04cc64d5d2', llwlt: '5cec2eba3d0f4a04cc64d5d3'}, bridges: Pair[] = [];
    for (const source of rows(station.raw, 'source_records')) {
        const ident = str(source, 'source_record_id');
        if (source['source'] !== 'chs-iwls' || !ident) continue;
        const licence = release.licence(str(source, 'licence_id') ?? '');
        if (release._commercialOnly && licence?.commercial_use !== true) continue;
        const metadata = object(source, 'original_metadata'), response = metadata['metadata_response_json'], digest = metadata['metadata_response_sha256'];
        const url = 'https://api-iwls.dfo-mpo.gc.ca/api/v1/stations/' + ident + '/metadata', inputs = arr(object(source, 'provenance'), 'input_sha256');
        if (typeof response !== 'string' || bindingTextHash(response) !== digest || !inputs.includes(digest ?? null) || metadata['metadata_response_url'] !== url) continue;
        const body = parsed(response);
        if (!body || body['id'] !== ident || !same(body['code'], metadata['station_code']) || !Array.isArray(body['heights'])) continue;
        const pair = new Map<string, Pair[]>([['mwl', []], ['llwlt', []]]);
        for (const candidate of rows(source, 'retained_datums')) {
            const proof = object(candidate, 'input_binding'), basis = object(candidate, 'basis'), sourceResponse = object(proof, 'source_response');
            const registry = object(proof, 'height_type_registry'), units = object(proof, 'unit_registry'), heightType = object(registry, 'height_type'), phenomenon = object(units, 'phenomenon'), frame = object(candidate, 'frame'), index = sourceResponse['source_row_index'];
            if (candidate['kind'] !== 'published' || candidate['units'] !== 'm' || candidate['source_record_id'] !== ident || candidate['uncertainty_m'] != null
                || frame['kind'] !== 'unknown' || frame['tie_status'] !== 'unknown' || basis['epoch'] != null || basis['reference'] != null
                || !same(basis['source_licence_id'], source['licence_id']) || sourceResponse['sha256'] !== digest || sourceResponse['source_url'] !== url || sourceResponse['source_field'] !== 'heights'
                || typeof index !== 'number' || !Number.isInteger(index) || index < 0 || index >= body['heights'].length
                || !inputs.includes(val(registry, 'sha256')) || !inputs.includes(val(units, 'sha256')) || phenomenon['unit'] !== 'm' || phenomenon['code'] !== 'wl'
                || !same(heightType['phenomenonId'], phenomenon['id'])) continue;
            const row = body['heights'][index];
            if (!isObject(row) || !same(row, basis['source_fields'])) continue;
            for (const [key, typeId] of Object.entries(typeIds)) {
                const value = object(candidate, 'values')[key];
                if (basis['source_name'] === key.toUpperCase() && heightType['code'] === key.toUpperCase() && heightType['id'] === typeId && row['heightTypeId'] === typeId
                    && finite(value) && finite(row['value']) && value === row['value']) add(pair, key, [value, candidate]);
            }
        }
        if ([...pair.values()].some(candidates => candidates.length !== 1)) continue;
        const [mwl, mwlCandidate] = pair.get('mwl')?.[0] as Pair, [target, targetCandidate] = pair.get('llwlt')?.[0] as Pair;
        if (!same(mwlCandidate['frame'], targetCandidate['frame'])) continue;
        const flags: Json[] = ['low', 'bound via CHS MWL; assumes model mean = CHS MWL; frame/epoch undeclared by CHS', 'never default; explicit named datum only'];
        for (const candidate of [mwlCandidate, targetCandidate]) {
            flags.push(...arr(object(candidate, 'reliability'), 'limitations'));
            const rights = str(object(candidate, 'basis'), 'rights_limitation');
            if (rights) flags.push(rights);
            flags.push('CHS source ' + ident + '; candidate SHA256 ' + bindingHash(candidate));
        }
        const mean = raw['zero'] === 'harmonic_mean' ? 0 : val(raw, 'msl_offset_m');
        bridges.push([target - mwl + (typeof mean === 'number' ? mean : 0), {kind: 'published', method: 'chs_mwl_binding', source_name: 'CHS ' + String(body['code']),
            epoch: null, uncertainty_m: null, flags: [...new Set(flags.filter(Boolean))], _retained: true, _retained_mean: mean === null}]);
    }
    if (bridges.length !== 1) return raw;
    const [value, provenance] = bridges[0] as Pair;
    return {...raw, named: {...object(raw, 'named'), llwlt: value}, basis: {...object(raw, 'basis'), llwlt: provenance}};
}

function ownSeriesStnd(station: Station, constants: ConstantSet | null, raw: JsonObject): JsonObject {
    const zero = raw['msl_offset_m'];
    if (!constants || constants.source !== 'gesla-fit' || constants.quantity !== 'water_level' || Object.hasOwn(object(raw, 'named'), 'stnd')
        || ![null, 'gauge_zero'].includes(val(raw, 'zero') as string | null) || ![null, 'Station Datum'].includes(val(raw, 'zero_name') as string | null) || !finite(zero)) return raw;
    const model = constants.raw, labels = ['Station Datum', 'USGS Station Datum (see station page for tie to geocentric datum)'], matches: JsonObject[] = [];
    for (const source of rows(station.raw, 'source_records')) {
        if (!owns(source, model, 'gesla')) continue;
        const metadata = object(source, 'original_metadata'), label = str(metadata, 'DATUM INFORMATION'), member = metadata['original_member_sha256'];
        if (!label || !labels.includes(label) || metadata['FILE NAME'] !== model['source_record_id'] || !hash(member) || !arr(object(model, 'provenance'), 'input_sha256').includes(member)) continue;
        const header = parsed(metadata['original_row_json'] ?? '{}');
        if (!header || header['DATUM INFORMATION'] !== label || header['FILE NAME'] !== model['source_record_id']) continue;
        matches.push({kind: 'published', method: 'own_series_station_datum', source_name: 'GESLA own series ' + String(source['source_record_id']), epoch: null,
            uncertainty_m: null, _retained: true, _retained_mean: false,
            flags: ['OWN-SERIES ' + label + '; authenticated GESLA series origin', 'NOAA STND or surveyed-plane equivalence is not established',
                'uncertainty unproved; no numeric uncertainty asserted', 'never default; explicit named datum only', 'own series member SHA256 ' + member,
                ...(label === labels[1] ? ['geocentric tie is not established; source wording retained without inferring a transform'] : [])]});
    }
    return matches.length === 1 ? {...raw, named: {...object(raw, 'named'), stnd: 0}, basis: {...object(raw, 'basis'), stnd: matches[0] as JsonObject}} : raw;
}

/** @internal */
export interface MonthlyProfile {
    offsetId: string;
    model: ConstantSet;
    source: JsonObject;
    candidate: JsonObject;
    msl: number;
    order: readonly [number, number, boolean, string];
}

/** @internal Effective view only; source objects remain untouched. */
export function retainedDatum(release: Release, station: Station, constants: ConstantSet | null = null, offsets: JsonObject | null = null): JsonObject {
    const model = constants?.raw ?? {}, raw = object(offsets ?? model, 'datum');
    const named = {...object(raw, 'named')}, basis = {...object(raw, 'basis')}, additions = new Map<string, Pair[]>();
    for (const source of rows(station.raw, 'source_records')) {
        for (const candidate of rows(source, 'retained_datums')) {
            if (candidate['kind'] !== 'computed' || candidate['units'] !== 'm' || arr(object(candidate, 'reliability'), 'limitations').includes('published_anchor_alignment_only')
                || candidate['source_record_id'] !== source['source_record_id']) continue;
            const frame = object(candidate, 'frame'), binding = object(candidate, 'input_binding');
            if (!offsets) {
                if (!constants || frame['kind'] !== 'harmonic_mean' || candidate['set_id'] !== model['set_id'] || sourceName(source) !== model['source']
                    || ownership.some(key => !same(source[key], model[key])) || binding['set_id'] !== model['set_id'] || binding['constant_set_sha256'] !== bindingHash(model)) continue;
            } else {
                const method = candidate['method'];
                if (!['noaa_subordinate_reference_datums_v1', 'noaa_subordinate_mtl_msl_proxy_v1'].includes(String(method))
                    || frame['kind'] !== 'unknown' || frame['name'] !== 'NOAA subordinate MLLW' || object(offsets, 'datum')['zero_name'] !== 'MLLW') continue;
                const proofBasis = object(candidate, 'basis'), native = object(proofBasis, 'native_offsets');
                const keys = ['reference_station_id', 'height_adjusted_type', 'height_offset_high', 'height_offset_low', 'time_offset_high_min', 'time_offset_low_min'];
                if (keys.some(key => !Object.hasOwn(native, key) || !same(native[key], offsets[key]))
                    || offsets['source_record_id'] != null && ['source', 'source_record_id', 'source_version'].some(key => !same(offsets[key], source[key]))) continue;
                const own = object(binding, 'published_offsets'), reference = object(binding, 'published_reference');
                if (['source', 'source_record_id', 'source_version'].some(key => !same(own[key], source[key])) || reference['native_station_id'] !== offsets['reference_station_id']) continue;
                const referenceStation = release._activeStation(str(reference, 'native_station_id') ?? '');
                if (!referenceStation || !rows(referenceStation.raw, 'source_records').some(record => same(record['source'], reference['source']) && same(record['source_record_id'], reference['source_record_id'])
                    && rows(record, 'retained_datums').some(datum => datum['kind'] === 'published' && same(object(datum, 'input_binding')['sha256'], reference['sha256']) && same(object(datum, 'input_binding')['source_url'], reference['source_url'])))) continue;
                if ([own, reference].some(proof => typeof proof['response_json'] !== 'string' || bindingTextHash(proof['response_json']) !== proof['sha256'])) continue;
                const published = parsed(own['response_json']), referenceBody = parsed(reference['response_json']);
                if (!published || !referenceBody || own['source_url'] !== endpoint + String(source['source_record_id']) + '/tidepredoffsets.json'
                    || !same(published['refStationId'], reference['source_record_id']) || !same(own['reference_source_record_id'], reference['source_record_id'])
                    || referenceBody['self'] !== endpoint + String(reference['source_record_id']) + '/datums.json' || referenceBody['units'] !== 'meters' || !same(proofBasis['reference_epoch'], referenceBody['epoch'])) continue;
                const operation = published['heightAdjustedType'], factor = operation === 'F' ? 0.3048 : 1;
                const adjustments: readonly (readonly [string, string, number])[] = [['height_offset_high', 'heightOffsetHighTide', factor], ['height_offset_low', 'heightOffsetLowTide', factor], ['time_offset_high_min', 'timeOffsetHighTide', 1], ['time_offset_low_min', 'timeOffsetLowTide', 1]];
                if (!['R', 'F'].includes(String(operation)) || offsets['height_adjusted_type'] !== (operation === 'F' ? 'A' : 'R')
                    || adjustments.some(([key, field, scale]) => !finite(published[field]) || !finite(offsets[key]) || Math.abs(published[field] * scale - offsets[key]) > 1e-12)) continue;
                if (method === 'noaa_subordinate_mtl_msl_proxy_v1' && (proofBasis['approximation'] !== 'approximation: MTL used as MSL proxy, subordinate-derived'
                    || proofBasis['proxy_of'] !== 'derived_mtl' || proofBasis['never_default'] !== true || object(candidate, 'reliability')['status'] !== 'low')) continue;
            }
            for (const [key, value] of Object.entries(object(candidate, 'values'))) if (!intervals.has(key) && !Object.hasOwn(named, key) && finite(value)) add(additions, key, [value, candidate]);
        }
    }
    if (!offsets) for (const [key, candidates] of observedDatumCandidates(station, constants)) if (!additions.has(key)) additions.set(key, candidates);
    for (const [key, candidates] of additions) {
        if (Object.hasOwn(named, key) || intervals.has(key)) continue;
        let [value, candidate] = candidates[0] as Pair;
        if (candidates.length !== 1) {
            const semantics = bindingWithout(candidate, ['input_binding']);
            if (candidates.some(([otherValue, other]) => other['kind'] !== 'computed' || otherValue !== value || !same(bindingWithout(other, ['input_binding']), semantics))) continue;
            const encoded = candidates.map(([, item]) => bindingJson(item)).sort(lexical);
            const provenance = encoded.map(text => 'retained source ' + String(candidate['source_record_id']) + '; candidate SHA256 ' + bindingTextHash(text));
            [value, candidate] = [...candidates].sort((left, right) => lexical(bindingJson(left[1]), bindingJson(right[1])))[0] as Pair;
            const reliability = object(candidate, 'reliability');
            candidate = {...candidate, reliability: {...reliability, limitations: [...arr(reliability, 'limitations'), ...provenance]}};
        }
        const reliability = object(candidate, 'reliability'), label = object(candidate, 'basis')['approximation'];
        named[key] = value;
        basis[key] = {kind: val(candidate, 'kind'), method: val(candidate, 'method'), uncertainty_m: val(candidate, 'uncertainty_m'),
            flags: [reliability['status'], label].filter((value): value is Json => Boolean(value)).concat([...arr(reliability, 'limitations')]),
            data_span: val(candidate, 'window'), _retained: true, _retained_mean: !offsets && !candidate['_observed_bound']};
    }
    const effective = {...raw, named, basis};
    if (offsets) return effective;
    return ownSeriesStnd(station, constants, chsMwlDatums(release, station, constants, ticonMslDatums(station, constants, publishedMslDatums(station, constants, effective))));
}

/** @internal Authenticated explicit monthly profiles. */
export function observedMonthlyProfiles(station: Station): MonthlyProfile[] {
    const profiles = new Map<string, MonthlyProfile>(), ambiguous = new Set<string>();
    for (const source of rows(station.raw, 'source_records')) {
        const modelSource = {ticon: 'ticon-4', gesla: 'gesla-fit'}[str(source, 'source') ?? ''];
        if (!modelSource) continue;
        for (const candidate of rows(source, 'retained_datums')) {
            const binding = object(candidate, 'input_binding'), model = station.constantSet(str(candidate, 'set_id') ?? ''), originalZero = object(binding, 'original_zero');
            if (candidate['kind'] !== 'observed' || candidate['method'] !== 'monthly_tabulation' || candidate['units'] !== 'm' || candidate['uncertainty_m'] != null
                || object(candidate, 'frame')['kind'] !== 'gauge_zero' || !model || model.source !== modelSource || model.quantity !== 'water_level' || !owns(source, model.raw)
                || candidate['source_record_id'] !== source['source_record_id'] || binding['station_id'] !== station.station_id || binding['set_id'] !== model.set_id
                || binding['source_record_id'] !== source['source_record_id'] || !same(binding['time_base'], model.raw['time_base']) || !same(binding['fit_segment'], model.raw['fit_segment'])
                || zeroKeys.some(key => !Object.hasOwn(originalZero, key) || originalZero[key] !== null) || ['member_sha256', 'fit_sha256'].some(key => !hash(binding[key])) || !monthWindow(candidate, true)) continue;
            const window = object(candidate, 'window'), msl = object(candidate, 'values')['msl'];
            if (!finite(msl)) continue;
            const identity: JsonObject = {set_id: model.set_id, window, ...Object.fromEntries(['source', ...ownership].map(key => [key, val(source, key)])),
                member_sha256: val(binding, 'member_sha256'), fit_sha256: val(binding, 'fit_sha256')};
            const handle = station.station_id + '/observed-monthly/' + bindingHash(identity);
            const first = Date.parse(String(window['start'])), last = Date.parse(String(window['end']));
            const profile: MonthlyProfile = {offsetId: handle, model, source, candidate, msl, order: [-(last - first), -last, model.set_id !== station.raw['recommended_set_id'], model.set_id]};
            const previous = profiles.get(handle);
            if (previous && !same(previous.candidate, candidate)) ambiguous.add(handle);
            profiles.set(handle, profile);
        }
    }
    return [...profiles.values()].filter(profile => !ambiguous.has(profile.offsetId)).sort((left, right) => left.order[0] - right.order[0] || left.order[1] - right.order[1] || Number(left.order[2]) - Number(right.order[2]) || (left.order[3] < right.order[3] ? -1 : left.order[3] > right.order[3] ? 1 : 0));
}

/** @internal Typed-only handle for ordinary preserved profiles. */
export function subordinateOffsetId(stationId: string, offsets: JsonObject): string | null {
    const reference = str(offsets, 'reference_station_id');
    return str(offsets, 'offset_id') ?? (reference ? `${stationId}/subordinate-offsets/${reference}` : null);
}

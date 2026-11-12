"""Immutable prediction values; local zone rules are loaded only by to_local."""
from __future__ import annotations

from dataclasses import dataclass, field, replace
from datetime import datetime
from typing import Any, Literal, Mapping
from .._enums import ExtremeType, CurrentEventType, PredictionMethod
from .._errors import UnknownTimeZoneError, LocalTimeUnavailableError


class _LocalItem:
    __slots__ = ()
    _local: datetime | None

    def local_datetime(self):
        return self._local


class _LocalResult:
    __slots__ = ()

    def to_local(self, tz='station'):
        from ._local import localize
        return localize(self, tz)


@dataclass(frozen=True, slots=True)
class DatumPredictionBinding:
    chart_datum: str | None
    status: Literal['bound', 'qualified', 'unbound']
    limitations: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class DatumDeclaration:
    scope: Literal['set', 'offset', 'station']
    set_id: str | None
    source: str | None
    source_record_id: str | None
    source_version: str | None
    disposition: str | None
    licence_id: str | None
    upstream_licence_id: str | None
    published_set_ids: tuple[str, ...]
    field_path: str
    candidate: Any
    provenance: Mapping[str, Any] | None


@dataclass(frozen=True, slots=True)
class DatumAlternativePath:
    kind: Literal['set', 'offset']
    set_id: str | None
    offset_id: str | None
    reference_station_id: str | None
    chart_datum: str | None
    datum: Mapping[str, Any] | None
    qualifications: tuple[Mapping[str, Any], ...]


@dataclass(frozen=True, slots=True)
class DatumSources:
    station_id: str
    selected_set_id: str | None
    prediction_binding: DatumPredictionBinding
    declarations: tuple[DatumDeclaration, ...]
    alternative_paths: tuple[DatumAlternativePath, ...]


@dataclass(frozen=True, slots=True)
class HeightPoint(_LocalItem):
    time: datetime
    height_m: float
    units: str = field(default='meters', kw_only=True)
    local_time: str | None = field(default=None, kw_only=True)
    utc_offset_s: int | None = field(default=None, kw_only=True)
    _local: datetime | None = field(default=None, repr=False, compare=False, kw_only=True)

    @property
    def height(self) -> float:
        return self.height_m / 0.3048 if self.units == 'feet' else self.height_m

@dataclass(frozen=True, slots=True)
class Extreme(_LocalItem):
    time: datetime
    type: ExtremeType
    height_m: float
    units: str = field(default='meters', kw_only=True)
    local_time: str | None = field(default=None, kw_only=True)
    utc_offset_s: int | None = field(default=None, kw_only=True)
    _local: datetime | None = field(default=None, repr=False, compare=False, kw_only=True)

    @property
    def height(self) -> float:
        return self.height_m / 0.3048 if self.units == 'feet' else self.height_m

@dataclass(frozen=True, slots=True)
class CurrentPoint(_LocalItem):
    time: datetime
    velocity_major_ms: float
    velocity_minor_ms: float
    speed_ms: float
    direction_deg: float | None
    units: str = field(default='m/s', kw_only=True)
    local_time: str | None = field(default=None, kw_only=True)
    utc_offset_s: int | None = field(default=None, kw_only=True)
    _local: datetime | None = field(default=None, repr=False, compare=False, kw_only=True)

    @property
    def velocity_major(self) -> float:
        return self.velocity_major_ms / (1852.0 / 3600.0) if self.units == 'knots' else self.velocity_major_ms

    @property
    def velocity_minor(self) -> float:
        return self.velocity_minor_ms / (1852.0 / 3600.0) if self.units == 'knots' else self.velocity_minor_ms

    @property
    def speed(self) -> float:
        return self.speed_ms / (1852.0 / 3600.0) if self.units == 'knots' else self.speed_ms

@dataclass(frozen=True, slots=True)
class CurrentEvent(_LocalItem):
    time: datetime
    type: CurrentEventType
    velocity_ms: float
    direction_deg: float | None
    units: str = field(default='m/s', kw_only=True)
    local_time: str | None = field(default=None, kw_only=True)
    utc_offset_s: int | None = field(default=None, kw_only=True)
    _local: datetime | None = field(default=None, repr=False, compare=False, kw_only=True)

    @property
    def velocity(self) -> float:
        return self.velocity_ms / (1852.0 / 3600.0) if self.units == 'knots' else self.velocity_ms


@dataclass(frozen=True, slots=True)
class HeightSeries(_LocalResult):
    items: tuple[HeightPoint, ...]
    units: str = field(default='meters', kw_only=True)
    station_id: str | None = None
    timezone: str | None = None
    method: PredictionMethod | None = None
    set_id: str | None = None
    convention_id: str | None = None
    astro_table_id: str | None = None
    requested_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    resolved_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    selection_status: Literal['measured', 'unmeasured'] | None = field(default=None, kw_only=True)
    selection_evidence: str | None = field(default=None, kw_only=True)
    source: str | None = field(default=None, kw_only=True)
    reference_station_id: str | None = None
    reference_bin: int | None = None
    datum: str | None = None
    datum_name: str | None = None
    datum_kind: str | None = None
    datum_uncertainty_m: float | None = None
    tz: str | None = None
    tz_version: str | None = None
    release: str | None = None
    algorithm: str | None = None
    offset_id: str | None = None
    offset_source: str | None = None
    offset_source_version: str | None = None
    historical_offsets: bool = False
    current_validity: str | None = None
    current_accuracy: str | None = None
    reference_set_id: str | None = None
    reference_source_version: str | None = None
    reference_2020_equivalence: str | None = None
    source_note: str | None = None


@dataclass(frozen=True, slots=True)
class ExtremeList(_LocalResult):
    items: tuple[Extreme, ...]
    units: str = field(default='meters', kw_only=True)
    station_id: str | None = None
    timezone: str | None = None
    method: PredictionMethod | None = None
    set_id: str | None = None
    convention_id: str | None = None
    astro_table_id: str | None = None
    requested_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    resolved_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    selection_status: Literal['measured', 'unmeasured'] | None = field(default=None, kw_only=True)
    selection_evidence: str | None = field(default=None, kw_only=True)
    source: str | None = field(default=None, kw_only=True)
    reference_station_id: str | None = None
    reference_bin: int | None = None
    datum: str | None = None
    datum_name: str | None = None
    datum_kind: str | None = None
    datum_uncertainty_m: float | None = None
    tz: str | None = None
    tz_version: str | None = None
    release: str | None = None
    algorithm: str | None = None
    offset_id: str | None = None
    offset_source: str | None = None
    offset_source_version: str | None = None
    historical_offsets: bool = False
    current_validity: str | None = None
    current_accuracy: str | None = None
    reference_set_id: str | None = None
    reference_source_version: str | None = None
    reference_2020_equivalence: str | None = None
    source_note: str | None = None


@dataclass(frozen=True, slots=True)
class CurrentSeries(_LocalResult):
    items: tuple[CurrentPoint, ...]
    units: str = field(default='m/s', kw_only=True)
    station_id: str | None = None
    timezone: str | None = None
    method: PredictionMethod | None = None
    set_id: str | None = None
    convention_id: str | None = None
    astro_table_id: str | None = None
    requested_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    resolved_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    selection_status: Literal['measured', 'unmeasured'] | None = field(default=None, kw_only=True)
    selection_evidence: str | None = field(default=None, kw_only=True)
    source: str | None = field(default=None, kw_only=True)
    reference_station_id: str | None = None
    reference_bin: int | None = None
    datum: str | None = None
    datum_name: str | None = None
    datum_kind: str | None = None
    datum_uncertainty_m: float | None = None
    bin_number: int | None = None
    tz: str | None = None
    tz_version: str | None = None
    release: str | None = None
    algorithm: str | None = None


@dataclass(frozen=True, slots=True)
class CurrentEventList(_LocalResult):
    items: tuple[CurrentEvent, ...]
    units: str = field(default='m/s', kw_only=True)
    station_id: str | None = None
    timezone: str | None = None
    method: PredictionMethod | None = None
    set_id: str | None = None
    convention_id: str | None = None
    astro_table_id: str | None = None
    requested_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    resolved_profile: Literal['observed-best', 'official'] | None = field(default=None, kw_only=True)
    selection_status: Literal['measured', 'unmeasured'] | None = field(default=None, kw_only=True)
    selection_evidence: str | None = field(default=None, kw_only=True)
    source: str | None = field(default=None, kw_only=True)
    reference_station_id: str | None = None
    reference_bin: int | None = None
    datum: str | None = None
    datum_name: str | None = None
    datum_kind: str | None = None
    datum_uncertainty_m: float | None = None
    bin_number: int | None = None
    omitted_event_types: tuple[CurrentEventType, ...] | None = None
    tz: str | None = None
    tz_version: str | None = None
    release: str | None = None
    algorithm: str | None = None


def _with_units(result, units):
    """Attach presentation metadata after all SI calculations are complete."""
    if result.units == units:
        return result
    return replace(result, units=units, items=tuple(replace(item, units=units) for item in result.items))


@dataclass(frozen=True, slots=True)
class DatumLevel:
    key: str | None
    value_m: float
    above_chart_m: float | None
    kind: str | None
    method: str | None
    source_name: str | None
    epoch: Any
    data_span: Any
    control_station_id: str | None
    control_set_id: str | None
    control_source_id: str | None
    uncertainty_m: float | None
    uncertainty_basis: str | None
    flags: tuple[str, ...]
    fallback: Mapping[str, Any] | None = None


@dataclass(frozen=True, slots=True)
class DatumInfo:
    set_id: str | None
    zero: str | None
    zero_name: str | None
    chart_datum: str | None
    msl_offset_m: float | None
    levels: tuple[DatumLevel, ...]


@dataclass(frozen=True, slots=True)
class Ranges:
    mn: float | None
    gt: float | None
    dhq: float | None
    dlq: float | None

# opentideconstants (Python)

The Python SDK for [OpenTideConstants](https://opentideconstants.org), an open dataset of harmonic tidal
constants. Standard library only; Python 3.10 or later. Code licence: MIT. Each constant set carries its own
data licence; see [Data licences](#data-licences).

```
pip install opentideconstants
```

The current release is 0.1.2. The earlier `0.0.0` package only reserved the name.

## Quickstart

```python
from opentideconstants import OpenTideConstants

with OpenTideConstants() as otc:                      # the latest release, cached on disk
    # station(), station_by_alias() and nearest() return None when nothing matches; search() returns a tuple
    st = otc.station_by_alias("noaa", "9414290")
    if st is None:
        hits = otc.search(name="san fran", limit=1)
        st = hits[0] if hits else None
    if st is not None and st.recommended_set is not None:
        cs = st.recommended_set
        m2 = cs.constituent("M2")                     # None when the set has no M2
        if m2 is not None:
            # metres and degrees; the phase is a lag in the set's convention (cs.convention.phase_reference,
            # for example greenwich_utc or local)
            print(st.name, m2.amplitude_m, m2.phase_deg, cs.convention.phase_reference)
        print(otc.attribution([st]))
```

Over the network, `near` and `bbox` read the station records they need in a few batched requests, and cache them:

```python
from opentideconstants import OpenTideConstants

with OpenTideConstants() as otc:
    for hit in otc.near(lat=37.8, lon=-122.4, radius_km=25, limit=5):
        print(hit.station.station_id, hit.distance_km)
    for station in otc.bbox(south=37.7, west=-122.5, north=37.9, east=-122.3, limit=10):
        print(station.station_id, station.name)
    # west > east includes both sides of the date line.
    pacific = otc.bbox(south=-25, west=170, north=-10, east=-170, limit=5)
```

`bbox` returns a tuple in station-ID order with inclusive bounds. It accepts the same discovery filters
as `stations`, and applies `limit` after filtering. The same method is available on a held `otc.release`.

In production, pin a release: `OpenTideConstants(release="20261130")`. Offline: `offline=True` (or
`OPENTIDECONSTANTS_OFFLINE=1`). Low memory: `mode="stream"`.

To bundle a release, run `otc.download("20261130", to="data/", formats=["jsonl"])`.
The `jsonl` selector requests the logical format. The release determines its physical files.
For a BGZF release, open the archive with `OpenTideConstants(file="data/OTC_20261130.jsonl.gz")`.
Keep the complete bundle together: `.jsonl.gz`, `.jsonl.gz.gzi`, `.index-v1.json.gz`,
`.station-index.json.gz`, `.meta.json` and `.sha256`, all with the same `OTC_20261130` prefix.
For a legacy JSONL release, open `data/OTC_20261130.jsonl` with its matching `.meta.json` and `.sha256`.
The manifest lets the SDK check the bundle (`loaded_from` is `file`).
`20261130` is the current release at the time of writing. Select a release available from your data endpoint.

Every error the SDK raises is a subclass of `OpenTideConstantsError` and has a stable `.code`. A lookup that
finds nothing returns `None` instead of raising, so check the result before you use it. Import the names you
use: `from opentideconstants import *` replaces the built-in FileExistsError in your module with the SDK's
`FileExistsError`, so `except FileExistsError` no longer catches the OS error of `os.mkdir` or `open(path, "x")`.

**Redirected station ids.** A release can merge duplicate stations. The removed id stays in the release as a
tombstone, and its `merged_into` names the station that now holds its records. `station()`, `require_station()` and
each call that takes a station id (such as `heights_at` and `extremes`) follow `merged_into`, for up to 8 links, to
that station. So an id that you saved keeps working. The result has the new station's own `station_id`, and
`station.redirected_from` is the id that you asked for (`None` for a direct lookup): use it to update the saved id.
`tombstone(id)` still returns the tombstone. A tombstone without `merged_into` is a removal: `station()` returns `None`
and `require_station()` raises `StationRemovedError`. Links that loop, or more than 8 links, raise `InvalidReleaseError`.

## Data licences

The MIT licence covers the SDK code only. It does not cover the data. Each constant set carries its own licence,
taken from the terms of its source. Read it from the set's `licence`. Some sets are for non-commercial use only,
for example CHS IWLS sets, many GESLA sets, UHSLC sets and sets fitted to Bureau of Meteorology prediction tables.
Some sets are labelled licence-reading fallbacks, for example TICON-4 constants used "as published". Each such set
has `fallback.reason: "licence_reading"`, and these sets do not meet the strict commercial criterion. Strict mode
checks that mark on the set, not the licence: many of these licences say `commercial_use: true`, and only some
carry a `restriction` from the originator's terms.

For commercial use, open the client with `commercial_only=True`. With the default `commercial_basis="strict"`, this
excludes the non-commercial sets and the fallbacks; `"as_published_upstream"` accepts the fallbacks. If you inspect
licences yourself, apply the strict test: a set is strict-eligible when its licence has `commercial_use: true` and
the set's `fallback.reason` is not `"licence_reading"`. Strict mode does not read the licence `restriction` field.
Only the `"licence_reading"` mark excludes a set. A `restriction` on a strict-eligible set (for example
`fes2022-aviso-derived`) is an attribution or usage condition to follow, not a reason to drop the set. Do not infer
commercial use from the licence ID. The SDK does not grant new permissions. Show the text of `attribution()`
wherever you show the data. For each source's licence and the full policy, see
https://opentideconstants.org/about/#licence.

## Tests

Run the public SDK tests from the repository root:

```sh
python3 -m unittest discover -s python/tests -v
```

## Prediction units

`heights`, `heights_at`, and `extremes` accept `units="meters"` (the default) or
`units="feet"`. Read each item's `height` for the selected value. `currents` and
`current_events` accept `units="m/s"` (the default) or `units="knots"`. Current
points expose `velocity_major`, `velocity_minor`, and `speed`; current events
expose `velocity`. The same options are available on the client and its `release`.

Every prediction result and item has a read-only `units` label for these selected
values. Existing fields such as `height_m`, `velocity_major_ms`, `speed_ms`, and
`datum_uncertainty_m` remain in SI units. Conversion uses final SI values: divide
heights by `0.3048` for feet and currents by `1852.0 / 3600.0` for knots. Times,
event types, directions, and provenance are unchanged. `to_local()` preserves
the selected units. Unsupported unit strings raise `InvalidArgumentError`.

Default `extremes()` calls use current NOAA subordinate offsets when the station's
recommendation is a flagged FES2022 fallback and the reference passes the existing
prediction guards. Explicit `set_id`, `offset_id`, or `profile` choices and stored
profile bindings take precedence. Continuous heights keep their existing model.

`otc.datum_sources(station, set_id=None)` returns an immutable `DatumSources` value.
It separates the selected model's `prediction_binding` from original source
`declarations` and all `alternative_paths`. The same method is available on
`otc.release`. An explicit set filters set-scoped declarations; station-scoped
declarations remain separate. Each declaration retains its original candidate,
units, frame, epoch, provenance, restrictions, and stored field path. Source datum
discovery does not establish a chart-datum tie or authorize a prediction.
Existing `datums()` results and prediction transforms are unchanged.

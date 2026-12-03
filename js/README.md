# opentideconstants

The JavaScript/TypeScript SDK for [OpenTideConstants](https://opentideconstants.org), an open dataset of tidal harmonic constants with provenance, validation scores and licences.

- Node 22.12 or later is the main, recommended target. No runtime dependencies.
- Downloads a release from `data.opentideconstants.org`, checks its SHA-256, and caches it in a cache folder shared with the Python, Ruby and C SDKs: `~/Library/Caches/opentideconstants` on macOS, `%LOCALAPPDATA%\opentideconstants\Cache` on Windows, and `$XDG_CACHE_HOME/opentideconstants` (default `~/.cache/opentideconstants`) elsewhere. Set another folder with the `cacheDir` option or the `OPENTIDECONSTANTS_CACHE_DIR` environment variable.
- ESM only, with types. CommonJS code can `require("opentideconstants")` on Node 22.12 or later (Node's `require` of ES modules).

## Browsers

The same package runs in a browser. It reads releases and predicts tides and currents using native JavaScript. It fetches releases over CORS (it needs fetch, WebCrypto, `DecompressionStream` and Cache Storage). A browser has no file system, so these are not available there and fail with the `unsupported` error code:

- `cachedReleases()` and `prune()` (the local cache list);
- `autoUpdate`;
- `download()` (it always writes to a folder) and `open({ file })`.

## Install

```
npm install opentideconstants
```

The current release is 0.1.1. The earlier `0.0.0` package only reserved the name.
See [release provenance](RELEASE.md) and the [changelog](CHANGELOG.md) for the
source and package contents.

The package is an ES module only. Its `exports` has `types`, `import` and `default`, and no CommonJS build:

- ES modules and TypeScript: `import { OpenTideConstants } from "opentideconstants"`. In TypeScript use `"module": "nodenext"` (or `"bundler"` resolution).
- CommonJS on Node 22.12 or later: `const { OpenTideConstants } = require("opentideconstants")` loads the ES module (Node's `require` of ES modules; Node 22.12 prints an `ExperimentalWarning` for it). TypeScript checks such a `require` with `"module": "nodenext"`; with `"node16"` it reports TS1471, so use `await import("opentideconstants")` there.

## Quickstart

```js
import { OpenTideConstants } from "opentideconstants";

const otc = await OpenTideConstants.open();                 // the latest release
try {
    const station = otc.stationByAlias("noaa", "9414290");  // null when the release has no such station
    if (station) {
        const m2 = station.recommendedSet?.constituent("M2");
        // metres, and the phase lag in degrees against the reference of the set's convention
        console.log(m2?.amplitude_m, m2?.phase_deg, station.recommendedSet?.convention.phase_reference);
        console.log(otc.attribution([station]));             // the attribution text for this station
    }
} finally {
    otc.close();
}
```

- Pin a release in production: `OpenTideConstants.open({ release: "20261130" })`. A cached, pinned release opens with no network access.
- Offline: `open({ offline: true })` (or `OPENTIDECONSTANTS_OFFLINE` set to `1`, `true`, `yes` or `on`) uses the newest cached release, and opens no socket.
- A bundled file (Node): `await otc.download({ release: "20261130", to: "data/", formats: ["jsonl"] })` writes the release bundle into `data/`. The `jsonl` selector requests the logical format. The release determines its physical files.
- Low memory: `open({ mode: "stream" })` reads one station at a time from `.jsonl`.

For a BGZF release, open the archive with `open({ file: "data/OTC_20261130.jsonl.gz" })`.
Keep the complete bundle together: `.jsonl.gz`, `.jsonl.gz.gzi`, `.index-v1.json.gz`,
`.station-index.json.gz`, `.meta.json` and `.sha256`, all with the same `OTC_20261130` prefix.
For a legacy JSONL release, open `data/OTC_20261130.jsonl` with its matching `.meta.json` and `.sha256`.
The manifest lets the SDK check the bundle (`loadedFrom` is `file`).

**Redirected station ids.** A release can merge duplicate stations. The removed id stays in the release as a
tombstone, and its `merged_into` names the station that now holds its records. `station()`, `requireStation()` and
each call that takes a station id (such as `heightsAt` and `extremes`) follow `merged_into`, for up to 8 links, to
that station. So an id that you saved keeps working. The result has the new station's own `station_id`, and
`station.redirected_from` is the id that you asked for (`null` for a direct lookup): use it to update the saved id.
`tombstone(id)` still returns the tombstone. A tombstone without `merged_into` is a removal: `station()` returns `null`
and `requireStation()` throws `StationRemovedError`. Links that loop, or more than 8 links, throw `InvalidReleaseError`.
`20261130` is the current release at the time of writing. Select a release available from your data endpoint.

To predict from a release file on disk, download the bundle once, then open the file:

```js
import { OpenTideConstants } from "opentideconstants";

const online = await OpenTideConstants.open({ release: "20261130" });
try {
    await online.download({ release: "20261130", to: "data/", formats: ["jsonl"] });  // writes the bundle once
} finally {
    online.close();
}
const otc = await OpenTideConstants.open({ file: "data/OTC_20261130.jsonl.gz", mode: "stream" });
try {
    const station = otc.stationByAlias("noaa", "9414290");
    if (!station) throw new Error("This release does not contain NOAA station 9414290");
    const result = await otc.heights(station.station_id, {
        start: new Date("2026-10-11T00:00:00-07:00"),
        stop: new Date("2026-10-12T00:00:00-07:00"),
        stepS: 3600,
        datum: "mean_level"
    });
    console.log(result.items);
    console.log(otc.attribution([station]));
} finally {
    otc.close();
}
```

Keep the complete bundle (the companion files listed above) beside the file. The
file must contain a prediction-capable model for the selected station and dates.
Changing the file does not require changing the reader or installing a wrapper.

Method and option names are camelCase; data fields keep the schema's snake_case (`amplitude_m`, `qc_flags`). Errors are subclasses of `OpenTideConstantsError` and carry a stable `code`.

## Station commands

The npm package provides the `otc` executable. If the package is installed in a
project, you can also run it with `npx otc`.

```sh
otc stations --query 'SAN FRANCISCO' --limit 3 --json
otc stations --near=37.8,-122.4 --country USA --limit 5
otc currents stations 'Golden Gate'
otc info OTC-ee4593cd --release 20261130 --json
otc datums OTC-ee4593cd --release 20261130 --json
```

`stations` lists discovery-eligible stations in station-ID order. A name search,
also available as `search <name>`, follows the SDK's ranking. Nearby results are
ordered by distance within 50 km unless you set `--radius-km`. Use
`--near=<lat,lon>` when the latitude is negative. Use three-letter
country codes such as `USA` or `GBR`. `US` also selects `USA`. Filters apply before
`--limit`. The CLI accepts explicit coordinates. IP geolocation is deferred.

`info` reports the installed SDK version, the release and station IDs, and the
sources of retained sets. `datums` shows published levels, their bases, and datum
source declarations for the selected model. `--licence <code>` matches a release
licence ID without regard to case. `--commercial-only` also checks model and
reference eligibility according to the SDK's strict policy. Station results
and predictions carry an `otc` object with release, licence, attribution,
provenance, and restriction fields. Prediction rights identify the selected
model and any reference model separately.

Station text output is tab-separated. `--json` writes its result to standard
output. Errors return a nonzero status and, with `--json`, write a JSON error
object with the SDK error code to standard error.

## Prediction commands

```sh
otc extremes OTC-ee4593cd --release 20261130 \
    --from '2026-11-30T00:00:00-08:00' --to '2026-12-01T00:00:00-08:00' --json
otc timeline OTC-ee4593cd --release 20261130 --step 3600 --units feet
otc currents events OTC-0cfcf1db --release 20261130 --bin 13 --units knots
otc currents slack OTC-0cfcf1db --release 20261130 --bin 13 --threshold 0.5 --json
```

The example timestamps use Pacific Standard Time (PST). Specify window endpoints with an explicit offset. The SDK
includes the start and excludes the end. If omitted, the start is the current
time. `timeline` and `currents timeline` default to a 24-hour window at 60-minute
steps. The earlier `currents <station>` spelling keeps the SDK's sampling
default. Extrema, current events, and slack default to a 72-hour window.

`currents slack` returns canonical SDK slack events. The separate
`threshold_intervals` field groups adjacent samples at or below the specified
speed, in knots. These intervals use a 10-minute step unless you supply
`--step`. For an events-only model, the interval field explains that sampling
is unavailable.

Predictions keep their original SI fields and expose values in the selected
units. Use `--set` or `--profile` to request a specific model selection. Use
`--licence` to constrain the selected model. A reference model can have a
separate licence. Use `--commercial-only` when both must qualify.

## Offline use and local server

While online, download the release bundle:

```sh
otc download --release 20261130 --to data
otc info OTC-ee4593cd --offline --file data/OTC_20261130.jsonl.gz --json
otc serve --offline --file data/OTC_20261130.jsonl.gz --port 8787
```

Keep the release and all of its checksum, metadata, and index files together.
A full verified bundle can read stations that were never previously queried.
Use `--offline --release 20261130 --cache-dir <path>` to use the SDK's existing
cache instead. An uncached station or reference record fails in offline mode.
Use `--base-url` while preparing data from a release mirror.

The server prints its listening URL and binds to `127.0.0.1`. It uses the shared
API handler. See `/openapi.json` for routes, inputs, and result formats.
Press Ctrl-C to close the server and its SDK client. The default port is
`8787`. Use `--port 0` to choose an available port.

## Bounding-box discovery

```js
const boston = otc.bbox({ south: 42.2, west: -71.2, north: 42.5, east: -70.7 });
const dateLine = otc.release.bbox({ south: -25, west: 170, north: -10, east: -170, limit: 3 });
```

`bbox` returns stations in station-ID order. Bounds are inclusive; `west > east` crosses the date line. All four bounds must be finite numbers, with latitudes in [-90, 90], longitudes in [-180, 180], and `south <= north`. The method accepts the existing discovery filters: `country`, `type`, `kind`, `source`, `sourceType`, `includeFlagged` and `includeFallback`. Both inclusion flags default to false. Filtering precedes the optional positive-integer `limit`; an omitted or null limit returns all matches. Invalid bounds, filters or limits raise `InvalidArgumentError`. Client and held Release queries work in eager and stream modes.

## Predictions

```js
const online = await OpenTideConstants.open({ release: "20261130" });
try {
    await online.download({ release: "20261130", to: "data/", formats: ["jsonl"] });  // writes the bundle once
} finally {
    online.close();
}
const otc = await OpenTideConstants.open({ file: "data/OTC_20261130.jsonl.gz" });
try {
    const station = otc.stationByAlias("noaa", "9414290");
    if (station) {
        const result = await otc.extremes(station.station_id, {
            start: new Date("2026-10-11T00:00:00Z"),
            stop: new Date("2026-10-12T00:00:00Z"),
            datum: "chart"
        });
        console.log(result.items, result.toLocal(station.timezone));
    }
} finally {
    otc.close();
}
```

`heights`, `heightsAt`, `extremes`, `currents` and `currentEvents` return promises for immutable results. `datums` and `ranges` are synchronous. `release.astroTable()` returns a promise. Times use UTC `Date` values; fractional seconds are floored. A window includes `start` and excludes `stop`.

Pass `units: "feet"` to `heights`, `heightsAt` or `extremes` to read each item's `height` in feet; the default is `"meters"`. Pass `units: "knots"` to `currents` or `currentEvents`; the default is `"m/s"`. Current points expose `velocity_major`, `velocity_minor` and `speed`, and current events expose `velocity`. Each result and item has read-only `units` metadata. Existing SI fields (`height_m`, `velocity_major_ms`, `velocity_minor_ms`, `speed_ms`, `velocity_ms`) and datum uncertainty remain unchanged. Selected values use the final SI value divided by `0.3048` for feet or `1852 / 3600` for knots. Localization retains the selector and both representations. Unsupported selectors raise `InvalidArgumentError`.

Results retain the selected set, convention, astro table, datum and reference identifiers. Historical NOAA offsets also retain their source, vintage and reference labels. Their current accuracy is `unverified`; their current validity is `unestablished`. Unequal tide corrections support extrema only. Open with `historicalOffsetsPolicy: "exclude"` to exclude these offsets from discovery and prediction, including explicit selectors.

For subordinate stations with a flagged FES2022 fallback recommendation, default `extremes` calls use current NOAA offsets. The reference must pass the existing prediction guards. Explicit `setId`, `offsetId` or `profile` choices and stored profile bindings keep precedence. Continuous height calls keep the recommended model.

`otc.datumSources(station, {setId})` and `otc.release.datumSources(station, {setId})` return immutable `DatumSources` metadata synchronously. With no `setId`, the result describes the effective recommendation. The `prediction_binding` field reports its existing chart binding. The `declarations` field preserves original source candidates, units, frame, epoch, provenance and exact field paths.

The `alternative_paths` field lists actual sets and stored offset routes with their original datum objects and qualifications. A source declaration does not create a prediction transform or grant permission to predict. Explicit set filtering keeps station declarations separate. Existing `datums` and `ranges` results are unchanged.

`toLocal(zone)` returns a new result. It leaves the UTC instants unchanged and adds wall times and UTC offsets. Node reports its native time-zone database version. Browsers report `null` when that version is unavailable.

`station.source_records` retains source records, provenance, dispositions and licence information, including records that cannot support a prediction. Inspect each record's licence and upstream licence before use. `commercialOnly` enforces the selected data's stated permissions; the SDK does not grant new permissions.

## Data licences

The MIT licence covers the SDK code only. It does not cover the data. Each constant set carries its own licence,
taken from the terms of its source. Read it from the set's `licence`. Some sets are for non-commercial use only,
for example CHS IWLS sets, many GESLA sets, UHSLC sets and sets fitted to Bureau of Meteorology prediction tables.
Some sets are labelled licence-reading fallbacks, for example TICON-4 constants used "as published". Each such set
has `fallback.reason: "licence_reading"`, and these sets do not meet the strict commercial criterion. Strict mode
checks that mark on the set, not the licence: many of these licences say `commercial_use: true`, and only some
carry a `restriction` from the originator's terms.

For commercial use, open the client with `commercialOnly: true`. With the default `commercialBasis: "strict"`, this
excludes the non-commercial sets and the fallbacks; `"as_published_upstream"` accepts the fallbacks. If you inspect
licences yourself, apply the strict test: a set is strict-eligible when its licence has `commercial_use: true` and
the set's `fallback.reason` is not `"licence_reading"`. Strict mode does not read the licence `restriction` field.
Only the `"licence_reading"` mark excludes a set. A `restriction` on a strict-eligible set (for example
`fes2022-aviso-derived`) is an attribution or usage condition to follow, not a reason to drop the set. Do not infer
commercial use from the licence ID. The SDK does not grant new permissions. Show the text of `attribution()`
wherever you show the data. For each source's licence and the full policy, see
https://opentideconstants.org/about/#licence.

With `commercialOnly`, `open` reads no station records. The SDK finds the commercial recommendation of a station when
a query first needs it, and that can need the station's record. If the read of that record fails (for example a
network error on its range request), the error comes from that query, not from `open`. The SDK does not keep the
failure: the next call that needs the station reads its record again.

## Development checks

`npm run test:unit` runs the portable public API and reader tests after `npm run build`. Test fixtures are kept under `tests/fixtures/`; they are excluded from the npm artifact.


The full guide: https://opentideconstants.org. Code licence: [MIT](LICENSE).
The npm artifact contains SDK code, declarations and format metadata. It bundles
no station releases, harmonic constants, astronomical tables or predictions.
Data permissions are recorded per source and are separate from the SDK licence.
In particular, source identity and runtime-provider metadata do not grant rights
to provider data. The SDK does not bundle CHS-derived constants or predictions.

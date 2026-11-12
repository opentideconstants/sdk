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

This SDK uses version `0.1.0`. The earlier `0.0.0` package is a placeholder.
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
        console.log(otc.attribution([station]));             // the CC BY 4.0 attribution text
    }
} finally {
    otc.close();
}
```

- Pin a release in production: `OpenTideConstants.open({ release: "20261008" })`. A cached, pinned release opens with no network access.
- Offline: `open({ offline: true })` (or `OPENTIDECONSTANTS_OFFLINE` set to `1`, `true`, `yes` or `on`) uses the newest cached release, and opens no socket.
- A bundled file (Node): `await otc.download({ release: "20261008", to: "data/", formats: ["jsonl"] })` writes the release bundle into `data/`. The `jsonl` selector requests the logical format. The release determines its physical files.
- Low memory: `open({ mode: "stream" })` reads one station at a time from `.jsonl`.

For a BGZF release, open the archive with `open({ file: "data/OTC_20261008.jsonl.gz" })`.
Keep the complete bundle together: `.jsonl.gz`, `.jsonl.gz.gzi`, `.index-v1.json.gz`,
`.station-index.json.gz`, `.meta.json` and `.sha256`, all with the same `OTC_20261008` prefix.
For a legacy JSONL release, open `data/OTC_20261008.jsonl` with its matching `.meta.json` and `.sha256`.
The manifest lets the SDK check the bundle (`loadedFrom` is `file`).
The datestamp is illustrative. Select a release available from your data endpoint.

To predict from your own release file without downloading a release:

```js
import { OpenTideConstants } from "opentideconstants";

const otc = await OpenTideConstants.open({ file: "data/OTC_20261011.jsonl", mode: "stream" });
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

Keep the file's matching `.meta.json` and `.sha256` companions beside it. The
file must contain a prediction-capable model for the selected station and dates.
Changing the file does not require changing the reader or installing a wrapper.

Method and option names are camelCase; data fields keep the schema's snake_case (`amplitude_m`, `qc_flags`). Errors are subclasses of `OpenTideConstantsError` and carry a stable `code`.

## Station commands

The npm package provides the `otc` executable. In a project with the package installed, run it with `npx otc`.

```sh
npx otc stations --file data/OTC_20261011.jsonl --mode stream
npx otc stations --file data/OTC_20261011.jsonl --query "SAN FRANCISCO" --json
npx otc search "SAN FRANCISCO" --file data/OTC_20261011.jsonl --limit 3
npx otc search "SAN FRANCISCO" --release 20261011 --cache-dir data/cache --offline --json
```

`stations` lists the SDK's discovery-eligible stations in station-ID order. `--query` uses the SDK's name search and preserves its ranking. `search <name>` is an alias for that query. Quote names that contain spaces. `--limit` applies to name searches.

Text output is a tab-separated table. `--json` writes an object with a `stations` array containing `station_id`, `name`, `lat`, `lon`, `country`, `type` and `kind`. Both formats contain the same stations. Errors go to standard error and return a nonzero exit status.

`--file`, `--release`, `--cache-dir`, `--offline`, `--base-url` and `--mode` forward to the existing SDK open options. A pinned offline release must already be in the SDK cache. Use `otc --help` for the options. These commands do not change discovery filters or data permissions.


## Prediction commands

`extremes` returns high and low tides. `timeline` returns sampled heights through the SDK's `heights` method. `currents` returns sampled current vectors. Each command accepts a station ID, `--from` and `--to`. Use timestamps with explicit offsets. The interval includes the start and excludes the end.

```sh
npx otc extremes OTC-873d5222 --file data/OTC_20261011.jsonl --from '2010-02-28T16:00:00-08:00' --to '2010-03-31T17:00:00-07:00' --datum mean_level --units meters --json
npx otc timeline OTC-873d5222 --file data/OTC_20261011.jsonl --from '2010-02-28T16:00:00-08:00' --to '2010-03-31T17:00:00-07:00' --step 10800 --datum mean_level --units feet
npx otc currents OTC-f2ecceab --file data/OTC_20261011.jsonl --from '2010-02-28T16:00:00-08:00' --to '2010-03-31T17:00:00-07:00' --step 10800 --bin 15 --units knots --json
```

`--step` is in seconds and is required for `timeline`. `currents` uses the SDK's default step when omitted. Height commands accept `--datum` and `--units meters|feet`. Currents accepts `--bin` and `--units m/s|knots`. The SDK validates these values and computes the results.

`--json` writes an object with a `prediction` member containing native metadata and ordered `items`. Items retain their SI fields and selected-unit values, such as `height` or `speed`. Text output contains the same metadata and values in a table, with timestamps displayed in the system's local timezone. The existing file, pinned release, cache and offline options also apply to predictions.


## Local HTTP server

```sh
npx otc serve --file data/OTC_20261011.jsonl --mode stream --port 8787
```

The command prints its listening URL and serves the same request handler as the
hosted API. It binds to `127.0.0.1` only. `/openapi.json` describes the routes;
`/stations` lists stations, and station prediction routes return native SDK
values. Attribution and DATESTAMP are response headers. Press Ctrl-C to stop
the server and close its SDK client.

The existing file, release, cache, offline and mirror options also apply.
`--port` defaults to `8787`; use `0` to choose an available port.

## Bounding-box discovery

```js
const boston = otc.bbox({ south: 42.2, west: -71.2, north: 42.5, east: -70.7 });
const dateLine = otc.release.bbox({ south: -25, west: 170, north: -10, east: -170, limit: 3 });
```

`bbox` returns stations in station-ID order. Bounds are inclusive; `west > east` crosses the date line. All four bounds must be finite numbers, with latitudes in [-90, 90], longitudes in [-180, 180], and `south <= north`. The method accepts the existing discovery filters: `country`, `type`, `kind`, `source`, `sourceType`, `includeFlagged` and `includeFallback`. Both inclusion flags default to false. Filtering precedes the optional positive-integer `limit`; an omitted or null limit returns all matches. Invalid bounds, filters or limits raise `InvalidArgumentError`. Client and held Release queries work in eager and stream modes.

## Predictions

```js
const otc = await OpenTideConstants.open({ file: "data/OTC_20261011.jsonl" });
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

## Development checks

`npm run test:unit` runs the portable public API and reader tests after `npm run build`. Test fixtures are kept under `tests/fixtures/`; they are excluded from the npm artifact.


The full guide: https://opentideconstants.org. Code licence: [MIT](LICENSE).
The npm artifact contains SDK code, declarations and format metadata. It bundles
no station releases, harmonic constants, astronomical tables or predictions.
Data permissions are recorded per source and are separate from the SDK licence.
In particular, source identity and runtime-provider metadata do not grant rights
to provider data. The SDK does not bundle CHS-derived constants or predictions.

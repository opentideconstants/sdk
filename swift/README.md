# OpenTideConstants for Swift

## Install

Add the package to your `Package.swift` with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/opentideconstants/sdk", from: "0.1.2"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "OpenTideConstants", package: "sdk"),
    ]),
]
```

In Xcode, use File > Add Package Dependencies and enter the same URL. The
package needs macOS 12 or iOS 15 and a Swift 6.3 or later toolchain.

## Usage

Redirected station IDs: a release can merge duplicate stations. The removed ID
stays in the release as a tombstone, and its `mergedInto` names the station that
now holds its records. `station(stationId:)`, `requireStation(stationId:)` and
each call that takes a station ID (such as `heightsAt` and `extremes`) follow
`mergedInto`, for up to 8 links, to that station, so an ID that you saved keeps
working. The result has the new station's own `stationId`, and
`station.redirectedFrom` is the ID that you asked for (`nil` for a direct
lookup): use it to update the saved ID. `tombstone(stationId:)` still returns
the tombstone. A tombstone without `mergedInto` (an empty string) is a removal:
`station` returns `nil` and `requireStation` throws `station_removed`. Links that
loop, or more than 8 links, throw `invalid_release`.

Find stations inside inclusive latitude and longitude bounds with `bbox` on
`OpenTideConstants` or a held `Release`. Results use station-ID order and the
existing discovery filters. Apply `limit` after filtering; omit it for all matches.
Flagged and fallback stations remain excluded unless explicitly included.

```swift
let boston = try client.bbox(
    south: 42.2, west: -71.2, north: 42.5, east: -70.7, limit: 3
)
let pacific = try client.release.bbox(
    south: -25, west: 170, north: -10, east: -170
)
```

When `west > east`, the box crosses the date line. Bounds must be finite,
latitudes within -90...90, longitudes within -180...180, and `south <= north`.
A supplied limit must be positive. Invalid bounds or limits throw `invalid_argument`.

Prediction calls accept a final, optional `units` argument on both `Station` and
station ID overloads, through `Release` or `OpenTideConstants`:

- `heights`, `heightsAt`, and `extremes`: `"meters"` (default) or `"feet"`.
- `currents` and `currentEvents`: `"m/s"` (default) or `"knots"`.

Height points and extremes expose `height`. Current points expose
`velocityMajor`, `velocityMinor`, and `speed`; current events expose `velocity`.
Each item and containing result has a read-only `units` label for these values.

Existing `heightM`, `velocityMajorMs`, `velocityMinorMs`, `speedMs`, and
`velocityMs` fields always retain SI values. Datum uncertainty stays in meters.
Feet use the final height divided by `0.3048`; knots use the final current value
divided by `1852.0 / 3600.0`. Conversion leaves event times, directions, datum
shifts, and model selection unchanged. `toLocal()` preserves units and values.
Unsupported selectors throw `invalid_argument`.

```swift
let series = try client.heights(
    stationId: stationId, start: start, stop: stop, units: "feet"
)
for point in series.items {
    print(point.height, point.units, point.heightM)
}
```

Existing calls and result constructors remain valid with their SI defaults.

For a subordinate station whose effective recommendation is a flagged FES2022
fallback, a default `extremes` call uses the existing ordinary NOAA offsets when
available. Explicit `setId`, `offsetId`, and `profile` selections retain precedence,
as do stored profile bindings. Continuous height calls retain their existing model.

Use `datumSources(stationId:setId:)` or `datumSources(station:setId:)` on the client
or its release to discover original datum declarations separately from the datum
used for prediction. The immutable `DatumSources` result contains
`predictionBinding`, `declarations`, and `alternativePaths`. Each declaration keeps
its original candidate and provenance as `JSONValue`; `raw` provides the common
JSON projection. Units, source frames, epochs, restrictions, and qualifications
remain as stored. A source declaration does not establish a chart tie for FES2022.

```swift
let sources = try client.datumSources(stationId: stationId)
for declaration in sources.declarations {
    print(declaration.scope, declaration.fieldPath, declaration.candidate)
}
```

An explicit `setId` validates the existing set identity and commercial policy.
Station declarations remain separate, and alternative routes remain discoverable.
Existing `datums`, ranges, and prediction transforms retain their behavior.

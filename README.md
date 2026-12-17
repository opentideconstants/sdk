# OpenTideConstants SDKs

Client libraries for [OpenTideConstants](https://opentideconstants.org), an open dataset of tidal harmonic constants: Ruby, Python, TypeScript/JavaScript and C.

The current release is 0.1.2 for the Ruby, Python, TypeScript/JavaScript, Swift and Kotlin SDKs. Install one with `gem install opentideconstants`, `pip install opentideconstants` or `npm install opentideconstants`. The earlier `0.0.0` packages only reserved the name. Add the Swift SDK with Swift Package Manager from this repository's URL; see [swift/README.md](swift/README.md). Add the Kotlin SDK from Maven Central as `org.opentideconstants:opentideconstants`; see [kotlin/README.md](kotlin/README.md). The C SDK builds from this repository.

- `ruby/`, `python/`, `js/`, `c/`, `swift/`: SDK source code and language-specific documentation.

Code licence: MIT. The MIT licence covers the SDK code only, not the data. Each constant set carries its own licence, taken from the terms of its source. Some sets are for non-commercial use only (for example CHS IWLS, many GESLA, UHSLC and Bureau of Meteorology prediction sets). Some are labelled licence-reading fallbacks: each such set has `fallback.reason: "licence_reading"`, which the SDKs' strict commercial mode excludes. Strict mode checks that mark on the set, not the licence: many of these licences say `commercial_use: true`, and only some carry a `restriction` from the originator's terms. For commercial use, use the SDKs' commercial-only mode (`commercial_only` in Python and Ruby, `commercialOnly` in TypeScript), which is strict by default. If you inspect licences yourself, a set is strict-eligible when its licence has `commercial_use: true` and its `fallback.reason` is not `"licence_reading"`. Strict mode does not read the licence `restriction` field: a `restriction` on a strict-eligible set (for example `fes2022-aviso-derived`) is an attribution or usage condition to follow, not a reason to drop the set. Do not infer commercial use from the licence ID. See https://opentideconstants.org/about/#licence.

For the daily water-level astronomy model, its inputs, conventions, and limits,
see [Daily astronomy corrections](docs/daily-corrections.md).


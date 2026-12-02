# OpenTideConstants SDKs

Client libraries for [OpenTideConstants](https://opentideconstants.org), an open dataset of tidal harmonic constants: Ruby, Python, TypeScript/JavaScript and C.

The current release is 0.1.1 for the Ruby, Python, TypeScript/JavaScript, Swift and Kotlin SDKs. Install one with `gem install opentideconstants`, `pip install opentideconstants` or `npm install opentideconstants`. The earlier `0.0.0` packages only reserved the name. Add the Swift SDK with Swift Package Manager from this repository's URL; see [swift/README.md](swift/README.md). Add the Kotlin SDK from Maven Central as `org.opentideconstants:opentideconstants`; see [kotlin/README.md](kotlin/README.md). The C SDK builds from this repository.

- `ruby/`, `python/`, `js/`, `c/`, `swift/`: SDK source code and language-specific documentation.

Code licence: MIT. The MIT licence covers the SDK code only, not the data. Each constant set carries its own licence, taken from the terms of its source. Some sets are for non-commercial use only (for example CHS IWLS, many GESLA, UHSLC and Bureau of Meteorology prediction sets). Some are labelled licence-reading fallbacks: their licences say `commercial_use: true` but carry a restriction, and the SDKs' strict commercial mode excludes them. For commercial use, use the SDKs' commercial-only mode (`commercial_only` in Python and Ruby, `commercialOnly` in TypeScript), which is strict by default. If you inspect licences yourself, check both `commercial_use` and `restriction`. Do not infer commercial use from the licence ID. See https://opentideconstants.org/about/#licence.

For the daily water-level astronomy model, its inputs, conventions, and limits,
see [Daily astronomy corrections](docs/daily-corrections.md).

# opentideconstants (Ruby)

The Ruby SDK for [OpenTideConstants](https://opentideconstants.org), an open dataset of tidal harmonic constants. It downloads a release, checks its SHA-256, caches it, and gives you the stations and their constants. Pure Ruby, standard library only, Ruby 3.3 or later.

```
gem install opentideconstants
```

Or add it to a Gemfile with `bundle add opentideconstants`. The current release is 0.1.2. The earlier `0.0.0` gem only reserved the name.

```ruby
require "opentideconstants"

otc = OpenTideConstants.new                       # the latest release, cached
st  = otc.station_by_alias(:noaa, "9414290")      # nil when no station has this id
m2  = st&.recommended_set&.constituent("M2")      # a station can have no recommended set
puts "#{st.name}: M2 #{m2.amplitude_m} m, #{m2.phase_deg}°" if m2
puts otc.attribution([st]) if st                  # the attribution text for this station
otc.close
```

Pin a release in production, and bump the pin in a reviewed change:

```ruby
otc = OpenTideConstants.new(release: "20261130")
otc.close
```

Other ways to open:

| Option | Use |
|---|---|
| `file: "OTC_20261130.jsonl.gz"` | a local BGZF `.jsonl.gz` bundle, or a legacy `.json`, `.json.gz` or `.jsonl` (+ `.meta.json`). Keep all bundle companions together. With a matching `OTC_{D}.sha256` manifest, `loaded_from` is `:file`. Legacy files without a manifest open as `:file_unverified`. Then `verify` fails with `checksum_mismatch`. |
| `offline: true` | never open a socket. Opening the latest release (the default) loads the newest cached release; `latest`, `check_for_update` and `update!` fail with `offline_unavailable` |
| `mode: :stream` | low memory: stations are read from the `.jsonl` file when a query needs them |

The other options:

| Option | Default | Use |
|---|---|---|
| `cache_dir:` | `OPENTIDECONSTANTS_CACHE_DIR`, else the user cache folder (`~/Library/Caches/opentideconstants`, `$XDG_CACHE_HOME/opentideconstants` or `~/.cache/opentideconstants`, `%LOCALAPPDATA%\opentideconstants\Cache`) | where downloaded releases are kept |
| `base_url:` | `OPENTIDECONSTANTS_BASE_URL`, else `https://data.opentideconstants.org/` | where releases are downloaded from (`http` or `https`) |
| `timeout:` | `nil`: 10 s to connect, 60 s to read | seconds for both, from 0.001 to 1000000 |
| `proxy:` | `nil`: the `http_proxy`/`https_proxy` and `no_proxy` variables | an `http://` proxy URL (Net::HTTP cannot use TLS to a proxy); a user and password in it are sent to the proxy |
| `ca_file:` | `nil`: `SSL_CERT_FILE`, else the system roots | a PEM file of the certificates to trust |
| `user_agent:` | `nil` | text added after the gem's own User-Agent |
| `on_network_error:` | `:use_cache` | when the network fails while the latest release is opened: `:use_cache` loads the newest cached release (`loaded_from` is `:cache_after_error`, `last_error` has the error); `:raise` raises it. `download` of the latest release and `releases` follow it too |
| `auto_update:` | `false` | `true` (a client on the latest release only): a query checks for a newer release when `update_interval` has passed, and switches to it; a failure goes to `last_error`, the query still answers |
| `update_interval:` | `86400` | seconds between the automatic checks |
| `logger:` | `nil` | any object with `debug`, `info`, `warn` and `error` (a `Logger`) |
| `verify_on_open:` | `false` | `true`: a cached release is hashed again, from the bytes that are read, and compared with its `.sha256` when it is loaded |
| `commercial_only:` | `false` | `true`: only the constant sets whose licence allows commercial use |

Environment variables: `OPENTIDECONSTANTS_CACHE_DIR` and `OPENTIDECONSTANTS_BASE_URL` are the defaults of `cache_dir` and `base_url` (an option wins over them). `OPENTIDECONSTANTS_OFFLINE` set to `1`, `true`, `yes` or `on` makes every client offline, also one opened with `offline: false`; if a client fails with `offline_unavailable` when you did not ask for offline, check this variable.

Queries: `station`, `require_station`, `tombstone`, `station_by_alias`, `stations(**filters)`, `each_station`, `search(name:)`, `bbox(south:, west:, north:, east:)`, `near(lat:, lon:, radius_km:)`, `nearest(lat:, lon:)`, `reference_station`, `subordinates_of`, `attribution`. Release management: `release`, `loaded_from`, `releases`, `latest`, `check_for_update`, `update!`, `download(to:)`, `verify`, `cached_releases`, `prune(keep:)`.

Use `bbox` on the client or a held release to find stations inside inclusive latitude and longitude bounds. Results use station-ID order and the usual discovery filters. `limit: nil` returns all matches; a positive integer limits the filtered results before station loading. When west exceeds east, the box crosses the date line.

Over the network, `bbox` and `near` read the station records they need in a few batched requests, and cache them:

```ruby
OpenTideConstants.open(release: "20261130") do |otc|
    boston = otc.bbox(south: 42.2, west: -71.2, north: 42.5, east: -70.7, limit: 3)
    pacific = otc.release.bbox(south: -25, west: 170, north: -10, east: -170)
end
```

Every error that the SDK raises is a subclass of `OpenTideConstants::Error` and has a stable `code`. A lookup that finds nothing (`station`, `station_by_alias`, `tombstone`, `constituent`) returns `nil`; `require_station` raises instead. Ruby's own errors, such as an `ArgumentError` for an unknown keyword, are not SDK errors.

**Redirected station ids.** A release can merge duplicate stations. The removed id stays in the release as a tombstone, and its `merged_into` names the station that now holds its records. `station`, `require_station` and each call that takes a station id (such as `heights_at` and `extremes`) follow `merged_into`, for up to 8 links, to that station. So an id that you saved keeps working. The result has the new station's own `station_id`, and `station.redirected_from` is the id that you asked for (`nil` for a direct lookup): use it to update the saved id. `tombstone(id)` still returns the tombstone. A tombstone without `merged_into` is a removal: `station` returns `nil` and `require_station` raises `StationRemovedError`. Links that loop, or more than 8 links, raise `InvalidReleaseError`.

The gem reads format 1.0 (`OpenTideConstants::SUPPORTED_FORMAT_VERSION`). A pinned release or a file whose `min_reader_version` is newer fails with `reader_too_old`. The latest release skips such a release: opening it, `latest`, `check_for_update` and `update!` all use the newest release that the gem reads. `station.constant_sets` leaves out `no_constants` sets unless you pass `include_no_constants: true`. `release.citation` and `otc.attribution` give the exact text to cite.

Bundle a BGZF release with your app:

```ruby
OpenTideConstants.open(release: "20261130", mode: :stream) do |otc|
    otc.download("20261130", to: "vendor/tides", formats: [:jsonl])
end
bundle = Dir.glob("vendor/tides/OTC_20261130.jsonl{,.gz}").first
otc = OpenTideConstants.new(file: bundle)
otc.close
```

The `jsonl` selector requests the logical format. The release determines its physical files.
Keep the complete bundle together: `.jsonl.gz`, `.jsonl.gz.gzi`, `.index-v1.json.gz`,
`.station-index.json.gz`, `.meta.json` and `.sha256`, all with the same `OTC_20261130` prefix.
For a legacy JSONL release, open `vendor/tides/OTC_20261130.jsonl` with its matching `.meta.json` and `.sha256`.
The manifest lets the SDK check the bundle (`loaded_from` is `:file`).
`20261130` is the current release at the time of writing. Select a release available from your data endpoint.

`download` writes the complete bundle or none of it. It returns the paths it writes, except unchanged files already in the destination.

Run the public tests with `ruby -Iruby/lib ruby/test/test_unit.rb` from the repository root.

Native prediction uses `otc-predict-1`. Pass Ruby `Time` values. The SDK floors each instant to a whole UTC second.

```ruby
require "opentideconstants"
OpenTideConstants.open do |otc|
    start = Time.utc(otc.release.datestamp[0, 4].to_i, 10, 11)
    station = otc.station_by_alias(:noaa, "9414290")
    heights = otc.heights(station, start: start, stop: start + 86400, step_s: 600)
    events = otc.extremes(station, start: start, stop: start + 86400)
    datums = otc.datums(station)
end
```

`heights_at` preserves input order and repeated instants. `currents` returns velocities, speed and direction for the selected `bin_number`. `current_events` returns signed peaks and slack events. Results and their items are immutable.

Pass `units: "feet"` to `heights`, `heights_at` or `extremes` to read the selected value as `item.height`; the default is `"meters"`. Pass `units: "knots"` to `currents` or `current_events`; the default is `"m/s"`. Current points expose `velocity_major`, `velocity_minor` and `speed`, and current events expose `velocity`. Every prediction result and item exposes its `units` label, including after `to_local`.

Existing `height_m`, `velocity_major_ms`, `velocity_minor_ms`, `speed_ms`, `velocity_ms` and datum uncertainty fields always retain SI values. Conversion happens after prediction and datum/offset adjustments: feet divide the final metres by `0.3048`; knots divide the final metres per second by `(1852.0 / 3600.0)`. Other selector strings raise `InvalidArgumentError`.

If high and low offsets differ, the station provides extrema only. Curve calls raise `ExtremesOnlyError`. Subordinate current stations also provide events only.

For eligible NOAA subordinate stations, default `extremes` calls use the current NOAA offsets instead of the flagged FES fallback. Explicit `set_id`, `offset_id` and `profile` choices take precedence. Existing profile bindings also take precedence. Continuous height calls keep their selected harmonic model.

Use `otc.datum_sources(station, set_id: nil)` to inspect original source datum declarations and alternative prediction paths. The immutable `DatumSources` result contains `prediction_binding`, `declarations` and `alternative_paths`. Its `to_h` method returns their JSON projection. Each declaration preserves its original value, units, frame, epoch, restrictions and provenance. Station declarations remain separate when `set_id` filters set declarations.

A source chart declaration does not bind an unbound model zero or authorize prediction. Existing `datums` and `ranges` calls retain their behavior.

The default `historical_offsets_policy: :fallback` permits eligible NOAA2020 historical profiles when no better contemporary path exists. These results retain the retired source label, unestablished current validity and unverified current accuracy. Select an exact profile with `offset_id:`. Use `historical_offsets_policy: :exclude` to disable historical prediction and discovery. Query flags cannot override that policy.

Discovery excludes flagged and fallback sets by default. Use `include_flagged: true` or `include_fallback: true` for their respective sets. Lookup retains all station metadata. `station.source_records` preserves original source values and provenance in frozen `raw` objects. Original-source licences remain separate from published-set licences. `commercial_basis: :strict` is the default; `:as_published_upstream` selects the approved upstream interpretation.

Install `tzinfo` to use `result.to_local("America/New_York")`. Core prediction does not require it. Local conversion preserves the UTC instant and exposes `local_time`, `utc_offset_s` and `local_time_object`. Without the optional module, conversion raises `LocalTimeUnavailableError`.

Fixture unit tests run through `ruby -Iruby/lib ruby/test/test_unit.rb`. External-source tests run separately through `test_core_native.rb` and `test_noaa_historical.rb`. They require the source artifact paths in their environment. The full source dataset is not bundled in the gem.

## Data licences

The MIT licence covers the SDK code only. It does not cover the data. Each constant set carries its own licence, taken from the terms of its source. Read it from `set.licence`. Some sets are for non-commercial use only, for example CHS IWLS sets, many GESLA sets, UHSLC sets and sets fitted to Bureau of Meteorology prediction tables. Some sets are labelled licence-reading fallbacks, for example TICON-4 constants used "as published". Each such set has `fallback.reason: "licence_reading"`, and these sets do not meet the strict commercial criterion. Strict mode checks that mark on the set, not the licence: many of these licences say `commercial_use: true`, and only some carry a `restriction` from the originator's terms.

For commercial use, open the client with `commercial_only: true`. With the default `commercial_basis: :strict`, this excludes the non-commercial sets and the fallbacks; `:as_published_upstream` accepts the fallbacks. If you inspect licences yourself, apply the strict test: a set is strict-eligible when its licence has `commercial_use: true` and the set's `fallback.reason` is not `"licence_reading"`. Strict mode does not read the licence `restriction` field. Only the `"licence_reading"` mark excludes a set. A `restriction` on a strict-eligible set (for example `fes2022-aviso-derived`) is an attribution or usage condition to follow, not a reason to drop the set. Do not infer commercial use from the licence ID. The SDK does not grant new permissions. Show the text of `attribution` wherever you show the data. For each source's licence and the full policy, see https://opentideconstants.org/about/#licence.

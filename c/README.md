# OpenTideConstants C SDK

The C SDK reads JSONL releases and their META files. It calculates predictions directly from the release's constants and astronomical tables.

Build the library and tests:

```sh
cmake -S c -B c/build -DCMAKE_BUILD_TYPE=Debug -DOTC_BUILD_TESTS=ON
cmake --build c/build
```

`OTC_WITH_PREDICT` and `OTC_WITH_LOCALTIME` default to `ON`. `OTC_WITH_FETCH` defaults to `OFF` and needs libcurl when enabled.

On Windows, `ca_file` takes precedence over `SSL_CERT_FILE` for HTTPS proxy trust. The effective CA file replaces default/native proxy trust.
If the proxy CA is absent from that file, native Windows trust does not supplement it for this connection.
Without either file, libcurl uses its default/native proxy trust. Peer, hostname, and revocation verification remain enabled.
This does not install certificates or change OS trust. Target TLS behavior and other platforms remain unchanged.

Disabled modules return `OTC_E_NOT_BUILT`. Windows and FreeBSD use the local-time stub.

Initialize prediction options with `otc_predict_opts_init`. Times use UTC seconds. Windows use `[start, stop)`.

Use `otc_heights`, `otc_heights_at`, `otc_extremes`, `otc_currents`, and `otc_current_events` for predictions. Use `otc_datums` for datum levels and compatible ranges.

Default high/low calls use current NOAA offsets when the subordinate station's recommendation is a flagged FES2022 fallback. Explicit `set_id` keeps the selected model. Continuous predictions keep their existing selection. Reference, chart datum, licence, and historical guards still apply.

Use `otc_datum_sources_json` to discover retained source datums independently of prediction binding. Call once with `buf = NULL` and `len = 0` to get `needed`. Allocate that many bytes. Call again with that buffer.

Its JSON contains `station_id`, `selected_set_id`, `prediction_binding`, `declarations`, and `alternative_paths`. An optional `set_id` filters set declarations and retains station declarations. The result preserves original values, units, frames, epochs, source qualifications, and provenance. Source discovery does not bind FES model zero to chart datum. This API also works with `OTC_WITH_PREDICT=OFF`.

An array call reports its full count through `count`. A short buffer returns `OTC_E_BUFFER_TOO_SMALL`. `otc_heights_at` needs one output element per input time.

Initialize optional metadata with `otc_prediction_info_init`. Set `opts.info` to that object. Clear it with `otc_prediction_info_clear` after use.

Metadata owns its strings. They remain valid after the source station and release close. Another prediction clears the previous metadata, including on failure.

Redirected station ids: a release can merge duplicate stations. The removed id stays as a tombstone, and its `merged_into` names the station that now holds its records. `otc_station` and `otc_require_station` follow `merged_into`, for up to 8 links, to that station, so a saved id keeps working. The handle has the new station's own id. `otc_station_redirected_from` gives the id that you asked for, and `OTC_E_NOT_FOUND` for a direct lookup. `otc_tombstone` still gives the tombstone. A tombstone without `merged_into` is a removal: `otc_station` returns `OTC_E_NOT_FOUND` and `otc_require_station` returns `OTC_E_STATION_REMOVED`. Links that loop, or more than 8 links, return `OTC_E_INVALID_RELEASE`.

Station handles, datum strings, and astronomical table handles retain their existing borrowed lifetimes. Free stations before the release closes. Release handles are invalid after `otc_close`.

Historical results preserve source identifiers, reference identifiers, vintage labels, and the source note. Explicit `offset_id` and `set_id` are mutually exclusive.

The `exclude` policy refuses historical predictions. It retains source metadata. Unequal tide offsets and subordinate current offsets provide events only.

`otc_tz_open` loads a TZif file from `TZDIR` or `/usr/share/zoneinfo`. `otc_tz_local` preserves the UTC instant and returns the wall time and offset.

The time-zone wrapper uses vendored IANA tzcode 2026e. Its twelve external functions use private OTC names. It does not change process `TZ`.

The upstream tzcode files retain their public-domain licence. `vendor/tzcode/source.json` records their exact hashes. The cJSON and SHA-256 licences remain unchanged.

Prepare the bundled prediction test input and run the tests:

```sh
ruby c/tests/materialize_vectors.rb c/build/native-vectors
OTC_PREDICT_NATIVE_JSONL="$PWD/c/build/native-vectors/OTC_20261011.jsonl" ctest --test-dir c/build --output-on-failure
```

The helper reads the 14-station fixture in `tests/vectors/1.0`, verifies its checksum, and preserves every station and metadata value. CI uses the same helper and input.

Install the library and public header with CMake:

```sh
cmake --install c/build --prefix /path/to/install
```

CMake consumers can use `find_package(opentideconstants CONFIG REQUIRED)` and link the `opentideconstants::opentideconstants` target. The installation also includes `opentideconstants.pc` for pkg-config consumers.

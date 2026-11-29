# Prediction reference vectors

The `1.0` bundle contains 60 Tier A vectors for 14 synthetic stations.
It covers water levels, current ellipses, multiple bins, and subordinate offsets.
One set includes MA2 and MB2.

The Ruby generator defines the stations and their constants.
The independent WebCalTides strict engine calculates the expected predictions.
Its numerical checks use separate harmonic sums and event search bands.
These vectors check SDK behavior on synthetic signals.

The input release uses OTC's `otc-tcd-20251228-ma2mb2` astronomy table.
Four synthetic parent sets use the `noaa` routing token required by the tide subordinate resolver.
Each parent set has a synthetic record ID, version, and fixture license.

## Check the bundle

Run these commands from the repository root:

```sh
uv run conformance/tools/run_vectors.py --check
uv run conformance/tools/run_vectors.py \
  --runner "uv run conformance/runners/python/runner.py" \
  --report vectors-python.json
```

The consumer checks the checksum manifest before it reads the expectations.
It also checks the exact vector count, station coverage, input hash, source provenance, and scientific checks.
A changed byte causes exit status 2.

The consumer opens an authenticated copy named `OTC_<datestamp>.json` with its checksum sidecar.
It sends the original vector arguments through the existing runner protocol.
It checks every vector, in its original order.

## Comparison rules

Metadata, item keys, counts, event order, and event types must match exactly.
Event times must use whole-second UTC timestamps and differ by at most one second.
Series sample times must match exactly.

| Quantity | Maximum difference |
| --- | --- |
| Height | `1e-5` m |
| Current components, speed, and event velocity | `1e-5` m/s |
| Current direction at speed ≥ `0.01` m/s | `0.01` degrees, using the shortest circular difference |

Numeric directions must remain in `[0,360)`.
Null directions, including slack-event directions, must remain null.
Local-time fields remain null because these vectors use UTC.
These rules implement expected behavior.
They do not change the separate prediction-case tolerances.

## Pending ports and acceptance

`1.0/expected-failures.json` names the prediction ports that remain pending.
A missing prediction feature produces XFAIL for a listed port.
A successful listed port produces XPASS and exit status 1.
Release-reader failures and protocol faults do not become XFAIL.

For an unfiltered RED check, add `--no-expected-failures`.
The null runner must produce 60 FAIL results and no PASS results.

Before accepting a port, remove only that port's pending entries.
Require all 60 vectors to pass against the real SDK.
Require SDK mutations 1–7 and 8a to fail against these vectors.
Other ports remain pending until their own acceptance checks finish.

Exit status 0 permits PASS or declared XFAIL results.
Exit status 1 reports FAIL or XPASS results.
Exit status 2 reports invalid input, configuration, or runner protocol failures.
An XFAIL result does not prove prediction accuracy.

## Regenerate offline

The generator uses the astronomy table from the committed vector release.
It requires Ruby, the `tcd` and `tzinfo` gems, and an existing local copy of the independent oracle.
The generator checks the oracle file hashes against WebCalTides commit `7fb382e946155fc2097c6c5a570627e8bd4a3199`.

Set `ORACLE_ROOT` to the directory that contains that copy of the oracle.
Run the generator from the repository root.

```sh
ruby conformance/vectors/1.0/generate_synthetic.rb "$ORACLE_ROOT" /tmp/otc-synthetic-vectors
cmp conformance/vectors/1.0/vectors-release.json /tmp/otc-synthetic-vectors/vectors-release.json
cmp conformance/vectors/1.0/vectors.json /tmp/otc-synthetic-vectors/vectors.json
```

`1.0/provenance.json` records the generator, oracle, schema, and artifact hashes.
When the schema pin changes, check the input release against the new schema.
The mirror under `tests/vectors/1.0` contains the same input release, vectors, provenance, and checksums.

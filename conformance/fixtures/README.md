# Synthetic conformance fixtures

`good/` contains two synthetic format 1.0 releases: `20991231` and `20991231.2`.

**Licence: CC0-1.0.** All station names, ids, providers and numbers are made up for tests. They are not tidal data. Do not use them to predict tides.

Each release contains JSON, gzip JSON, JSON Lines, metadata, and a dated checksum file.
The gzip files decode to the corresponding JSON files.
The dated `.sha256` files list the artifact checksums.

`OTC_index.json` lists both releases and their file sizes and checksums.
`OTC_latest.json` and `OTC_latest-f1.json` identify `20991231.2`.

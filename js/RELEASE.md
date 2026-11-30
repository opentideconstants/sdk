# Release provenance

Package: `opentideconstants@0.1.0`.

## Sources and build

The runtime source is the `js` directory of
https://github.com/opentideconstants/sdk.

The package version agrees with the public `VERSION` constant and lockfile.

From the SDK checkout's `js` directory, run `npm ci` and `npm pack`. The existing
`prepack` command builds the Node code, browser-compatible code and declarations
with the lockfile's TypeScript compiler. Station name search uses the bundled
Unicode 16.0.0 name-fold table. `supported-formats.json` records the supported
data format. It is not a station release.

The tarball contains `package.json`, `README.md`, `LICENSE`, `CHANGELOG.md`, this
file, `supported-formats.json` and the `bin/otc.js` launcher. Compiled `.js` and
`.d.ts` files are under `dist`. The package has no runtime dependencies.
Node 22.12 or later is required. The package exports the ESM SDK and its package
metadata. The `otc` command exposes the documented station and prediction commands.

## CLI archives

The standalone CLI archives contain the compiled SDK, its worker resources, and
the pinned Node 24.22.3 executable with its licence notices. The launcher finds
the bundled executable relative to its own location. It requires no separate
Node installation. The Linux builds target glibc on arm64 and x64. The macOS
builds target arm64 and x64.

Prepare a directory outside the repository with the four matching official
runtime archives, `SHASUMS256.txt.asc`, and the [Node release signing key][key]
saved as `node-release-key.asc`. The packager verifies the pinned signing key
fingerprint and each runtime archive's signed SHA-256. [Node 24.22.3 archives][node]

From a clean, signed SDK checkout, install the locked build dependencies and
run the packager. Choose a new output directory outside the repository.

```text
npm ci --ignore-scripts --prefix js
ruby js/scripts/package-cli.rb /path/to/node-runtime /path/to/new/cli-artifacts
```

The builder runs the npm prepack build. It records the SDK commit, Node manifest
signer, and input and output hashes. It creates four `otc-<version>-<target>.tar.gz`
archives, `SHA256SUMS`, `manifest.json`, and an `otc.rb` formula bound to the
two macOS archive hashes. Unpack an archive and run its `bin/otc --help`.

Run both checks on each matching target. Keep the archive and `SHA256SUMS`
together. Supply the checksum-verified release `20261130` with its SDK sidecars.
The Linux offline check runs in an isolated container with `--network none`.
The macOS offline check restricts subprocess networking to loopback. The sparse
check needs public release access and starts with an empty cache.

```text
ruby js/scripts/check-cli-artifact.rb /path/to/archive.tar.gz /path/to/offline-receipt /path/to/OTC_20261130.jsonl.gz --offline
ruby js/scripts/check-cli-artifact.rb /path/to/archive.tar.gz /path/to/sparse-receipt /path/to/OTC_20261130.jsonl.gz --sparse
```

For prepublication Homebrew checks, point the generated formula's archive URLs
to the private staging server holding those exact bytes. Verify the SHA-256
values stay unchanged. Install and test the formula on each supported macOS
architecture. Keep the formula and archives private until publication approval.

[key]: https://github.com/nodejs/release-keys/blob/HEAD/keys/5BE8A3F6C8A5C01D106C0AD820B1A390B168D356.asc
[node]: https://nodejs.org/download/release/v24.22.3/

## Attribution and permissions

The existing MIT licence in `LICENSE` applies to the SDK software. Its copyright
notice is retained unchanged from the SDK root licence.

No station releases, harmonic constants, astronomical tables, predictions or
CHS-derived constants or predictions are bundled. Source identity and
runtime-provider metadata can be present in the reader code. They do not grant
permission to use provider data.

An external OTC file retains its own per-source licence, upstream terms and
attribution. Inspect `station.source_records` and the selected model's licence,
and use `otc.attribution([station])` for the release's attribution text. The SDK's
software licence does not replace those terms. The `commercialOnly` option
enforces recorded permissions. It does not establish or extend them.

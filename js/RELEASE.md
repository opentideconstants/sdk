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

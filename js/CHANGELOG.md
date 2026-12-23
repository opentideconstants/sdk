# Changelog

## 0.1.3

- Bump the gradle group except Kotlin 2.5.0, with verification checksums (#75)

## 0.1.2

- Station discovery (near, bounding box, search and station iteration) is much
  faster in Swift and Kotlin, and faster in JavaScript.
- A saved station ID whose station was merged into another now resolves to the
  surviving station. Its `redirected_from` holds the ID you asked for.
- C: cached releases are hashed with the CPU's SHA-256 instructions where the
  hardware has them.
- Kotlin: a read-ahead now stops when its thread is interrupted.
- JavaScript: the cache repairs a station record left incomplete by an
  interrupted write, also when offline.
- Ruby: opening a cached release allocates less memory.
- READMEs: clearer wording on which licence fallbacks carry a restriction.

## 0.1.1

Swift Package Manager install from the repository URL; Kotlin published to Maven Central; no library changes.

## 0.1.0

First full JavaScript/TypeScript SDK release after the registry's
`0.0.0` placeholder. The package and runtime version remain `0.1.0`.

- Read native OTC releases from local files or the release service, with eager
  and streaming access, integrity checks and per-source attribution.
- Discover stations by alias, name, distance and bounding box.
- Predict tides and currents through the existing public API and `otc` commands.
- Ship ESM code and TypeScript declarations, without runtime dependencies.
- Include release provenance and the existing MIT software licence.

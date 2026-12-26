# Vendored web assets — Drift Wasm

Two files in `web/` make the offline-first Drift database work on
web. Both are vendored (committed) so builds never fetch them at
build time. Regenerate with `tool/build_web_assets.sh` after any
drift/sqlite3 upgrade, and commit both files together.

## `web/sqlite3.wasm`

- **Source:** `sqlite3.wasm` asset of the `sqlite3-3.9.3` release of
  <https://github.com/simolus3/sqlite3.dart> — the version matching
  `sqlite3: 3.9.3` resolved in `pubspec.lock` (transitive via
  `drift: 2.36.0`).
- **Size:** 758,836 bytes.
- **SHA-256:** `e7451780e78c56ff864fe9317a0fbcd6aeb2e8de3beba7f5efd963202f7ec3d9`
  (verified against the digest GitHub publishes for the release
  asset; the regeneration script re-verifies on every run).
- **Licence:** SQLite itself is public domain
  (<https://sqlite.org/copyright.html>); the sqlite3.dart packaging
  is MIT. No attribution is required for the public-domain binary;
  this note records provenance anyway.

## `web/drift_worker.js`

- **Source:** compiled from `tool/drift_worker.dart`
  (`WasmDatabase.workerMainForOpen()`) with `dart compile js -O2`
  against drift 2.36.0 from `pubspec.lock`. Drift requires the
  worker to match the drift version the app was compiled with, so
  regenerate on every drift upgrade.
- **Licence:** drift is MIT-licensed; the worker is our own
  compilation of its public entrypoint.

## Serving notes

- The app opens the database with relative URIs
  (`Uri.parse('sqlite3.wasm')`, `Uri.parse('drift_worker.js')`), so
  both files must be served from the app base URL.
- OPFS storage with cross-origin isolation
  (`Cross-Origin-Opener-Policy: same-origin`,
  `Cross-Origin-Embedder-Policy: require-corp`) gives the most
  reliable persistence; without it drift falls back to
  shared-worker/IndexedDB modes, and on browsers with none of these
  to in-memory (the app logs an error — data does not persist).

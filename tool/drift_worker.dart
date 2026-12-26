/// Drift web worker entrypoint. Compiled to `web/drift_worker.js`
/// with `dart compile js -O2` by `tool/build_web_assets.sh` — see
/// `tool/web_assets.md` for provenance and regeneration.
library;

import 'package:drift/wasm.dart';

void main() => WasmDatabase.workerMainForOpen();

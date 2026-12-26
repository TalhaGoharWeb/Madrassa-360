/// Web (Drift Wasm) stored-database primitives: list / export / delete /
/// open-by-name over OPFS + IndexedDB.
///
/// Native builds get the stub (every call throws [UnsupportedError]);
/// web builds get the real implementation backed by
/// `WasmDatabase.probe()` from `package:drift/wasm.dart`. This is the
/// single place that knows the sqlite3.wasm / drift_worker.js asset
/// names (vendored in `web/`, see `tool/web_assets.md`).
library;

export 'web_database_store_stub.dart'
    if (dart.library.js_interop) 'web_database_store_web.dart';

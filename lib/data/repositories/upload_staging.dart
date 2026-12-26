/// اپ لوڈ اسٹیجنگ
/// Bytes staging for offline pending uploads.
///
/// Native: bytes land in app-private storage and the returned path
/// is recorded in `pending_uploads.local_path` for the sync engine.
/// Web: no such filesystem exists, so this returns null and the
/// caller must upload directly (and say so when that fails) — never
/// pretend an offline queue holds the bytes.
library;

export 'upload_staging_stub.dart' if (dart.library.io) 'upload_staging_io.dart';

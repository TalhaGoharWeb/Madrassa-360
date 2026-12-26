/// Reading staged pending-upload bytes: a staged file on native; on
/// web, a stored database by name (cloud backup copies stage the
/// backup's stored-database name as `local_path`).
library;

export 'staged_upload_bytes_native.dart'
    if (dart.library.js_interop) 'staged_upload_bytes_web.dart';

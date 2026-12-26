/// Transport-level error classification without dart:io in the
/// shared error mapper: socket/TLS exception types only exist on
/// native; on web the same failures surface as `http.ClientException`
/// (handled in `app_exceptions.dart` itself).
library;

export 'transport_error_native.dart'
    if (dart.library.js_interop) 'transport_error_web.dart';

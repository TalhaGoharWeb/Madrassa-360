/// Platform log sink for [AppLogger]: rotating files on native,
/// console + bounded memory ring on web.
library;

export 'log_sink_native.dart' if (dart.library.js_interop) 'log_sink_web.dart';

/// نیٹ ورک خرابی کی درجہ بندی
/// Platform-neutral network-error predicates.
///
/// Repositories used to `import 'dart:io'` only to catch
/// SocketException / HandshakeException / TlsException — types that
/// do not exist on web, where a failed fetch surfaces as an http
/// ClientException instead. These predicates keep the native checks
/// exact (dart:io types) and classify the browser shapes on web, so
/// offline queueing / Urdu network messages behave the same on both.
library;

export 'network_error_stub.dart' if (dart.library.io) 'network_error_io.dart';

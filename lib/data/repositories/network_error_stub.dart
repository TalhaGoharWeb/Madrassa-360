/// Web (no dart:io) network-error classification.
///
/// Browsers never throw dart:io's SocketException/HandshakeException:
/// a failed fetch surfaces through package:http as a ClientException
/// whose message carries the browser's wording ('Failed to fetch',
/// 'NetworkError', …). String matching is the only portable signal —
/// the same approach `core/errors/module_error_mapper.dart` already
/// uses. TLS failures are indistinguishable from other fetch failures
/// in a browser, so [isTlsHandshakeError] is always false here and the
/// generic offline message is shown instead (honest: the browser does
/// not tell us it was TLS).
library;

/// True when [error] means "the request never reached the server"
/// (offline / DNS / connection failure) on web.
bool isSocketOfflineError(Object error) {
  final s = error.toString();
  return s.contains('ClientException') ||
      s.contains('SocketException') ||
      s.contains('Failed host lookup') ||
      s.contains('Failed to fetch') ||
      s.contains('NetworkError') ||
      s.contains('ERR_INTERNET_DISCONNECTED') ||
      s.contains('ERR_NETWORK_CHANGED') ||
      s.contains('ERR_NAME_NOT_RESOLVED');
}

/// Always false on web — see library doc.
bool isHandshakeError(Object error) => false;

/// Always false on web — see library doc.
bool isTlsHandshakeError(Object error) => false;

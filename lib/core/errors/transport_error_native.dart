/// Native transport-error classification (dart:io types).
library;

import 'dart:io';

/// `('socket' | 'tls', technicalDetails)` when [e] is a dart:io
/// transport failure, else null.
(String, String)? classifyTransportError(Object e) {
  if (e is SocketException) {
    return (
      'socket',
      'SocketException: ${e.message} (osError=${e.osError})',
    );
  }
  if (e is HandshakeException) {
    return ('tls', 'HandshakeException: ${e.message}');
  }
  if (e is TlsException) {
    return ('tls', 'TlsException: ${e.message}');
  }
  return null;
}

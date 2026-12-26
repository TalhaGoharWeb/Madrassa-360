/// Web transport-error classification.
///
/// dart:io socket/TLS exception types do not exist on web; browser
/// transport failures surface as `http.ClientException`, which
/// `app_exceptions.dart` classifies directly. Nothing to match here.
library;

/// `('socket' | 'tls', technicalDetails)` when [e] is a transport
/// failure, else null. Always null on web (see library doc).
(String, String)? classifyTransportError(Object e) => null;

/// Native network-error classification — exact dart:io types,
/// identical to the `on SocketException` / `on HandshakeException`
/// catches this replaces (web has no dart:io; see the stub).
library;

import 'dart:io';

/// True when [error] is a dart:io [SocketException] (offline / DNS /
/// connection refused — the request never reached the server).
bool isSocketOfflineError(Object error) => error is SocketException;

/// True when [error] is a TLS handshake failure specifically
/// (HandshakeException is a TlsException subclass — check it first
/// for the more specific message, as the old catch order did).
bool isHandshakeError(Object error) => error is HandshakeException;

/// True when [error] is any other TLS failure.
bool isTlsHandshakeError(Object error) => error is TlsException;

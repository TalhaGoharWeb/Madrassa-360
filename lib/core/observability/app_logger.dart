/// Application logger with secret redaction.
///
/// Native: rotating log files under the per-OS application-support
/// directory, inside a `Madrassa360/logs` folder — on Windows under
/// `%APPDATA%\Madrassa 360\Madrassa 360\Madrassa360\logs\`,
/// next to the Drift database (see `lib/data/local/database_provider.dart`).
/// Business data and logs NEVER go under Program Files. Rotation: at
/// most 5 files × 2 MiB (`madrassa360.log`, `madrassa360.1.log` …
/// `madrassa360.4.log`); oldest is dropped. Crash reports go to
/// `logs/crashes/crash_<timestamp>.log`.
///
/// Web: no files — lines go to the browser console plus a bounded
/// in-memory ring that the diagnostics export reads (see
/// `log_sink_web.dart`). The ring is never persisted.
///
/// REDACTION: every logged message / context / error / stack trace passes
/// through [redact], which masks values for keys matching
/// password|token|secret|api[_-]?key|authorization|bearer — including inline
/// `key=value` fragments inside free-form strings — and scrubs emails and
/// Pakistani phone numbers from free text. Never log raw
/// exceptions with stack traces containing tokens.
library;

import 'log_sink.dart';

/// Log severity, ascending.
enum LogLevel { debug, info, warning, error, fatal }

class AppLogger {
  AppLogger._();
  static final AppLogger _instance = AppLogger._();

  /// Singleton accessor: `AppLogger().info('…')`.
  factory AppLogger() => _instance;

  // ── rotation policy ──────────────────────────────────────────────
  static const int maxFiles = 5;
  static const int maxBytesPerFile = 2 * 1024 * 1024;

  static final RegExp _sensitiveKey = RegExp(
    r'password|passwd|pwd|token|secret|api[_-]?key|authorization|bearer|private[_-]?key',
    caseSensitive: false,
  );

  /// Matches inline `key=value` / `key: value` / `"key": "value"` fragments
  /// inside free-form strings (error messages, stack traces, URLs).
  static final RegExp _inlineSecret = RegExp(
    r'''(password|passwd|pwd|token|secret|api[_-]?key|authorization|bearer|private[_-]?key)\s*['"]?\s*[:=]\s*['"]?([^\s'",;}\]]+)''',
    caseSensitive: false,
  );

  /// Email addresses — PII that must not persist in plaintext logs
  /// (e.g. `duplicate key ... (email)=(foo@bar.com)`).
  static final RegExp _emailPattern = RegExp(
    r'''[\w.+-]+@[\w-]+(\.[\w-]+)+''',
    caseSensitive: false,
  );

  /// Pakistani mobile numbers: 11-digit mobile format (mobile prefix
  /// + 7 digits) with optional country prefix and optional dash/space
  /// separator. The leading (0|+92) is required so random digit runs
  /// (amounts, IDs) are never masked. (REG-P4-023: the comment text
  /// previously spelled out a phone-shaped literal — reworded; the
  /// pattern itself is unchanged.)
  static final RegExp _phonePattern = RegExp(
    r'''(\+92|0)3\d{2}[-\s]?\d{7}''',
  );

  static const String mask = '***REDACTED***';
  static const String emailMask = '[EMAIL]';
  static const String phoneMask = '[PHONE]';

  bool _initialized = false;
  bool _initializing = false;
  final PlatformLogSink _sink = createPlatformLogSink(
    maxFiles: maxFiles,
    maxBytesPerFile: maxBytesPerFile,
  );
  String _version = 'unknown';
  String? _tenantId;
  final List<String> _pending = [];

  // ── lifecycle ────────────────────────────────────────────────────

  /// Opens (and rotates) the log file and writes the session-start marker.
  /// Safe to call repeatedly; the second call while initializing waits.
  Future<void> init({String? version}) async {
    if (_initialized) return;
    if (_initializing) {
      while (_initializing) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return;
    }
    _initializing = true;
    try {
      if (version != null) _version = version;
      await _sink.open();
      _initialized = true;
      _writeLine(_sessionMarker('SESSION START'));
      for (final line in _pending) {
        _sink.writeLine(line);
      }
      _pending.clear();
      await _sink.flush();
    } catch (_) {
      // Logging must never crash the app; sink logging stays disabled.
      _initialized = false;
    } finally {
      _initializing = false;
    }
  }

  /// Records the active tenant id for subsequent log lines.
  /// Tenant ids are organisation identifiers, NOT user PII.
  void setTenantId(String? tenantId) {
    if (tenantId == _tenantId) return;
    _tenantId = tenantId;
    if (_initialized) {
      _writeLine(
          _format(LogLevel.info, 'tenant context: ${_tenantId ?? 'unknown'}'));
    }
  }

  Future<void> close() async {
    try {
      if (_initialized) _writeLine(_sessionMarker('SESSION END'));
      await _sink.flush();
      await _sink.close();
    } catch (_) {
      // ignore — logger shutdown is best-effort
    } finally {
      _initialized = false;
    }
  }

  // ── public API ───────────────────────────────────────────────────

  void debug(String message, {Map<String, Object?>? context}) =>
      _log(LogLevel.debug, message, context: context);

  void info(String message, {Map<String, Object?>? context}) =>
      _log(LogLevel.info, message, context: context);

  void warning(String message,
          {Map<String, Object?>? context,
          Object? error,
          StackTrace? stackTrace}) =>
      _log(LogLevel.warning, message,
          context: context, error: error, stackTrace: stackTrace);

  void error(String message,
          {Map<String, Object?>? context,
          Object? error,
          StackTrace? stackTrace}) =>
      _log(LogLevel.error, message,
          context: context, error: error, stackTrace: stackTrace);

  void fatal(String message,
          {Map<String, Object?>? context,
          Object? error,
          StackTrace? stackTrace}) =>
      _log(LogLevel.fatal, message,
          context: context, error: error, stackTrace: stackTrace);

  /// Writes a timestamped crash report (native:
  /// `logs/crashes/crash_<timestamp>.log`; web: into the memory
  /// ring). Also appends a one-line pointer to the main log.
  Future<void> logCrash(String source, Object error, StackTrace? stack) async {
    final ts = DateTime.now();
    final stamp = _stamp(ts);
    try {
      final buf = StringBuffer()
        ..writeln('═' * 72)
        ..writeln('CRASH REPORT — Madrassa 360 $_version')
        ..writeln('source   : $source')
        ..writeln('time     : ${ts.toIso8601String()}')
        ..writeln('tenant   : ${_tenantId ?? 'unknown'}')
        ..writeln('─' * 72)
        ..writeln(redact('error: $error'))
        ..writeln('─' * 72)
        ..writeln(redact('stack:\n${stack ?? StackTrace.current}'))
        ..writeln('═' * 72);
      final path = await _sink.writeCrashReport(stamp, buf.toString());
      _log(
        LogLevel.fatal,
        path != null
            ? 'crash report written: $path'
            : 'crash report recorded (web memory ring)',
        context: {'source': source},
      );
    } catch (_) {
      // best-effort; never throw from crash reporting
    }
  }

  // ── diagnostics export (Wave H) ─────────────────────────────────

  /// Redacted log text for the in-app «تشخیصی رپورٹ بھیجیں» share.
  /// Lines were redacted at write time; the whole bundle is redacted
  /// AGAIN here (defence in depth) and capped to the most recent
  /// [maxChars] so a share sheet never chokes on 10 MB of logs.
  /// Never throws — an unreadable log yields the header alone.
  Future<String> diagnosticsText({int maxChars = 512 * 1024}) async {
    final chunks = <String>[];
    try {
      chunks.addAll(await _sink.readDiagnosticsChunks());
      if (_pending.isNotEmpty) chunks.add(_pending.join('\n'));
    } catch (_) {
      // Header-only bundle; export must never crash Settings.
    }
    return assembleDiagnostics(
      header: 'Madrassa360 diagnostics | version=$_version | '
          'tenant=${_tenantId ?? 'unknown'} | '
          'exported=${DateTime.now().toIso8601String()}',
      chunks: chunks,
      maxChars: maxChars,
    );
  }

  /// Pure assembly (unit-tested): header + redacted chunks, keeping
  /// only the most recent [maxChars] characters of log body.
  static String assembleDiagnostics({
    required String header,
    required List<String> chunks,
    int maxChars = 512 * 1024,
  }) {
    var body = chunks.join('\n');
    if (body.length > maxChars) {
      body = '…(older log lines omitted)…\n'
          '${body.substring(body.length - maxChars)}';
    }
    return '${redact(header)}\n${redact(body)}';
  }

  // ── redaction (pure, unit-testable) ──────────────────────────────

  /// Recursively masks values whose keys look like secrets, and scrubs
  /// PII (emails, Pakistani phone numbers) from free-form strings.
  ///
  /// Handles nested [Map]s and [Iterable]s; free-form strings are scanned
  /// for inline `key=value`-style fragments, then emails, then phone
  /// numbers. Everything else passes through untouched. Pure function —
  /// safe to unit test.
  static Object? redact(Object? value) {
    if (value is Map) {
      return value.map((k, v) =>
          MapEntry(k, _sensitiveKey.hasMatch('$k') ? mask : redact(v)));
    }
    if (value is Iterable) {
      return value.map(redact).toList();
    }
    if (value is String) {
      var out = _inlineSecret.hasMatch(value)
          ? value.replaceAllMapped(_inlineSecret, (m) => '${m.group(1)}=$mask')
          : value;
      out = out.replaceAll(_emailPattern, emailMask);
      out = out.replaceAll(_phonePattern, phoneMask);
      return out;
    }
    return value;
  }

  // ── internals ────────────────────────────────────────────────────

  void _log(LogLevel level, String message,
      {Map<String, Object?>? context, Object? error, StackTrace? stackTrace}) {
    try {
      final buf = StringBuffer(_format(level, message));
      if (context != null && context.isNotEmpty) {
        buf.write(' | ctx=${redact(context)}');
      }
      if (error != null) {
        buf.write(' | err=${redact('$error')}');
      }
      if (stackTrace != null) {
        buf.write('\n${redact('$stackTrace')}');
      }
      _writeLine(buf.toString());
    } catch (_) {
      // never throw from the logger
    }
  }

  String _format(LogLevel level, String message) {
    final ts = DateTime.now().toIso8601String();
    final redacted = redact(message);
    return '[$ts] [${level.name.toUpperCase()}] [tenant=${_tenantId ?? 'unknown'}] $redacted';
  }

  String _sessionMarker(String kind) {
    final ts = DateTime.now().toIso8601String();
    return "${'═' * 24} $kind $ts | Madrassa 360 $_version | tenant=${_tenantId ?? 'unknown'} ${'═' * 24}";
  }

  void _writeLine(String line) {
    try {
      if (_initialized) {
        _sink.writeLine(line);
      } else {
        // Buffer early-startup lines (bounded) until init() opens the sink.
        if (_pending.length < 500) _pending.add(line);
      }
    } catch (_) {
      // never throw from the logger
    }
  }

  String _stamp(DateTime ts) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${ts.year}${two(ts.month)}${two(ts.day)}_'
        '${two(ts.hour)}${two(ts.minute)}${two(ts.second)}';
  }
}

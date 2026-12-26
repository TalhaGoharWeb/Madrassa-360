/// Web log sink: browser console + a bounded in-memory ring.
///
/// There is no log file on web. Lines go to the console (visible in
/// devtools) and into a ring buffer capped at [maxRingLines] lines /
/// [maxRingChars] characters, which is what the in-app diagnostics
/// export reads. The ring is tab-local and dies with the tab — it is
/// never persisted, so a sign-out wipe has nothing extra to clear.
/// Lines are already redacted by AppLogger before they reach here.
library;

PlatformLogSink createPlatformLogSink({
  required int maxFiles,
  required int maxBytesPerFile,
}) =>
    PlatformLogSink._();

class PlatformLogSink {
  PlatformLogSink._();

  static const int maxRingLines = 2000;
  static const int maxRingChars = 512 * 1024;

  final List<String> _ring = [];
  int _ringChars = 0;
  bool _open = false;

  bool get isOpen => _open;

  Future<void> open() async {
    _open = true;
  }

  void writeLine(String line) {
    // ignore: avoid_print — the browser console IS the web log file.
    print(line);
    _ring.add(line);
    _ringChars += line.length + 1;
    while (_ring.length > maxRingLines || _ringChars > maxRingChars) {
      _ringChars -= _ring.removeAt(0).length + 1;
    }
  }

  Future<void> flush() async {}

  Future<void> close() async {
    _open = false;
  }

  /// The whole ring as one chunk (oldest line first).
  Future<List<String>> readDiagnosticsChunks() async =>
      _ring.isEmpty ? const [] : [_ring.join('\n')];

  /// No crash file on web: the report goes into the ring (and the
  /// console) so the diagnostics export still carries it. Returns
  /// null — there is no path to point at.
  Future<String?> writeCrashReport(String stamp, String content) async {
    for (final line in content.split('\n')) {
      writeLine(line);
    }
    return null;
  }
}

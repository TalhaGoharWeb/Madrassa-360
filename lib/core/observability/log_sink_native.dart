/// Native file log sink: `<app-support>/Madrassa360/logs/` with
/// rotation (at most [maxFiles] files × [maxBytesPerFile]).
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

PlatformLogSink createPlatformLogSink({
  required int maxFiles,
  required int maxBytesPerFile,
}) =>
    PlatformLogSink._(maxFiles: maxFiles, maxBytesPerFile: maxBytesPerFile);

class PlatformLogSink {
  PlatformLogSink._({required this.maxFiles, required this.maxBytesPerFile});

  final int maxFiles;
  final int maxBytesPerFile;

  File? _file;
  IOSink? _sink;
  Directory? _logDir;
  int _lineCount = 0;

  bool get isOpen => _sink != null;

  /// Opens (and rotates) the log file. Throws on failure — the
  /// caller (AppLogger.init) disables file logging then.
  Future<void> open() async {
    final support = await getApplicationSupportDirectory();
    _logDir = Directory(p.join(support.path, 'Madrassa360', 'logs'));
    await _logDir!.create(recursive: true);
    _file = File(p.join(_logDir!.path, 'madrassa360.log'));
    await _rotateIfNeeded();
    _sink = _file!.openWrite(mode: FileMode.append);
  }

  void writeLine(String line) {
    _sink?.writeln(line);
    // Cheap periodic rotation check: only stat the file every ~50 lines.
    _lineCount++;
    if (_lineCount % 50 == 0) {
      unawaited(_rotateIfNeeded());
    }
  }

  Future<void> flush() async => _sink?.flush();

  Future<void> close() async {
    await _sink?.flush();
    await _sink?.close();
    _sink = null;
  }

  /// Log file contents, oldest rotation first, current file last.
  Future<List<String>> readDiagnosticsChunks() async {
    await _sink?.flush();
    final dir = _logDir ??
        Directory(p.join((await getApplicationSupportDirectory()).path,
            'Madrassa360', 'logs'));
    final chunks = <String>[];
    for (var i = maxFiles - 1; i >= 1; i--) {
      final f = File(p.join(dir.path, 'madrassa360.$i.log'));
      if (await f.exists()) chunks.add(await f.readAsString());
    }
    final current = File(p.join(dir.path, 'madrassa360.log'));
    if (await current.exists()) chunks.add(await current.readAsString());
    return chunks;
  }

  /// Writes `logs/crashes/crash_<stamp>.log`; returns its path.
  Future<String?> writeCrashReport(String stamp, String content) async {
    final dir = _logDir ??
        Directory(p.join((await getApplicationSupportDirectory()).path,
            'Madrassa360', 'logs'));
    final crashDir = Directory(p.join(dir.path, 'crashes'));
    await crashDir.create(recursive: true);
    final report = File(p.join(crashDir.path, 'crash_$stamp.log'));
    await report.writeAsString(content);
    return report.path;
  }

  Future<void> _rotateIfNeeded() async {
    final file = _file;
    if (file == null || !await file.exists()) return;
    if (await file.length() < maxBytesPerFile) return;
    await _rotate();
  }

  /// madrassa360.log → .1 → .2 → .3 → .4 (oldest dropped).
  Future<void> _rotate() async {
    try {
      await _sink?.flush();
      await _sink?.close();
      _sink = null;
      final dir = _logDir!;
      final oldest = File(p.join(dir.path, 'madrassa360.${maxFiles - 1}.log'));
      if (await oldest.exists()) await oldest.delete();
      for (var i = maxFiles - 2; i >= 1; i--) {
        final src = File(p.join(dir.path, 'madrassa360.$i.log'));
        if (await src.exists()) {
          await src.rename(p.join(dir.path, 'madrassa360.${i + 1}.log'));
        }
      }
      if (await _file!.exists()) {
        await _file!.rename(p.join(dir.path, 'madrassa360.1.log'));
      }
      _sink = _file!.openWrite(mode: FileMode.append);
    } catch (_) {
      // Best-effort fallback: retry opening the sink; if that fails
      // too, logging stays disabled — the logger must never throw.
      try {
        _sink ??= _file?.openWrite(mode: FileMode.append);
      } catch (_) {
        // Deliberately silent: the logger must never log about itself.
      }
    }
  }
}

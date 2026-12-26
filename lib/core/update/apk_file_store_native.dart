/// Native APK temp-file store.
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Default temp directory path for the downloaded APK.
Future<String> defaultApkTempDirPath() async =>
    (await getTemporaryDirectory()).path;

/// Streaming writer for the downloaded APK bytes.
class ApkFileWriter {
  ApkFileWriter._(this.path, this._sink);

  /// Absolute path the APK is being written to.
  final String path;
  final IOSink _sink;

  /// Create/truncate the file at [path] and open it for writing.
  static Future<ApkFileWriter> create(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
    return ApkFileWriter._(path, file.openWrite());
  }

  void add(List<int> chunk) => _sink.add(chunk);

  Future<void> flush() => _sink.flush();

  Future<void> close() => _sink.close();

  /// First [count] bytes of the written file (APK/ZIP magic check).
  Future<List<int>> head(int count) async {
    final raf = await File(path).open();
    try {
      return await raf.read(count);
    } finally {
      await raf.close();
    }
  }

  /// Best-effort delete of any stale file at [path] before a
  /// download starts, so an HTTP error leaves nothing behind.
  static Future<void> deleteQuietlyAt(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best effort — a leftover temp file is harmless.
    }
  }

  /// Best-effort delete (partial/cancelled downloads).
  Future<void> deleteQuietly() async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best effort — a leftover temp file is harmless.
    }
  }
}

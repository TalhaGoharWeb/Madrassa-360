/// Web APK store: honestly unsupported.
///
/// In-app APK install exists only on Android
/// (`ApkUpdateInstaller.supportsInAppInstall` is false on web), so
/// `downloadApk` is never reached in production web builds. If it is
/// called anyway, it fails honestly instead of pretending a file
/// was written.
library;

/// No temp directory on web.
Future<String> defaultApkTempDirPath() async => '';

/// Streaming writer for the downloaded APK bytes. Web: [create]
/// always throws [UnsupportedError].
class ApkFileWriter {
  ApkFileWriter._(this.path);

  /// Absolute path the APK would be written to.
  final String path;

  static Future<ApkFileWriter> create(String path) async {
    throw UnsupportedError(
      'APK download-to-file is not available on web; '
      'the update opens in the browser instead',
    );
  }

  void add(List<int> chunk) {}

  Future<void> flush() async {}

  Future<void> close() async {}

  Future<List<int>> head(int count) async => const [];

  static Future<void> deleteQuietlyAt(String path) async {}

  Future<void> deleteQuietly() async {}
}

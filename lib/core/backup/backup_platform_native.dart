/// Native backup storage: `.db` files under
/// `<appSupport>/Madrassa360/backups` (under %APPDATA% on Windows,
/// never Program Files).
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/local/app_database.dart';
import '../../data/local/database_provider.dart';
import '../../data/repositories/storage_repository.dart';

class BackupPlatform {
  BackupPlatform._();

  /// Cloud copy via the pending-uploads queue needs a staged file;
  /// available on native.
  static bool get supportsCloudCopy => true;

  /// `<appSupport>/Madrassa360/backups` — created on demand.
  static Future<String> defaultBackupDirPath() async {
    // Same test override the database + wipe use, so tests (and only
    // tests) can point backups at a temp dir without platform channels.
    final supportPath =
        testSupportDirOverride ?? (await getApplicationSupportDirectory()).path;
    final dir = Directory(p.join(supportPath, 'Madrassa360', 'backups'));
    await dir.create(recursive: true);
    return dir.path;
  }

  /// Consistent snapshot of the live database into a new backup file
  /// named [fileName], opened as [AppDatabase] for scrub/manifest.
  ///
  /// SYNC-H7 torn snapshot: checkpoint + raw file copy raced with
  /// live writes — a write landing mid-copy produced a torn file
  /// whose manifest checksum still "verified" (it was computed on
  /// the torn copy). VACUUM INTO takes a consistent snapshot under
  /// SQLite's own locking, safe while the app keeps writing.
  static Future<({String path, AppDatabase copyDb})> snapshotLiveDatabase({
    required AppDatabase liveDb,
    required String fileName,
    String? destinationDir,
  }) async {
    final livePath = await databaseFile();
    if (!await File(livePath).exists()) {
      throw StateError('Live database file not found at $livePath.');
    }
    final dirPath = destinationDir ?? await defaultBackupDirPath();
    await Directory(dirPath).create(recursive: true);
    final copyPath = p.join(dirPath, fileName);
    // VACUUM INTO does not accept bound parameters on all SQLite
    // builds, so a single-quote-escaped literal is the portable form.
    final escaped = copyPath.replaceAll("'", "''");
    await liveDb.customStatement("VACUUM INTO '$escaped';");
    return (
      path: copyPath,
      copyDb: AppDatabase(NativeDatabase(File(copyPath)))
    );
  }

  /// Existence/size/header pre-checks for verify, without opening.
  static Future<({bool exists, int sizeBytes, List<int> header})> probeBackup(
    String path,
  ) async {
    final file = File(path);
    if (!await file.exists()) {
      return (exists: false, sizeBytes: 0, header: const <int>[]);
    }
    final size = await file.length();
    final header = size == 0 ? const <int>[] : await file.openRead(0, 16).first;
    return (exists: true, sizeBytes: size, header: header);
  }

  /// Open a backup for verification. The caller sets
  /// `PRAGMA query_only = ON` immediately.
  static Future<AppDatabase> openBackupDatabase(String path) async =>
      AppDatabase(NativeDatabase(File(path)));

  static Future<int> backupSizeBytes(String path) => File(path).length();

  /// Backup files in [directory] (default: the backups dir) whose
  /// names start with [prefix] and end in `.db`.
  static Future<List<({String path, int sizeBytes, DateTime modifiedAt})>>
      listBackupFiles({String? directory, required String prefix}) async {
    final dir = Directory(directory ?? await defaultBackupDirPath());
    if (!await dir.exists()) return [];
    final out = <({String path, int sizeBytes, DateTime modifiedAt})>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith(prefix) || !name.endsWith('.db')) continue;
      final stat = await entity.stat();
      out.add((
        path: entity.path,
        sizeBytes: stat.size,
        modifiedAt: stat.modified,
      ));
    }
    return out;
  }

  /// Delete a backup file. Safety: the path must resolve INSIDE the
  /// backups directory, and it must never be the live database file.
  /// Throws [StateError] on any violation.
  static Future<void> deleteBackupFile(String path) async {
    final backupsDir = await defaultBackupDirPath();
    final canonical = p.canonicalize(path);
    final dirCanonical = p.canonicalize(backupsDir);
    if (!p.isWithin(dirCanonical, canonical)) {
      throw StateError(
        'Refusing to delete outside the backups directory: $path',
      );
    }
    final livePath = await databaseFile();
    if (p.canonicalize(livePath) == canonical) {
      throw StateError('Refusing to delete the live database file.');
    }
    final file = File(canonical);
    if (!await file.exists()) {
      throw StateError('Backup file not found: $path');
    }
    await file.delete();
  }

  /// Replace the live database file with the backup at [sourcePath].
  /// The live connection must already be closed. Stale WAL/SHM/journal
  /// sidecars are removed — the restored file is self-contained.
  static Future<void> replaceLiveDatabase(String sourcePath) async {
    final livePath = await databaseFile();
    for (final suffix in ['-wal', '-shm', '-journal']) {
      final sidecar = File('$livePath$suffix');
      if (await sidecar.exists()) await sidecar.delete();
    }
    await File(sourcePath).copy(livePath);
  }

  /// Record a created backup for listing. Native lists the directory,
  /// so this is a no-op; web keeps a registry (IndexedDB names cannot
  /// be enumerated).
  static Future<void> registerCreatedBackup(
    String path, {
    required int sizeBytes,
  }) async {}

  /// Best-effort cloud copy via the pending-uploads queue.
  static Future<String> enqueueCloudCopy({
    required AppDatabase db,
    required String tenantId,
    required String backupPath,
    required String bucket,
  }) async {
    final fileName = p.basename(backupPath);
    if (!await File(backupPath).exists()) {
      throw StateError('Backup file not found: $backupPath');
    }
    return PendingUploadQueue.enqueueUpload(
      db,
      tenantId: tenantId,
      stagedFile: File(backupPath),
      bucket: bucket,
      destPath: '$tenantId/backups/$fileName',
    );
  }
}

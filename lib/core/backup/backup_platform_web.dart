/// Web backup storage: each backup is a named Drift Wasm stored
/// database (OPFS/IndexedDB) holding the same scrubbed SQLite copy +
/// `_backup_manifest` as a native `.db` file. A backup "path" on web
/// is that stored-database name (no `.db`, no directory).
///
/// Listing: OPFS names can be enumerated by the drift probe;
/// IndexedDB names cannot, so created backups are also recorded in a
/// SharedPreferences registry ([webBackupRegistryKey], allowlisted
/// through the sign-out wipe like the native backups folder) and the
/// list is registry ∪ probe, pruned to databases that still exist.
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../data/local/app_database.dart';
import '../../data/local/database_provider_common.dart';
import '../observability/app_logger.dart';
import '../platform/web_database_store.dart';
import 'backup_platform.dart' show webBackupRegistryKey;

class BackupPlatform {
  BackupPlatform._();

  /// Cloud copy works on web: the pending-uploads row stages the
  /// backup's stored-database name as `local_path`, and the sync
  /// engine exports its bytes at upload time
  /// (`staged_upload_bytes_web.dart`).
  static bool get supportsCloudCopy => true;

  /// Web has no backups directory; names live in browser storage.
  static Future<String> defaultBackupDirPath() async => '';

  static String _nameFor(String fileName) => fileName.endsWith('.db')
      ? fileName.substring(0, fileName.length - 3)
      : fileName;

  /// Snapshot the live database into a new stored database named
  /// after [fileName], opened for scrub/manifest.
  ///
  /// The live database stays open (as with native VACUUM INTO), so
  /// the snapshot is an export of its bytes; the copy is then
  /// integrity-checked and the export retried if a concurrent write
  /// tore it — a torn backup is never handed back as good.
  static Future<({String path, AppDatabase copyDb})> snapshotLiveDatabase({
    required AppDatabase liveDb,
    required String fileName,
    String? destinationDir,
  }) async {
    if (destinationDir != null) {
      throw UnsupportedError(
        'backup destination directories do not exist on web; '
        'backups are stored databases in browser storage',
      );
    }
    final name = _nameFor(fileName);
    if (await storedDatabaseExists(name)) {
      throw StateError('backup already exists: $name');
    }
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      final bytes = await exportStoredDatabase(liveDatabaseName);
      if (bytes == null) {
        throw StateError('Live database not found in browser storage.');
      }
      final connection = await openStoredDatabase(
        name,
        initializeBytes: bytes,
        enableMigrations: false,
      );
      final copyDb = AppDatabase(connection);
      try {
        final check = await copyDb.customSelect('PRAGMA integrity_check').get();
        final ok = check.isNotEmpty &&
            '${check.first.data.values.first}'.toLowerCase() == 'ok';
        if (ok) return (path: name, copyDb: copyDb);
        lastError = StateError('snapshot integrity_check failed');
      } catch (e) {
        lastError = e;
      }
      await copyDb.close();
      await deleteStoredDatabase(name);
    }
    throw StateError('backup snapshot failed after retries: $lastError');
  }

  /// Existence/size/header pre-checks for verify, without opening.
  static Future<({bool exists, int sizeBytes, List<int> header})> probeBackup(
    String path,
  ) async {
    final bytes = await exportStoredDatabase(_nameFor(path));
    if (bytes == null) {
      return (exists: false, sizeBytes: 0, header: const <int>[]);
    }
    return (
      exists: true,
      sizeBytes: bytes.length,
      header: bytes.take(16).toList(),
    );
  }

  /// Open a backup for verification. Migrations are disabled so
  /// verifying an older-schema backup never modifies it; the caller
  /// sets `PRAGMA query_only = ON` immediately.
  static Future<AppDatabase> openBackupDatabase(String path) async {
    final connection = await openStoredDatabase(
      _nameFor(path),
      enableMigrations: false,
    );
    return AppDatabase(connection);
  }

  static Future<int> backupSizeBytes(String path) async {
    final bytes = await exportStoredDatabase(_nameFor(path));
    if (bytes == null) {
      throw StateError('Backup not found: $path');
    }
    return bytes.length;
  }

  /// Backups whose names start with [prefix]: registry ∪ OPFS probe,
  /// pruned to databases that still exist.
  static Future<List<({String path, int sizeBytes, DateTime modifiedAt})>>
      listBackupFiles({String? directory, required String prefix}) async {
    if (directory != null) {
      throw UnsupportedError(
        'backup directories do not exist on web; '
        'backups are stored databases in browser storage',
      );
    }
    final byName = <String, ({int sizeBytes, DateTime modifiedAt})>{};
    for (final entry in await _readRegistry()) {
      if (entry.name.startsWith(prefix)) {
        byName[entry.name] =
            (sizeBytes: entry.sizeBytes, modifiedAt: entry.createdAt);
      }
    }
    try {
      for (final stored in await listStoredDatabases()) {
        if (!stored.name.startsWith(prefix)) continue;
        byName.putIfAbsent(
          stored.name,
          () => (
            sizeBytes: 0,
            modifiedAt: _timestampFromName(stored.name) ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          ),
        );
      }
    } catch (e) {
      AppLogger().warning('backup probe failed; registry only', error: e);
    }
    final out = <({String path, int sizeBytes, DateTime modifiedAt})>[];
    for (final entry in byName.entries) {
      if (!await storedDatabaseExists(entry.key)) continue;
      var size = entry.value.sizeBytes;
      if (size == 0) {
        size = (await exportStoredDatabase(entry.key))?.length ?? 0;
      }
      out.add((
        path: entry.key,
        sizeBytes: size,
        modifiedAt: entry.value.modifiedAt,
      ));
    }
    return out;
  }

  /// Delete a backup stored database. Safety: only backup-prefixed
  /// names, never the live database. Throws [StateError] otherwise.
  static Future<void> deleteBackupFile(String path) async {
    final name = _nameFor(path);
    if (name == liveDatabaseName ||
        name.contains('/') ||
        !name.startsWith('madrassa360-backup-')) {
      throw StateError('Refusing to delete non-backup database: $path');
    }
    if (!await storedDatabaseExists(name)) {
      throw StateError('Backup not found: $path');
    }
    await deleteStoredDatabase(name);
    await _removeFromRegistry(name);
  }

  /// Replace the live stored database with the backup at
  /// [sourcePath]. The live connection must already be closed. The
  /// source bytes are verified in place after seeding.
  static Future<void> replaceLiveDatabase(String sourcePath) async {
    final bytes = await exportStoredDatabase(_nameFor(sourcePath));
    if (bytes == null || sqliteUserVersion(bytes) == null) {
      throw StateError('Backup source unreadable: $sourcePath');
    }
    await deleteStoredDatabase(liveDatabaseName);
    final connection = await openStoredDatabase(
      liveDatabaseName,
      initializeBytes: bytes,
      enableMigrations: false,
    );
    final db = AppDatabase(connection);
    try {
      await db.customSelect('SELECT 1').get();
    } finally {
      await db.close();
    }
    final exported = await exportStoredDatabase(liveDatabaseName);
    if (exported == null || sqliteUserVersion(exported) == null) {
      throw StateError('restored live database could not be verified');
    }
  }

  /// Record a created backup in the registry so it stays listable
  /// even where IndexedDB names cannot be enumerated.
  static Future<void> registerCreatedBackup(
    String path, {
    required int sizeBytes,
  }) async {
    final entries = await _readRegistry()
      ..removeWhere((e) => e.name == path)
      ..add((
        name: path,
        sizeBytes: sizeBytes,
        createdAt: DateTime.now().toUtc(),
      ));
    await _writeRegistry(entries);
  }

  /// Enqueue a cloud copy: same `pending_uploads` row the native
  /// PendingUploadQueue inserts, with the backup's stored-database
  /// name as `local_path` (the sync engine exports its bytes when
  /// draining). Destination keeps the native `.db` file name.
  static Future<String> enqueueCloudCopy({
    required AppDatabase db,
    required String tenantId,
    required String backupPath,
    required String bucket,
  }) async {
    final name = _nameFor(backupPath);
    if (!await storedDatabaseExists(name)) {
      throw StateError('Backup not found: $backupPath');
    }
    final id = const Uuid().v4();
    await db.customInsert(
      'INSERT INTO pending_uploads '
      '(id, tenant_id, local_path, bucket, dest_path, op, status, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(id),
        Variable.withString(tenantId),
        Variable.withString(name),
        Variable.withString(bucket),
        Variable.withString('$tenantId/backups/$name.db'),
        Variable.withString('upload'),
        Variable.withString('pending'),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
    return id;
  }

  // ── registry ────────────────────────────────────────────────────

  static Future<List<({String name, int sizeBytes, DateTime createdAt})>>
      _readRegistry() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(webBackupRegistryKey);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map((m) {
            return (
              name: '${m['name']}',
              sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
              createdAt: DateTime.tryParse('${m['createdAt']}') ??
                  DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
            );
          })
          .where((e) => e.name.isNotEmpty)
          .toList();
    } catch (e) {
      AppLogger().warning('web backup registry unreadable', error: e);
      return [];
    }
  }

  static Future<void> _writeRegistry(
    List<({String name, int sizeBytes, DateTime createdAt})> entries,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      webBackupRegistryKey,
      jsonEncode([
        for (final e in entries)
          {
            'name': e.name,
            'sizeBytes': e.sizeBytes,
            'createdAt': e.createdAt.toIso8601String(),
          },
      ]),
    );
  }

  static Future<void> _removeFromRegistry(String name) async {
    final entries = await _readRegistry()
      ..removeWhere((e) => e.name == name);
    await _writeRegistry(entries);
  }

  /// `...-yyyyMMdd-HHmmssmmm` suffix of a backup name, when present.
  static DateTime? _timestampFromName(String name) {
    final match = RegExp(r'-(\d{8})-(\d{9})$').firstMatch(name);
    if (match == null) return null;
    final d = match.group(1)!;
    final t = match.group(2)!;
    return DateTime.utc(
      int.parse(d.substring(0, 4)),
      int.parse(d.substring(4, 6)),
      int.parse(d.substring(6, 8)),
      int.parse(t.substring(0, 2)),
      int.parse(t.substring(2, 4)),
      int.parse(t.substring(4, 6)),
      int.parse(t.substring(6, 9)),
    );
  }
}

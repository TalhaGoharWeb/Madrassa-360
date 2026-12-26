/// Web (Drift Wasm) implementation of the database provider.
///
/// The live database is a Drift Wasm stored database named
/// [liveDatabaseName] in OPFS (preferred) or IndexedDB, opened via
/// `WasmDatabase.open` with the vendored `sqlite3.wasm` +
/// `drift_worker.js` assets (see `tool/web_assets.md`). The public
/// API is identical to the native implementation; where native takes
/// a file path, web takes a stored-database name.
///
/// SEC-H12 / WIN-H3 honesty on web: sign-out wipe really deletes the
/// stored database from OPFS/IndexedDB (`WasmProbeResult.
/// deleteDatabase`) and verifies with a fresh probe that it is gone
/// before a fresh database is opened. If deletion cannot be verified,
/// the old database is parked under a wipe-failed name (out of the
/// live path) and a [StateError] is thrown — never a fake "wiped".
/// Quarantine parks the bytes under a quarantine name the same way
/// (export → seed parked copy → verify → delete live), so the
/// previous user's unsynced work survives account switch exactly as
/// the native rename does.
library;

import 'dart:typed_data';

import 'package:drift/wasm.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/observability/app_logger.dart';
import '../../core/platform/web_database_store.dart';
import 'app_database.dart';
import 'database_provider_common.dart';

AppDatabase? _instance;

/// Test override for the support directory path. Web has no
/// filesystem, so this is accepted for API compatibility and ignored.
String? testSupportDirOverride;

/// The live stored-database name (web counterpart of the native
/// database file path).
Future<String> databaseFile() async => liveDatabaseName;

/// Wave C guard, web edition: export the stored database's bytes
/// (without opening it), read `user_version` from the header, and
/// apply the same decision as native — downgrade refused untouched,
/// upgrade parks a pre-migration copy (newest 3 kept) before Drift
/// migrates. A missing/unreadable database is the fresh-install path.
Future<void> guardDatabaseOpen(String name) async {
  final bytes = await exportStoredDatabase(name);
  if (bytes == null) return; // fresh install
  final version = sqliteUserVersion(bytes);
  switch (decideDatabaseOpen(version, AppDatabase.currentSchemaVersion)) {
    case DatabaseOpenAction.open:
      return;
    case DatabaseOpenAction.refuseDowngrade:
      throw DatabaseDowngradeException(
          version!, AppDatabase.currentSchemaVersion);
    case DatabaseOpenAction.backupThenOpen:
      final parkedName = 'madrassa360-pre-migration-v$version-'
          'to-v${AppDatabase.currentSchemaVersion}-'
          '${databaseNameStamp(DateTime.now())}';
      await _seedStoredDatabase(parkedName, bytes);
      AppLogger().warning(
        'Pre-migration database backup: $parkedName '
        '(v$version → v${AppDatabase.currentSchemaVersion})',
      );
      await _prunePreMigrationBackups();
  }
}

/// Seed a new stored database [name] from [bytes] and verify the
/// bytes really landed (export round-trip). Throws on failure —
/// callers must not delete the source when the copy is unproven.
Future<void> _seedStoredDatabase(String name, Uint8List bytes) async {
  final connection = await openStoredDatabase(
    name,
    initializeBytes: bytes,
    enableMigrations: false,
  );
  final db = AppDatabase(connection);
  try {
    // Force the worker to materialize the database from the seed
    // bytes; enableMigrations:false keeps user_version untouched.
    await db.customSelect('SELECT 1').get();
  } finally {
    await db.close();
  }
  final exported = await exportStoredDatabase(name);
  if (exported == null || sqliteUserVersion(exported) == null) {
    throw StateError('seeding stored database "$name" could not be '
        'verified; refusing to treat the copy as parked');
  }
}

Future<void> _prunePreMigrationBackups() async {
  try {
    final stored = await listStoredDatabases();
    final olds = stored
        .map((e) => e.name)
        .where((n) => n.startsWith('madrassa360-pre-migration-'))
        .toSet()
        .toList()
      ..sort((a, b) => b.compareTo(a)); // stamp sorts newest first
    for (final old in olds.skip(3)) {
      await deleteStoredDatabase(old);
    }
  } catch (e) {
    // IndexedDB names cannot be enumerated, so pruning is best-effort
    // there; never block opening on it.
    AppLogger().warning('pre-migration backup prune failed', error: e);
  }
}

/// Opens (and memoizes) the singleton [AppDatabase] over Drift Wasm.
Future<AppDatabase> openDatabase() async {
  final existing = _instance;
  if (existing != null) return existing;
  await guardDatabaseOpen(liveDatabaseName);
  final result = await WasmDatabase.open(
    databaseName: liveDatabaseName,
    sqlite3Uri: sqlite3WasmUri,
    driftWorkerUri: driftWorkerUri,
  );
  if (result.chosenImplementation == WasmStorageImplementation.inMemory) {
    // Honest degradation: the app runs, but nothing persists across
    // reloads (offline queue included). Never claim offline support
    // in this state.
    AppLogger().error(
      'Drift Wasm fell back to IN-MEMORY storage '
      '(missing browser features: ${result.missingFeatures}); '
      'local data will not survive a reload',
    );
  } else {
    AppLogger().info(
      'Drift Wasm database open '
      '(${result.chosenImplementation.name})',
    );
  }
  final db = AppDatabase(result.resolvedExecutor);
  _instance = db;
  return db;
}

/// The app's database. Reads the module singleton created by
/// [openDatabase].
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = _instance;
  if (db == null) {
    throw StateError(
      'appDatabaseProvider was read before the database was opened. '
      'Call await openDatabase() in main() before runApp.',
    );
  }
  return db;
});

/// Closes the memoized database and forgets it, so a later
/// [openDatabase] re-opens cleanly.
Future<void> closeDatabase() async {
  final db = _instance;
  _instance = null;
  await db?.close();
}

/// Delete stored databases named by [paths] with retries, returning
/// the names that still exist afterwards (web counterpart of the
/// native file delete; `-wal`/`-shm`/`-journal` companion names do
/// not exist as separate stored databases and count as gone).
/// [deleteFile] is injectable for tests.
Future<List<String>> deleteFilesWithRetry(
  List<String> paths, {
  int attempts = 4,
  Duration delay = const Duration(milliseconds: 250),
  Future<void> Function(String path)? deleteFile,
}) async {
  final failed = <String>[];
  for (final path in paths) {
    if (path.endsWith('-wal') ||
        path.endsWith('-shm') ||
        path.endsWith('-journal')) {
      continue; // no companion databases in OPFS/IndexedDB storage
    }
    var gone = false;
    for (var attempt = 0; attempt < attempts && !gone; attempt++) {
      try {
        if (!await storedDatabaseExists(path)) {
          gone = true;
          break;
        }
        await (deleteFile?.call(path) ?? deleteStoredDatabase(path));
        gone = !await storedDatabaseExists(path);
      } catch (e) {
        AppLogger().warning('stored database delete failed: $path', error: e);
        gone = false;
      }
      if (!gone && attempt + 1 < attempts) {
        await Future<void>.delayed(delay);
      }
    }
    if (!gone) failed.add(path);
  }
  return failed;
}

/// SEC-H12 wipe, web edition: close, delete the stored database from
/// OPFS/IndexedDB, verify it is gone, then open a fresh empty one.
/// If deletion fails, the bytes are parked under a wipe-failed name
/// and a [StateError] is thrown either way (WIN-H3) — the caller must
/// never report "wiped".
Future<AppDatabase> wipeAndReopenDatabase() async {
  await closeDatabase();
  final failed = await deleteFilesWithRetry([liveDatabaseName]);
  if (failed.isNotEmpty) {
    String? parked;
    try {
      final bytes = await exportStoredDatabase(liveDatabaseName);
      if (bytes != null) {
        final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
        parked = 'madrassa360-wipe-failed-$stamp';
        await _seedStoredDatabase(parked, bytes);
        await deleteStoredDatabase(liveDatabaseName);
      }
    } catch (e) {
      AppLogger().error(
        'wipeAndReopenDatabase: delete AND quarantine-park failed; '
        'previous tenant database may still be live',
        error: e,
      );
    }
    if (parked != null || !await storedDatabaseExists(liveDatabaseName)) {
      await openDatabase();
      throw StateError(
        'database wipe incomplete: could not delete $failed; '
        'remaining data quarantined at ${parked ?? 'unknown'} '
        'instead of deleted',
      );
    }
    throw StateError(
      'database wipe incomplete: could not delete $failed and could '
      'not quarantine it; previous tenant data may still be live',
    );
  }
  return openDatabase();
}

/// SYNC-C1 quarantine, web edition: park the live database's bytes
/// under a quarantine name (verified), delete the live database,
/// open a fresh empty one, and return the parked name. Throws when
/// parking fails; the caller must then leave the database in place
/// (never fall through to deletion).
Future<String> quarantineAndReopenDatabase({required String label}) async {
  await closeDatabase();
  final baseName = quarantineDatabaseBaseName(label, DateTime.now());
  var parkedName = baseName;
  var suffix = 2;
  while (await storedDatabaseExists(parkedName)) {
    parkedName = '$baseName-${suffix++}';
  }

  final bytes = await exportStoredDatabase(liveDatabaseName);
  if (bytes != null && sqliteUserVersion(bytes) != null) {
    await _seedStoredDatabase(parkedName, bytes);
    await deleteStoredDatabase(liveDatabaseName);
  } else {
    // No database yet (nothing was ever written): park an empty
    // marker database so the caller still gets a truthful name.
    final connection = await openStoredDatabase(parkedName);
    final marker = AppDatabase(connection);
    try {
      await marker.customSelect('SELECT 1').get();
    } finally {
      await marker.close();
    }
  }

  await openDatabase();
  AppLogger().warning(
    'Local database quarantined on account switch: $parkedName',
  );
  return parkedName;
}

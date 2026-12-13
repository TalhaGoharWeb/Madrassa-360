/// Riverpod providers for the local Drift database.
///
/// The database file lives in the per-OS application-support directory,
/// inside a `Madrassa360` folder — on Windows that is
/// `%APPDATA%\Madrassa 360\Madrassa 360\Madrassa360\` (path_provider's
/// CompanyName\ProductName convention plus the app subfolder), never
/// under Program Files. The directory is created on
/// first open.
///
/// SEC-H12: the file holds the tenant's full synced dataset, so sign-out
/// (and account switch) must not merely close it — [wipeAndReopenDatabase]
/// deletes the file and re-creates a fresh empty database. The provider
/// below reads the module singleton (not a startup override) so the fresh
/// instance is picked up after `ref.invalidate(appDatabaseProvider)`.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/observability/app_logger.dart';
import 'app_database.dart';

AppDatabase? _instance;

/// Test override for the support directory, so unit tests can use a temp
/// dir instead of the real application-support directory (which needs
/// platform channels). Also read by [SecureWipe] so the wipe targets the
/// same directory the database was opened from in tests.
Directory? testSupportDirOverride;

/// The database file location, shared by [openDatabase] and any tooling.
Future<File> databaseFile() async {
  final supportDir =
      testSupportDirOverride ?? await getApplicationSupportDirectory();
  final dir = Directory(p.join(supportDir.path, 'Madrassa360'));
  await dir.create(recursive: true);
  return File(p.join(dir.path, 'madrassa360.db'));
}

/// Opens (and memoizes) the singleton [AppDatabase].
///
/// Call once at startup; [appDatabaseProvider] serves the memoized instance.
Future<AppDatabase> openDatabase() async {
  final existing = _instance;
  if (existing != null) return existing;
  final file = await databaseFile();
  final db = AppDatabase(NativeDatabase.createInBackground(file));
  _instance = db;
  return db;
}

/// The app's database. Reads the module singleton created by
/// [openDatabase]; in tests, override with
/// `AppDatabase(NativeDatabase.memory())`.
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

/// Closes the memoized database and forgets it, so a later [openDatabase]
/// re-opens cleanly. Call on soft restart and in tests between cases.
///
/// Note: anything watching [appDatabaseProvider] should be invalidated too —
/// call `ref.invalidate(appDatabaseProvider)` after this.
Future<void> closeDatabase() async {
  final db = _instance;
  _instance = null;
  await db?.close();
}

/// SEC-H12 — Secure tenant-data wipe for sign-out / account switch.
///
/// Closes the database, deletes the SQLite file **and** its WAL/SHM/journal
/// companions (which can hold un-checkpointed rows), then re-creates a fresh
/// empty database and memoizes it. Callers must `ref.invalidate(
/// appDatabaseProvider)` (and anything watching it, e.g. the sync engine)
/// so the fresh instance is used afterwards.
///
/// Never throws — a failed wipe is logged by the caller; the sign-out
/// itself must not be blocked by it.
Future<AppDatabase> wipeAndReopenDatabase() async {
  await closeDatabase();
  final file = await databaseFile();
  for (final suffix in <String>['', '-wal', '-shm', '-journal']) {
    try {
      final f = suffix.isEmpty ? file : File('${file.path}$suffix');
      if (await f.exists()) await f.delete();
    } catch (e) {
      AppLogger().warning('wipeAndReopenDatabase failed', error: e);
      // Best effort per companion file — keep trying the rest.
    }
  }
  final db = AppDatabase(NativeDatabase.createInBackground(file));
  _instance = db;
  return db;
}

/// SYNC-C1 — quarantine the local database on account switch.
///
/// When a different user signs in while the previous user's offline
/// work (sync queue / conflicts / pending uploads) is still unsynced,
/// deleting the database would destroy that work and blocking the
/// login would strand the new user. Instead the database file (with
/// its WAL/SHM/journal companions) is renamed into
/// `Madrassa360/backups/` — the folder a sign-out wipe never deletes
/// (WIN-H3) — and a fresh empty database is created and memoized.
/// The parked file keeps every row and can be restored by support /
/// a future restore UI; it is named
/// `madrassa360-quarantine-<label>-<timestamp>.db`.
///
/// [label] identifies the previous account (sanitized, truncated).
/// Throws when the rename fails; the caller must then leave the
/// database in place (never fall through to deletion). Callers must
/// `ref.invalidate(appDatabaseProvider)` afterwards, as with
/// [wipeAndReopenDatabase].
Future<File> quarantineAndReopenDatabase({required String label}) async {
  await closeDatabase();
  final file = await databaseFile();
  final backupsDir = Directory(p.join(p.dirname(file.path), 'backups'));
  await backupsDir.create(recursive: true);

  final safeLabel = label
      .replaceAll(RegExp(r'[^A-Za-z0-9-]'), '')
      .padRight(8, '0')
      .substring(0, 8);
  final t = DateTime.now().toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp = '${t.year}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  final parked = File(p.join(
    backupsDir.path,
    'madrassa360-quarantine-$safeLabel-$stamp.db',
  ));

  if (await file.exists()) {
    await file.rename(parked.path);
    for (final suffix in <String>['-wal', '-shm', '-journal']) {
      final companion = File('${file.path}$suffix');
      if (await companion.exists()) {
        await companion.rename('${parked.path}$suffix');
      }
    }
  } else {
    // No database file yet (nothing was ever written): park an empty
    // marker so the caller still gets a truthful path, and start fresh.
    await parked.create(recursive: true);
  }

  final db = AppDatabase(NativeDatabase.createInBackground(file));
  _instance = db;
  AppLogger().warning(
    'Local database quarantined on account switch: ${parked.path}',
  );
  return parked;
}

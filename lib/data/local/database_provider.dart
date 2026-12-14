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
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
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

/// Wave C — Drift schema evolution guard.
///
/// Before this, [openDatabase] handed the file straight to Drift: an
/// upgrade migration ran with NO pre-migration backup (a bad migration
/// = unrecoverable local data, incl. the unsynced queue), and a
/// downgrade (older app, newer DB — e.g. reinstalling an old APK) ran
/// `onUpgrade` with from > to and misread/damaged the file.
///
/// Now, before opening:
///   * read SQLite `user_version` from the file header (offset 60,
///     big-endian — no DB open needed, nothing is modified);
///   * version > supported → throw [DatabaseDowngradeException],
///     file untouched (honest error, no data loss);
///   * 0 < version < supported → copy the file (+ WAL/SHM/journal
///     companions) into `Madrassa360/backups/` as
///     `madrassa360-pre-migration-v<from>-to-v<to>-<stamp>.db`
///     (the folder sign-out wipe never deletes), keep the newest 3,
///     THEN open and let Drift migrate. If the copy fails, opening
///     is refused — migrating without a backup is the failure mode
///     being fixed;
///   * version 0 / no file / unreadable header → fresh install path,
///     unchanged (Drift onCreate / its own error surfaces).
class DatabaseDowngradeException implements Exception {
  DatabaseDowngradeException(this.fileVersion, this.supportedVersion);
  final int fileVersion;
  final int supportedVersion;
  @override
  String toString() =>
      'یہ ایپ پرانا ورژن ہے اور مقامی ڈیٹا نئے ورژن (v$fileVersion) کا ہے — '
      'ایپ اپ ڈیٹ کریں۔ آپ کا ڈیٹا تبدیل نہیں کیا گیا۔ '
      '(Local database schema v$fileVersion is newer than this app '
      'supports, v$supportedVersion. Update the app; no data was changed.)';
}

/// SQLite `user_version` from raw header bytes, or null when [bytes]
/// is not a SQLite file header. Pure; also used by the Wave F
/// quarantine restore to refuse non-database parked files.
int? sqliteUserVersion(List<int> bytes) {
  const magic = 'SQLite format 3';
  if (bytes.length < 64) return null;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[i] != magic.codeUnitAt(i)) return null;
  }
  final view = ByteData.sublistView(Uint8List.fromList(bytes));
  return view.getUint32(60); // big-endian per SQLite file format
}

enum DatabaseOpenAction { open, backupThenOpen, refuseDowngrade }

/// Pure open decision for a file at [fileVersion] (null = no file /
/// fresh) against [supportedVersion].
@visibleForTesting
DatabaseOpenAction decideDatabaseOpen(int? fileVersion, int supportedVersion) {
  if (fileVersion == null || fileVersion == 0) {
    return DatabaseOpenAction.open;
  }
  if (fileVersion > supportedVersion) {
    return DatabaseOpenAction.refuseDowngrade;
  }
  if (fileVersion < supportedVersion) {
    return DatabaseOpenAction.backupThenOpen;
  }
  return DatabaseOpenAction.open;
}

Future<int?> _readFileUserVersion(File file) async {
  try {
    if (!await file.exists()) return null;
    final raf = await file.open();
    try {
      return sqliteUserVersion(await raf.read(64));
    } finally {
      await raf.close();
    }
  } catch (e) {
    AppLogger().warning('database version pre-read failed', error: e);
    return null; // unreadable: let Drift surface its own error
  }
}

/// Copy [file] (+ companions) into `backups/` before a schema upgrade.
/// Throws on failure — the caller must not migrate without the copy.
Future<File> _backupBeforeMigration(File file, int fromVersion) async {
  final backupsDir = Directory(p.join(p.dirname(file.path), 'backups'));
  await backupsDir.create(recursive: true);
  final t = DateTime.now().toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp = '${t.year}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  final parked = File(p.join(
    backupsDir.path,
    'madrassa360-pre-migration-v$fromVersion-'
    'to-v${AppDatabase.currentSchemaVersion}-$stamp.db',
  ));
  await file.copy(parked.path);
  for (final suffix in const <String>['-wal', '-shm', '-journal']) {
    final companion = File('${file.path}$suffix');
    if (await companion.exists()) {
      await companion.copy('${parked.path}$suffix');
    }
  }
  // Verify the copy is whole before any migration touches the original.
  if (await parked.length() != await file.length()) {
    throw StateError('pre-migration backup copy is incomplete: '
        '${parked.path}');
  }
  AppLogger().warning(
    'Pre-migration database backup: ${parked.path} '
    '(v$fromVersion → v${AppDatabase.currentSchemaVersion})',
  );
  // Keep the newest 3 pre-migration backups (bounded disk).
  try {
    final olds = await backupsDir
        .list()
        .where((e) =>
            e is File &&
            p.basename(e.path).startsWith('madrassa360-pre-migration-') &&
            !e.path.endsWith('-wal') &&
            !e.path.endsWith('-shm') &&
            !e.path.endsWith('-journal'))
        .cast<File>()
        .toList();
    olds.sort((a, b) => b.path.compareTo(a.path)); // stamp sorts newest first
    for (final old in olds.skip(3)) {
      await old.delete();
      for (final suffix in const <String>['-wal', '-shm', '-journal']) {
        final c = File('${old.path}$suffix');
        if (await c.exists()) await c.delete();
      }
    }
  } catch (e) {
    AppLogger().warning('pre-migration backup prune failed', error: e);
  }
  return parked;
}

/// Run the Wave C guard for [file]; throws [DatabaseDowngradeException]
/// or a backup-failure [StateError] instead of opening unsafely.
Future<void> guardDatabaseOpen(File file) async {
  final version = await _readFileUserVersion(file);
  switch (decideDatabaseOpen(version, AppDatabase.currentSchemaVersion)) {
    case DatabaseOpenAction.open:
      return;
    case DatabaseOpenAction.refuseDowngrade:
      throw DatabaseDowngradeException(
          version!, AppDatabase.currentSchemaVersion);
    case DatabaseOpenAction.backupThenOpen:
      await _backupBeforeMigration(file, version!);
  }
}

/// Opens (and memoizes) the singleton [AppDatabase].
///
/// Call once at startup; [appDatabaseProvider] serves the memoized instance.
Future<AppDatabase> openDatabase() async {
  final existing = _instance;
  if (existing != null) return existing;
  final file = await databaseFile();
  await guardDatabaseOpen(file); // Wave C: backup / downgrade guard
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

/// WIN-H3 — delete [files] with retries, returning the paths that
/// still exist afterwards. On Windows a just-closed SQLite file can
/// stay locked briefly (antivirus / indexer / WAL checkpoint), so a
/// single delete attempt half-fails and the old code then re-opened
/// the SAME file and claimed the tenant data was wiped. Retrying a
/// few times clears the transient lock; anything still present is
/// reported, never silently claimed deleted. [deleteFile] is
/// injectable for tests. Also used by Wave F quarantine delete/restore.
Future<List<String>> deleteFilesWithRetry(
  List<File> files, {
  int attempts = 4,
  Duration delay = const Duration(milliseconds: 250),
  Future<void> Function(File file)? deleteFile,
}) async {
  final failed = <String>[];
  for (final file in files) {
    var gone = false;
    for (var attempt = 0; attempt < attempts && !gone; attempt++) {
      try {
        if (!await file.exists()) {
          gone = true;
          break;
        }
        await (deleteFile?.call(file) ?? file.delete());
        gone = !await file.exists();
      } catch (e) {
        AppLogger()
            .warning('tenant DB file delete failed: ${file.path}', error: e);
        gone = false;
      }
      if (!gone && attempt + 1 < attempts) await Future<void>.delayed(delay);
    }
    if (!gone) failed.add(file.path);
  }
  return failed;
}

/// SEC-H12 — Secure tenant-data wipe for sign-out / account switch.
///
/// Closes the database, deletes the SQLite file **and** its WAL/SHM/journal
/// companions (which can hold un-checkpointed rows), then re-creates a fresh
/// empty database and memoizes it. Callers must `ref.invalidate(
/// appDatabaseProvider)` (and anything watching it, e.g. the sync engine)
/// so the fresh instance is used afterwards.
///
/// WIN-H3 honesty: deletion is retried and VERIFIED. If the database
/// file (or a WAL/SHM/journal companion, which can hold rows) cannot
/// be deleted, it is renamed into `backups/` as a wipe-failed
/// quarantine so the previous tenant's data is at least out of the
/// live path, and a [StateError] is thrown either way — the caller
/// must never report "wiped" and must keep the last-user marker so
/// the next different-user login retries (quarantine path). The old
/// code re-opened the undeleted file and logged success.
Future<AppDatabase> wipeAndReopenDatabase() async {
  await closeDatabase();
  final file = await databaseFile();
  final targets = <File>[
    file,
    for (final suffix in const <String>['-wal', '-shm', '-journal'])
      File('${file.path}$suffix'),
  ];
  final failed = await deleteFilesWithRetry(targets);
  if (failed.isNotEmpty) {
    // Last resort: park whatever remains in backups/ (never deleted
    // by a wipe) so a fresh database can start without resurrecting
    // the previous tenant's rows in the live file.
    String? parked;
    try {
      final backupsDir = Directory(p.join(p.dirname(file.path), 'backups'));
      await backupsDir.create(recursive: true);
      final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
      final dest = p.join(backupsDir.path, 'madrassa360-wipe-failed-$stamp.db');
      if (await file.exists()) {
        await file.rename(dest);
        parked = dest;
      }
      for (final suffix in const <String>['-wal', '-shm', '-journal']) {
        final companion = File('${file.path}$suffix');
        if (await companion.exists()) {
          await companion.rename('$dest$suffix');
        }
      }
    } catch (e) {
      AppLogger().error(
        'wipeAndReopenDatabase: delete AND quarantine-rename failed; '
        'previous tenant database may still be live at ${file.path}',
        error: e,
      );
    }
    if (parked != null || !await file.exists()) {
      // Isolated, but NOT wiped — say so, then start fresh.
      final db = AppDatabase(NativeDatabase.createInBackground(file));
      _instance = db;
      throw StateError(
        'database wipe incomplete: could not delete $failed; '
        'remaining data quarantined at ${parked ?? 'companions only'} '
        'instead of deleted',
      );
    }
    throw StateError(
      'database wipe incomplete: could not delete $failed and could '
      'not quarantine it; previous tenant data may still be live',
    );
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
  // Wave F (audit N2): millisecond stamp + existence suffix so a second
  // quarantine can never rename OVER (orphan/destroy) the first parked
  // database — the old second-resolution name collided within one second.
  final stamp = '${t.year}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}'
      '-${t.millisecond.toString().padLeft(3, '0')}';
  var parked = File(p.join(
    backupsDir.path,
    'madrassa360-quarantine-$safeLabel-$stamp.db',
  ));
  var suffix = 2;
  while (await parked.exists()) {
    parked = File(p.join(
      backupsDir.path,
      'madrassa360-quarantine-$safeLabel-$stamp-${suffix++}.db',
    ));
  }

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

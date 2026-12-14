/// محفوظ صفائی
/// Secure tenant-data wipe (SEC-H12) — run on EXPLICIT sign-out and on
/// account switch, never on session expiry / cold start (SYNC-C1).
///
/// On shared school devices the next device user must not inherit the
/// previous tenant's data. But the local database is also where OFFLINE
/// work lives (sync queue, unresolved conflicts, pending uploads), and
/// wiping it because a token expired or the app cold-started without a
/// session silently destroys that work. The policy is therefore:
///
///   * Explicit logout (user tapped, guard dialog confirmed when
///     unsynced work exists) → [SecureWipe.wipeOnSignOut].
///   * Session expiry / cold-start-no-session / deactivated account →
///     NO wipe. Data stays for the next login of the SAME user
///     (`auth_last_user_id` is kept so the switch check below can run).
///   * A DIFFERENT user logs in → wipe only when nothing is unsynced;
///     with unsynced work the database file is QUARANTINED into the
///     backups folder ([SecureWipe.quarantineOnAccountSwitch]) and a
///     fresh database is started — the previous user's offline work is
///     preserved on disk, never silently deleted, and the new user is
///     not blocked from logging in.
///
/// A wipe removes, best-effort and never throwing:
///   1. the sync engine (stops all network sync),
///   2. the local Drift database file (+ WAL/SHM/journal) and re-creates
///      an empty one (quarantine: renames it into `backups/` instead),
///   3. the Flutter image cache + cached_network_image disk cache,
///   4. branding/report/upload caches under `Madrassa360/` — but NEVER
///      `Madrassa360/backups` or `Madrassa360/logs` (WIN-H3: a sign-out
///      must not delete the madrasa's local backups or its logs),
///   5. SharedPreferences except an allowlist of non-sensitive keys,
///   6. teacher-PIN hashes in secure storage (`teacher_pin:*`) —
///      they moved out of SharedPreferences in Wave D, so the wipe
///      must follow them or the next device user inherits them.
///
/// The Supabase session itself is revoked separately by `auth.signOut()`
/// (which clears the secure-storage session via [SecureAuthStorage]).
///
/// Wave F (audit N2): quarantined databases are no longer stranded.
/// Every quarantine is recorded in a registry (SharedPreferences,
/// allowlisted through wipes) AND the backups folder is scanned on
/// read, so files parked before the registry existed — or by a
/// wipe-failed rename — are adopted and shown too. The backup screen
/// lists them with an honest Urdu notice; restore is guarded (the
/// current database is parked first, unsynced work needs explicit
/// confirmation) and delete is explicit, because a parked file holds
/// plaintext data (incl. CNICs) exempt from the sign-out wipe until
/// the user restores or deletes it.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/local/app_database.dart';
import '../observability/app_logger.dart';
import '../sync/sync_providers.dart';

/// غیر ہم آہنگ کام — offline work that exists only on this device.
///
/// Counts span ALL tenants: the local database is one shared file with
/// tenant-scoped rows, and a wipe destroys every tenant's rows, so the
/// guard must count every tenant's unsynced work, not just the active
/// tenant's.
class UnsyncedWork {
  const UnsyncedWork({
    required this.queue,
    required this.conflicts,
    required this.uploads,
  });

  const UnsyncedWork.zero()
      : queue = 0,
        conflicts = 0,
        uploads = 0;

  /// sync_queue rows not yet accepted by the server
  /// (pending / in_progress / failed / dead_letter).
  final int queue;

  /// sync_conflicts rows still awaiting manual review (resolved = 0).
  final int conflicts;

  /// pending_uploads rows not yet uploaded (pending / uploading / failed).
  final int uploads;

  int get total => queue + conflicts + uploads;

  bool get isEmpty => total == 0;

  @override
  String toString() =>
      'UnsyncedWork(queue: $queue, conflicts: $conflicts, uploads: $uploads)';
}

/// Count unsynced work in [db]. Throws on a database error — callers
/// must treat "unknown" as "possibly unsynced" (fail safe, never wipe
/// on an unknown count).
Future<UnsyncedWork> countUnsyncedWork(AppDatabase db) async {
  Future<int> count(String sql) async {
    final rows = await db.customSelect(sql).get();
    if (rows.isEmpty) return 0;
    return (rows.first.data['n'] as num?)?.toInt() ?? 0;
  }

  final queue = await count(
    'SELECT COUNT(*) AS n FROM sync_queue '
    "WHERE sync_status IN ('pending','in_progress','failed','dead_letter')",
  );
  final conflicts = await count(
    'SELECT COUNT(*) AS n FROM sync_conflicts WHERE resolved = 0',
  );
  final uploads = await count(
    'SELECT COUNT(*) AS n FROM pending_uploads '
    "WHERE status IN ('pending','uploading','failed')",
  );
  return UnsyncedWork(queue: queue, conflicts: conflicts, uploads: uploads);
}

/// What to do with the previous user's local data when a different user
/// signs in. Pure decision — unit-tested.
enum AccountSwitchAction {
  /// Nothing unsynced: wipe as SEC-H12 always did.
  wipe,

  /// Unsynced work exists (or the count is unknown): park the database
  /// file in the backups folder and start fresh. Never destroy it.
  quarantine,
}

/// [work] is null when counting failed — unknown means quarantine.
AccountSwitchAction accountSwitchAction(UnsyncedWork? work) {
  if (work != null && work.isEmpty) return AccountSwitchAction.wipe;
  return AccountSwitchAction.quarantine;
}

/// Whether the explicit-logout guard must warn before wiping.
/// [work] null (count failed) warns: never wipe on an unknown count.
bool logoutNeedsUnsyncedWarning(UnsyncedWork? work) =>
    work == null || !work.isEmpty;

/// SYNC-C1 core rule: local data is wiped ONLY for an explicit,
/// user-confirmed logout. Session expiry, a cold start without a
/// session, and a deactivated account all keep the data so the same
/// user can log back in and sync.
bool shouldWipeOnSignedOut({required bool explicitLogout}) => explicitLogout;

/// WIN-H3 — honest result of a wipe. [complete] is false when any
/// step failed (locked file on Windows, undeletable cache, prefs
/// error): the caller must not claim the device is clean and must
/// keep the last-user marker so the next different-user login
/// retries via the quarantine path. [failures] names each step.
class WipeOutcome {
  const WipeOutcome({required this.complete, this.failures = const []});
  final bool complete;
  final List<String> failures;
  @override
  String toString() => 'WipeOutcome(complete: $complete, failures: $failures)';
}

class SecureWipe {
  SecureWipe._();

  /// SharedPreferences keys recording a quarantined database (previous
  /// user's unsynced work parked on account switch). They survive the
  /// wipe so the notice is not erased by the next explicit logout;
  /// they hold only a file path and a count, no tenant data.
  static const String quarantinePathKey = 'auth_quarantined_db_path';
  static const String quarantineCountKey = 'auth_quarantined_unsynced_count';

  /// Wave F (N2): JSON registry of ALL quarantined databases. The two
  /// legacy keys above held only the most recent quarantine — a second
  /// account switch overwrote them and orphaned the first parked file.
  /// The registry keeps every entry; the legacy keys are still read
  /// (adopted into the registry) because auth_provider writes them.
  static const String quarantineRegistryKey =
      'auth_quarantined_dbs_registry_v1';

  /// Non-sensitive preference keys that survive the wipe.
  /// Everything else in SharedPreferences is deleted (auth state, tenant
  /// choice, remembered e-mail, profile name, permission/delegation
  /// caches, and any legacy plaintext session key from pre-SEC-H11
  /// installs).
  static const Set<String> _prefsAllowlist = {
    'update_dismissed_version',
    quarantinePathKey,
    quarantineCountKey,
    quarantineRegistryKey,
  };

  /// Support-dir children a wipe must never delete (WIN-H3): the
  /// madrasa's local backups (incl. quarantined databases) and logs.
  static const Set<String> _preservedSupportChildren = {
    'backups',
    'logs',
  };

  /// Wipe all tenant data for an explicit, confirmed sign-out.
  /// Safe to call when already wiped; never throws. The returned
  /// [WipeOutcome] is the truth — check [WipeOutcome.complete]
  /// before telling anyone the device is clean (WIN-H3).
  static Future<WipeOutcome> wipeOnSignOut(Ref ref) async =>
      (await _wipe(ref)).outcome;

  /// Account-switch variant: the previous user's database (with its
  /// unsynced queue/conflicts/uploads) is renamed into
  /// `Madrassa360/backups/` instead of deleted, staged upload files are
  /// kept so the parked queue stays recoverable, and everything else is
  /// wiped exactly like [wipeOnSignOut]. Returns the quarantined file
  /// path, or null when the rename failed — in that case the database
  /// is left in place untouched (fail safe: data preserved, rows stay
  /// tenant-scoped) rather than destroyed. Never throws.
  static Future<String?> quarantineOnAccountSwitch(
    Ref ref, {
    required String previousUserId,
    int? unsyncedCount,
  }) async {
    final parked =
        (await _wipe(ref, quarantineLabel: previousUserId)).quarantinedPath;
    if (parked != null) {
      // Wave F (N2): register immediately so the parked database is
      // visible/restorable in the backup screen instead of stranded.
      // Registration failure must not fail the account switch — the
      // backups-folder scan in [listQuarantined] adopts the file.
      try {
        await registerQuarantine(QuarantinedDatabase(
          path: parked,
          previousUserId: previousUserId,
          unsyncedCount: unsyncedCount ?? -1,
          quarantinedAt: DateTime.now().toUtc(),
          reason: QuarantineReason.accountSwitch,
        ));
      } catch (e) {
        AppLogger().warning(
          '[Wipe] quarantine registry write failed; scan will adopt',
          error: e,
        );
      }
    }
    return parked;
  }

  static Future<({String? quarantinedPath, WipeOutcome outcome})> _wipe(
    Ref ref, {
    String? quarantineLabel,
  }) async {
    String? quarantinedPath;
    final failures = <String>[];

    // 1. Stop the sync engine first — no more network or DB writes.
    try {
      ref.invalidate(syncEngineProvider);
    } catch (e) {
      AppLogger().warning('[Wipe] sync engine invalidate failed', error: e);
    }

    // 2. Close and delete (or quarantine) the local database, then
    //    re-create an empty one.
    try {
      if (quarantineLabel != null) {
        final parked =
            await quarantineAndReopenDatabase(label: quarantineLabel);
        quarantinedPath = parked.path;
      } else {
        await wipeAndReopenDatabase();
      }
      ref.invalidate(appDatabaseProvider);
    } catch (e) {
      failures.add('database: $e');
      // Quarantine failure must never fall through to deletion: the
      // database file stays where it is and the new session proceeds
      // with tenant-scoped queries. A wipe failure is logged; the
      // sign-out itself is never blocked.
      AppLogger().warning(
        quarantineLabel != null
            ? '[Wipe] database quarantine failed — database left in place'
            : '[Wipe] database wipe failed',
        error: e,
      );
    }

    // 3. Image caches (memory + disk).
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (e) {
      AppLogger().warning('[Wipe] image cache clear failed', error: e);
    }
    try {
      await DefaultCacheManager().emptyCache();
    } catch (e) {
      AppLogger().warning('[Wipe] disk image cache clear failed', error: e);
    }

    // 4. Branding / report / upload caches under <support>/Madrassa360,
    //    child by child. Backups and logs are NEVER deleted (WIN-H3),
    //    and the freshly re-created database file is left alone (the
    //    old whole-dir delete unlinked the live DB on POSIX and failed
    //    on locked files on Windows). On quarantine the staged uploads
    //    stay too, so the parked queue's files remain recoverable.
    try {
      final supportDir =
          testSupportDirOverride ?? await getApplicationSupportDirectory();
      final dir = Directory(p.join(supportDir.path, 'Madrassa360'));
      if (await dir.exists()) {
        await for (final child in dir.list()) {
          final name = p.basename(child.path);
          if (_preservedSupportChildren.contains(name)) continue;
          if (name.startsWith('madrassa360.db')) continue;
          if (quarantineLabel != null && name == 'uploads') continue;
          // Retry: a locked file on Windows (WIN-H3) is often a
          // transient antivirus/indexer hold. Still failing after
          // retries is recorded — never claimed wiped.
          var deleted = false;
          for (var attempt = 0; attempt < 3 && !deleted; attempt++) {
            try {
              await child.delete(recursive: true);
              deleted = !await child.exists();
            } catch (e) {
              if (attempt == 2) {
                failures.add('support/$name: $e');
                AppLogger().warning(
                  '[Wipe] support child delete failed: $name',
                  error: e,
                );
              }
            }
            if (!deleted && attempt < 2) {
              await Future<void>.delayed(const Duration(milliseconds: 250));
            }
          }
          if (!deleted && !failures.any((f) => f.startsWith('support/$name'))) {
            failures.add('support/$name: still exists after retries');
          }
        }
      } else {
        await dir.create(recursive: true);
      }
    } catch (e) {
      failures.add('support-dir: $e');
      AppLogger().warning('[Wipe] support-dir clear failed', error: e);
    }

    // 5. SharedPreferences — everything except the allowlist.
    try {
      final prefs = await SharedPreferences.getInstance();
      final doomed = prefs.getKeys().where((k) => !_prefsAllowlist.contains(k));
      for (final key in doomed) {
        await prefs.remove(key);
      }
    } catch (e) {
      failures.add('preferences: $e');
      AppLogger().warning('[Wipe] preferences clear failed', error: e);
    }

    // 6. Teacher-PIN hashes (secure storage, Wave D). Only the
    // teacher_pin: prefix — the auth session key is signOut's job.
    try {
      const secure = FlutterSecureStorage();
      final all = await secure.readAll();
      for (final key in all.keys.where((k) => k.startsWith('teacher_pin:'))) {
        await secure.delete(key: key);
      }
    } catch (e) {
      failures.add('teacher-pin: $e');
      AppLogger().warning('[Wipe] teacher PIN clear failed', error: e);
    }

    final outcome = WipeOutcome(complete: failures.isEmpty, failures: failures);
    if (outcome.complete) {
      AppLogger().info(
        quarantineLabel != null
            ? '[Wipe] account switch: previous database quarantined at '
                '$quarantinedPath'
            : '[Wipe] tenant data wiped on sign-out',
      );
    } else {
      // WIN-H3: never log/claim a clean wipe that did not happen.
      AppLogger().error(
        '[Wipe] INCOMPLETE wipe (${failures.length} failure(s)): '
        '${failures.join('; ')}',
      );
    }
    return (quarantinedPath: quarantinedPath, outcome: outcome);
  }

  /// `<support>/Madrassa360/backups` — where quarantines live.
  static Future<Directory> _backupsDir() async {
    final supportDir =
        testSupportDirOverride ?? await getApplicationSupportDirectory();
    return Directory(p.join(supportDir.path, 'Madrassa360', 'backups'));
  }

  static Future<List<QuarantinedDatabase>> _readRegistry(
      SharedPreferences prefs) async {
    final raw = prefs.getString(SecureWipe.quarantineRegistryKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .map(QuarantinedDatabase.fromJson)
          .whereType<QuarantinedDatabase>()
          .toList();
    } catch (e) {
      AppLogger().warning('[Wipe] quarantine registry unreadable', error: e);
      return [];
    }
  }

  static Future<void> _writeRegistry(
      SharedPreferences prefs, List<QuarantinedDatabase> entries) async {
    await prefs.setString(
      SecureWipe.quarantineRegistryKey,
      jsonEncode(entries.map((e) => e.toJson()).toList()),
    );
  }

  /// Add (or refresh) one entry. A second quarantine never evicts the
  /// first — entries are keyed by path, all of them kept (N2).
  static Future<void> registerQuarantine(QuarantinedDatabase entry) async {
    final prefs = await SharedPreferences.getInstance();
    final entries = await _readRegistry(prefs);
    entries.removeWhere((e) => e.path == entry.path);
    entries.add(entry);
    await _writeRegistry(prefs, entries);
  }

  /// Every quarantined database on this device, newest first.
  ///
  /// Registry ∪ legacy single keys ∪ a scan of the backups folder for
  /// `madrassa360-quarantine-*.db` / `madrassa360-wipe-failed-*.db`:
  /// files parked before the registry existed (the stranded ones from
  /// audit N2) and wipe-failed renames are adopted, so the notice is
  /// truthful even when registration never ran. Entries whose file is
  /// gone are pruned. The merged registry is persisted.
  static Future<List<QuarantinedDatabase>> listQuarantined() async {
    final prefs = await SharedPreferences.getInstance();
    final byPath = <String, QuarantinedDatabase>{
      for (final e in await _readRegistry(prefs)) e.path: e,
    };

    // Legacy keys (auth_provider still writes them): adopt, and let
    // their count fill an entry registered before the count was known.
    final legacyPath = prefs.getString(SecureWipe.quarantinePathKey);
    final legacyCount = prefs.getInt(SecureWipe.quarantineCountKey) ?? -1;
    if (legacyPath != null && legacyPath.isNotEmpty) {
      final existing = byPath[legacyPath];
      if (existing == null) {
        byPath[legacyPath] = QuarantinedDatabase(
          path: legacyPath,
          unsyncedCount: legacyCount,
          quarantinedAt: await _fileTime(legacyPath),
          reason: QuarantineReason.accountSwitch,
        );
      } else if (existing.unsyncedCount < 0 && legacyCount >= 0) {
        byPath[legacyPath] = existing.copyWith(unsyncedCount: legacyCount);
      }
    }

    // Scan adoption: stranded / wipe-failed files with no registry row.
    try {
      final dir = await _backupsDir();
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          final isQuarantine = name.startsWith('madrassa360-quarantine-') &&
              name.endsWith('.db');
          final isWipeFailed = name.startsWith('madrassa360-wipe-failed-') &&
              name.endsWith('.db');
          if (!isQuarantine && !isWipeFailed) continue;
          byPath.putIfAbsent(
            entity.path,
            () => QuarantinedDatabase(
              path: entity.path,
              quarantinedAt: entity.statSync().modified.toUtc(),
              reason: isWipeFailed
                  ? QuarantineReason.wipeFailed
                  : QuarantineReason.accountSwitch,
            ),
          );
        }
      }
    } catch (e) {
      AppLogger().warning('[Wipe] quarantine scan failed', error: e);
    }

    // Prune entries whose file no longer exists (deleted elsewhere).
    final alive = <QuarantinedDatabase>[];
    for (final entry in byPath.values) {
      if (await File(entry.path).exists()) alive.add(entry);
    }
    alive.sort((a, b) => b.quarantinedAt.compareTo(a.quarantinedAt));
    await _writeRegistry(prefs, alive);
    return alive;
  }

  static Future<DateTime> _fileTime(String path) async {
    try {
      return (await File(path).stat()).modified.toUtc();
    } catch (_) {
      return DateTime.now().toUtc();
    }
  }

  static Future<void> _unregister(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final entries = await _readRegistry(prefs)
      ..removeWhere((e) => e.path == path);
    await _writeRegistry(prefs, entries);
    if (prefs.getString(SecureWipe.quarantinePathKey) == path) {
      await prefs.remove(SecureWipe.quarantinePathKey);
      await prefs.remove(SecureWipe.quarantineCountKey);
    }
  }

  /// Explicitly delete a quarantined database (file + WAL/SHM/journal
  /// companions + registry entry). This is the ONLY way the plaintext
  /// parked data leaves the device besides restore — the UI must warn
  /// that unsynced work in it is destroyed forever. Returns true only
  /// when the file is verified gone.
  static Future<bool> deleteQuarantined(QuarantinedDatabase entry) async {
    final targets = <File>[
      File(entry.path),
      for (final suffix in const ['-wal', '-shm', '-journal'])
        File('${entry.path}$suffix'),
    ];
    final failed = await deleteFilesWithRetry(targets);
    if (failed.isNotEmpty) {
      AppLogger().error(
        '[Wipe] quarantine delete incomplete: $failed still exist',
      );
      return false;
    }
    await _unregister(entry.path);
    AppLogger().warning('[Wipe] quarantined database deleted: ${entry.path}');
    return true;
  }

  /// Guarded restore of a quarantined database as the live database.
  ///
  /// Safety contract (never silently lose data):
  ///   * If the CURRENT database has unsynced work (or the count is
  ///     unknown) and [confirmedOverUnsynced] is false, refuses and
  ///     changes nothing — the UI warns like the logout guard.
  ///   * The current database is ALWAYS parked first as a registered
  ///     quarantine (`preRestore`), even when confirmed/empty, so the
  ///     restore is reversible from the same list.
  ///   * The parked file must be a real SQLite database whose schema
  ///     this app can open (downgrade refused by [guardDatabaseOpen];
  ///     older schema gets its pre-migration backup there).
  ///   * On any failure after parking, the parked current database is
  ///     put back live; if even that fails, it stays registered in
  ///     the list for manual restore.
  ///   * On success the restored quarantine file is deleted (its data
  ///     is live now; a second plaintext copy must not linger) and its
  ///     registry entry removed. Caller should ask for an app restart,
  ///     like backup restore: providers are invalidated here, but
  ///     already-built screens may hold the old connection.
  static Future<QuarantineRestoreOutcome> restoreQuarantined(
    QuarantinedDatabase entry, {
    required AppDatabase currentDatabase,

    /// Invalidate/stop the sync engine before files move (the UI's
    /// WidgetRef and a provider Ref are not interchangeable types,
    /// so the caller passes these two invalidations as callbacks).
    required void Function() stopSync,
    required void Function() invalidateDatabase,
    bool confirmedOverUnsynced = false,
  }) async {
    final parkedFile = File(entry.path);
    if (!await parkedFile.exists()) {
      return const QuarantineRestoreOutcome(
        status: QuarantineRestoreStatus.failed,
        failure: 'file_not_found',
      );
    }
    // Real SQLite file? (An empty marker parked when no DB existed
    // yet must not replace a live database.)
    try {
      final raf = await parkedFile.open();
      final header = await raf.read(64);
      await raf.close();
      if (sqliteUserVersion(header) == null) {
        return const QuarantineRestoreOutcome(
          status: QuarantineRestoreStatus.failed,
          failure: 'not_a_sqlite_file',
        );
      }
    } catch (e) {
      AppLogger().warning('[Wipe] quarantine header read failed', error: e);
      return const QuarantineRestoreOutcome(
        status: QuarantineRestoreStatus.failed,
        failure: 'open_failed',
      );
    }

    // Guard: never overwrite current unsynced work silently.
    UnsyncedWork? current;
    try {
      current = await countUnsyncedWork(currentDatabase);
    } catch (e) {
      AppLogger().warning(
        '[Wipe] current unsynced count failed before restore',
        error: e,
      );
    }
    if (logoutNeedsUnsyncedWarning(current) && !confirmedOverUnsynced) {
      return QuarantineRestoreOutcome(
        status: QuarantineRestoreStatus.refusedUnsynced,
        currentUnsynced: current,
      );
    }

    // Stop sync, then park the current database (registered) before
    // touching the live path.
    try {
      stopSync();
    } catch (e) {
      AppLogger().warning('[Wipe] sync invalidate failed', error: e);
    }
    final File parkedCurrent;
    try {
      parkedCurrent = await quarantineAndReopenDatabase(label: 'pre-restore');
      await registerQuarantine(QuarantinedDatabase(
        path: parkedCurrent.path,
        unsyncedCount: current?.total ?? -1,
        quarantinedAt: DateTime.now().toUtc(),
        reason: QuarantineReason.preRestore,
      ));
    } catch (e) {
      AppLogger()
          .error('[Wipe] parking current DB before restore failed', error: e);
      return const QuarantineRestoreOutcome(
        status: QuarantineRestoreStatus.failed,
        failure: 'park_current_failed',
      );
    }

    final live = await databaseFile();
    try {
      await closeDatabase(); // close the fresh empty DB just created
      await _replaceLiveDatabase(live, parkedFile);
      final fresh = await openDatabase(); // schema guard + migration
      final check = await fresh.customSelect('PRAGMA integrity_check').get();
      final ok = check.isNotEmpty &&
          '${check.first.data.values.first}'.toLowerCase() == 'ok';
      if (!ok) throw StateError('integrity_check failed after restore');
    } catch (e) {
      AppLogger()
          .error('[Wipe] quarantine restore failed; rolling back', error: e);
      // Roll back: put the parked current database back live.
      try {
        await closeDatabase();
        await _replaceLiveDatabase(live, parkedCurrent);
        await openDatabase();
        await _unregister(parkedCurrent.path);
        await deleteFilesWithRetry([
          parkedCurrent,
          for (final s in const ['-wal', '-shm', '-journal'])
            File('${parkedCurrent.path}$s'),
        ]);
      } catch (rollbackErr) {
        AppLogger().error(
          '[Wipe] restore rollback failed; current data parked at '
          '${parkedCurrent.path} (registered, restorable)',
          error: rollbackErr,
        );
      }
      invalidateDatabase();
      return QuarantineRestoreOutcome(
        status: QuarantineRestoreStatus.failed,
        parkedCurrentPath: parkedCurrent.path,
        failure: e is DatabaseDowngradeException
            ? 'schema_newer_than_app'
            : 'restore_failed',
      );
    }

    // Success: data is live; remove the parked copy + registry entry.
    await deleteFilesWithRetry([
      parkedFile,
      for (final s in const ['-wal', '-shm', '-journal'])
        File('${entry.path}$s'),
    ]);
    await _unregister(entry.path);
    invalidateDatabase();
    AppLogger().warning(
      '[Wipe] quarantined database restored: ${entry.path}; '
      'previous live database parked at ${parkedCurrent.path}',
    );
    return QuarantineRestoreOutcome(
      status: QuarantineRestoreStatus.restored,
      parkedCurrentPath: parkedCurrent.path,
    );
  }

  /// Replace the live database file with [source] (+ its WAL/journal
  /// companions, which can hold un-checkpointed rows; the SHM index
  /// is rebuilt by SQLite and must not be copied stale). The live
  /// connection must already be closed.
  static Future<void> _replaceLiveDatabase(File live, File source) async {
    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final target = File('${live.path}$suffix');
      if (await target.exists()) await target.delete();
    }
    await source.copy(live.path);
    for (final suffix in const ['-wal', '-journal']) {
      final companion = File('${source.path}$suffix');
      if (await companion.exists()) {
        await companion.copy('${live.path}$suffix');
      }
    }
  }
}

// ── Wave F (audit N2): quarantine registry, notice, restore, delete ──

/// Why a database file was parked in `Madrassa360/backups/`.
enum QuarantineReason {
  /// Different user signed in with unsynced work (SYNC-C1).
  accountSwitch,

  /// Sign-out wipe could not delete the file; it was renamed aside
  /// instead of claimed wiped (WIN-H3).
  wipeFailed,

  /// Current database parked automatically before a quarantine
  /// restore, so the restore can never silently destroy it.
  preRestore,

  /// Adopted from the backups folder with no recorded reason.
  unknown,
}

/// One quarantined (parked) database file. Holds only a path, the
/// previous account id, a count and a date — the tenant data itself
/// is inside the parked file, which is plaintext (incl. CNICs) and
/// exempt from the sign-out wipe until restored or deleted.
class QuarantinedDatabase {
  const QuarantinedDatabase({
    required this.path,
    required this.quarantinedAt,
    this.previousUserId,
    this.unsyncedCount = -1,
    this.reason = QuarantineReason.unknown,
  });

  final String path;
  final String? previousUserId;

  /// Unsynced rows at quarantine time; -1 = unknown (adopted file or
  /// the count itself failed). Never shown as a real number when -1.
  final int unsyncedCount;
  final DateTime quarantinedAt;
  final QuarantineReason reason;

  String get fileName => p.basename(path);

  /// Whole days parked, for the age warning (plaintext retention).
  int ageDays(DateTime now) => now.difference(quarantinedAt).inDays;

  QuarantinedDatabase copyWith({int? unsyncedCount}) => QuarantinedDatabase(
        path: path,
        quarantinedAt: quarantinedAt,
        previousUserId: previousUserId,
        unsyncedCount: unsyncedCount ?? this.unsyncedCount,
        reason: reason,
      );

  Map<String, Object?> toJson() => {
        'path': path,
        'previousUserId': previousUserId,
        'unsyncedCount': unsyncedCount,
        'quarantinedAt': quarantinedAt.toUtc().toIso8601String(),
        'reason': reason.name,
      };

  static QuarantinedDatabase? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    final at = DateTime.tryParse('${raw['quarantinedAt']}');
    if (path is! String || path.isEmpty || at == null) return null;
    return QuarantinedDatabase(
      path: path,
      previousUserId: raw['previousUserId'] as String?,
      unsyncedCount: (raw['unsyncedCount'] as num?)?.toInt() ?? -1,
      quarantinedAt: at,
      reason: QuarantineReason.values.firstWhere(
        (r) => r.name == raw['reason'],
        orElse: () => QuarantineReason.unknown,
      ),
    );
  }
}

/// Result of a guarded quarantine restore. [parkedCurrentPath] is the
/// previous live database, parked before the restore — it is itself a
/// registered quarantine, so nothing is silently lost either way.
enum QuarantineRestoreStatus { restored, refusedUnsynced, failed }

class QuarantineRestoreOutcome {
  const QuarantineRestoreOutcome({
    required this.status,
    this.parkedCurrentPath,
    this.currentUnsynced,
    this.failure,
  });

  final QuarantineRestoreStatus status;
  final String? parkedCurrentPath;

  /// Current unsynced count when [status] is refusedUnsynced
  /// (null = the count itself failed; unknown refuses too).
  final UnsyncedWork? currentUnsynced;

  /// Machine-readable failure code for logs; UI maps it to Urdu.
  final String? failure;
}

/// Quarantined databases on this device (newest first) — drives the
/// backup-screen section and the profile notice. Invalidate after
/// restore/delete.
final quarantinedDatabasesProvider = FutureProvider<List<QuarantinedDatabase>>(
  (ref) => SecureWipe.listQuarantined(),
);

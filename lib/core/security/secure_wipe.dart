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

  /// Non-sensitive preference keys that survive the wipe.
  /// Everything else in SharedPreferences is deleted (auth state, tenant
  /// choice, remembered e-mail, profile name, permission/delegation
  /// caches, and any legacy plaintext session key from pre-SEC-H11
  /// installs).
  static const Set<String> _prefsAllowlist = {
    'update_dismissed_version',
    quarantinePathKey,
    quarantineCountKey,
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
  }) async =>
      (await _wipe(ref, quarantineLabel: previousUserId)).quarantinedPath;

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
}

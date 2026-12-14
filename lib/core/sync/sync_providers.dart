/// ─────────────────────────────────────────────────────────────
/// Phase 5 sync wiring — providers that glue the SyncEngine into the app.
///
/// NOTE: no Flutter toolchain is available in this environment, so this
/// file is written carefully but UNCOMPILED. Delimiter balance was checked
/// by script; treat as needing `flutter analyze` before merge.
///
/// Database ownership: [appDatabaseProvider] comes from the sibling's
/// `lib/data/local/database_provider.dart` (worker 2) — `openDatabase()`
/// creates it and `main()` overrides the provider at startup. This file
/// only consumes it.

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/database_provider.dart'; // sibling (worker 2): appDatabaseProvider
import '../../core/services/tenant_context.dart'; // real TenantContext API: currentTenantIdProvider (String?, null when logged out)
import '../observability/app_logger.dart';
import 'sync_engine.dart';

/// Re-exported so repository providers can `import 'sync_providers.dart'`
/// and reach both the database and the sync wiring from one place.
export '../../data/local/database_provider.dart';

/// Wave G (NEW-H2): Urdu badge copy for a converging pull backlog.
export 'sync_engine.dart' show pullBacklogUrdu;

// ─────────────────────────────────────────────
// Engine lifecycle (recreated on tenant switch)
// ─────────────────────────────────────────────

/// One [SyncEngine] per active tenant. Watching `currentTenantIdProvider`
/// (the real TenantContext API — a Riverpod provider) means the engine is
/// automatically disposed and recreated on tenant switch, so push/pull
/// and conflict review can never touch the wrong tenant's data.
///
/// Null when logged out / no tenant yet — repositories treat a null engine
/// as "enqueue locally, sync later".
final syncEngineProvider = Provider<SyncEngine?>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  final engine = SyncEngine(db: db, tenantId: tenantId);
  engine.start();
  ref.onDispose(engine.dispose);
  return engine;
});

// ─────────────────────────────────────────────
// UI status providers
// ─────────────────────────────────────────────

/// Number of actionable queue rows for the active tenant: pending (incl.
/// failed with a future retry) + in_progress + dead_letter. Dead letters
/// are included deliberately so permanently failed rows surface in the UI
/// badge instead of disappearing silently.
final pendingSyncCountProvider = StreamProvider<int>((ref) async* {
  final db = ref.watch(appDatabaseProvider);
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    yield 0;
    return;
  }

  Future<int> count() async {
    final rows = await db.customSelect(
      'SELECT COUNT(*) AS n FROM sync_queue WHERE tenant_id = ? '
      "AND sync_status IN ('pending','in_progress','failed',"
      "'dead_letter')",
      variables: [Variable.withString(tenantId)],
    ).get();
    var n = rows.isEmpty ? 0 : ((rows.first.data['n'] as num?)?.toInt() ?? 0);
    // SYNC-H4: quarantined pull rows (one bad server row skipped so
    // the entity could keep pulling) count too — a skipped row must
    // surface in the badge, never disappear silently. The table is
    // created lazily by the pull path; absent = zero.
    try {
      final q = await db.customSelect(
        'SELECT COUNT(*) AS n FROM sync_pull_quarantine '
        'WHERE tenant_id = ?',
        variables: [Variable.withString(tenantId)],
      ).get();
      if (q.isNotEmpty) n += (q.first.data['n'] as num?)?.toInt() ?? 0;
    } catch (e) {
      // Table not created yet — no quarantined rows.
      AppLogger().debug('sync quarantine count unavailable: $e');
    }
    return n;
  }

  // Refresh whenever the engine reports a local change or a cycle ends.
  final engine = ref.watch(syncEngineProvider);
  yield await count();
  final sub = engine?.events.listen((_) async {
    try {
      ref.state = AsyncData(await count());
    } catch (e) {
      AppLogger().warning(
        'pendingSyncCountProvider failed',
        error: e,
      ); /* provider already disposed */
    }
  });
  ref.onDispose(() {
    sub?.cancel();
  });
});

/// Unresolved sync conflicts for the active tenant (manual review queue).
/// The sibling's `sync_conflicts` table uses `resolved` INT 0/1 (no status
/// column); conflict id is the integer PK.
final syncConflictsProvider = StreamProvider<List<SyncConflict>>((ref) async* {
  final db = ref.watch(appDatabaseProvider);
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    yield const [];
    return;
  }

  Future<List<SyncConflict>> load() async {
    final rows = await db.customSelect(
      'SELECT * FROM sync_conflicts WHERE tenant_id = ? '
      'AND resolved = 0 ORDER BY created_at DESC',
      variables: [Variable.withString(tenantId)],
    ).get();
    return rows.map((r) => SyncConflict.fromRow(r.data)).toList();
  }

  final engine = ref.watch(syncEngineProvider);
  yield await load();
  final sub = engine?.events.listen((_) async {
    try {
      ref.state = AsyncData(await load());
    } catch (e) {
      AppLogger().warning(
        'syncConflictsProvider failed',
        error: e,
      ); /* provider already disposed */
    }
  });
  ref.onDispose(() {
    sub?.cancel();
  });
});

/// When the last successful full sync (push + pull) finished. Emits null
/// until the first completed cycle — suitable for a "Last synced: …"
/// line in a status bar / settings screen.
final lastSyncAtProvider = StreamProvider<DateTime?>((ref) {
  final engine = ref.watch(syncEngineProvider);
  final controller = StreamController<DateTime?>();

  controller.add(engine?.lastSyncValue);
  final sub = engine?.lastSyncAt.listen(
    controller.add,
    onError: controller.addError,
  );
  ref.onDispose(() {
    sub?.cancel();
    controller.close();
  });
  return controller.stream;
});

/// Dead-letter queue rows for the active tenant (d7) — ops that exhausted
/// retries or were parked by conflict handling. Unlike conflicts, these
/// have no review record; the user retries or discards them explicitly
/// from the dead-letter tab. Never auto-purged.
final syncDeadLettersProvider = StreamProvider<List<DeadLetter>>((ref) async* {
  final engine = ref.watch(syncEngineProvider);
  if (engine == null) {
    yield const [];
    return;
  }

  Future<List<DeadLetter>> load() => engine.deadLetters();

  yield await load();
  final sub = engine.events.listen((_) async {
    try {
      ref.state = AsyncData(await load());
    } catch (e) {
      AppLogger().warning(
        'syncDeadLettersProvider failed',
        error: e,
      ); /* provider already disposed */
    }
  });
  ref.onDispose(() {
    sub.cancel();
  });
});

/// d6: true while the sync queue is paused because the server rejected a
/// call with 401/403. The UI should prompt re-login (and call
/// `engine.clearAuthPaused()` after) instead of showing a retry spinner.
final syncAuthRequiredProvider = StreamProvider<bool>((ref) async* {
  final engine = ref.watch(syncEngineProvider);
  yield engine?.authPaused ?? false;
  final sub = engine?.events.listen((event) {
    try {
      if (event == SyncEvent.authExpired) {
        ref.state = const AsyncData(true);
      } else if (event == SyncEvent.authResumed) {
        // REG-P1-004: clearAuthPaused() after re-auth hides the banner.
        ref.state = const AsyncData(false);
      }
    } catch (e) {
      AppLogger().warning(
        'syncAuthRequiredProvider failed',
        error: e,
      ); /* provider already disposed */
    }
  });
  ref.onDispose(() {
    sub?.cancel();
  });
});

/// REG-P2-035: true while push is paused because the server answered
/// 404/PGRST202 for `sync_apply_idempotent` — migration 050 is not
/// applied. The UI should show a maintenance message ("server update
/// required — sync will resume after the update") and call
/// `engine.clearServerOutdated()` after the migration is applied, instead
/// of showing a retry spinner. Mirrors [syncAuthRequiredProvider]
/// (same shape, same stale-true-until-resubscribe behaviour).
final syncServerOutdatedProvider = StreamProvider<bool>((ref) async* {
  final engine = ref.watch(syncEngineProvider);
  yield engine?.serverOutdated ?? false;
  final sub = engine?.events.listen((event) {
    try {
      if (event == SyncEvent.serverOutdated) {
        ref.state = const AsyncData(true);
      } else if (event == SyncEvent.serverReady) {
        // REG-P2-035: clearServerOutdated() after migration 050 hides the
        // maintenance banner.
        ref.state = const AsyncData(false);
      }
    } catch (e) {
      AppLogger().warning(
        'syncServerOutdatedProvider failed',
        error: e,
      ); /* provider already disposed */
    }
  });
  ref.onDispose(() {
    sub?.cancel();
  });
});

/// Shell badge state (phase 7): real connectivity + real queue + real
/// last-sync time. The badge never invents a state — every field comes
/// from the engine or the local queue.
class SyncStatus {
  const SyncStatus({
    required this.isOnline,
    required this.pendingCount,
    required this.lastSyncAt,
    this.pullBacklog = false,
  });

  /// True when the engine believes the device is online. Null (unknown)
  /// is reported as online so the badge never flashes "offline" before
  /// the engine's seed check completes.
  final bool isOnline;

  /// Actionable queue rows ([pendingSyncCountProvider]).
  final int pendingCount;

  /// Last completed sync, or null when no sync has finished yet.
  final DateTime? lastSyncAt;

  /// Wave G (NEW-H2): a capped pull still has backlog converging
  /// (first sync on a new device). The badge shows "still
  /// arriving" instead of claiming fully synced.
  final bool pullBacklog;
}

/// Connectivity from the engine's public stream (phase 7). Yields the
/// last known value first, then live changes. True when there is no
/// engine (logged out — the shell is not shown then, so the value is
/// never displayed).
final isOnlineProvider = StreamProvider<bool>((ref) async* {
  final engine = ref.watch(syncEngineProvider);
  if (engine == null) {
    yield true;
    return;
  }
  yield engine.isOnlineValue ?? true;
  yield* engine.isOnlineStream;
});

/// Combined badge state for [_SyncStatusButton]: connectivity +
/// pending queue rows + last completed sync.
bool _pullBacklogOrFalse(Ref ref) {
  try {
    return ref.watch(syncEngineProvider)?.pullBacklogPending ?? false;
  } on StateError {
    return false;
  }
}

final syncStatusProvider = Provider<SyncStatus>((ref) {
  final isOnline = ref.watch(isOnlineProvider).valueOrNull ?? true;
  final pendingCount = ref.watch(pendingSyncCountProvider).valueOrNull ?? 0;
  final lastSyncAt = ref.watch(lastSyncAtProvider).valueOrNull;
  return SyncStatus(
    isOnline: isOnline,
    pendingCount: pendingCount,
    lastSyncAt: lastSyncAt,
    // Read at rebuild time: pendingSyncCountProvider re-emits on
    // every engine event (incl. pullCompleted, after the backlog
    // flag is set), which rebuilds this provider with fresh state.
    // Fail-soft: the badge must render before the database is
    // opened (splash/test harness) — syncEngineProvider reads
    // appDatabaseProvider, which throws until openDatabase().
    pullBacklog: _pullBacklogOrFalse(ref),
  );
});

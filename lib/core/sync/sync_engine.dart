/// ─────────────────────────────────────────────────────────────
/// Sync Engine — offline-first push/pull with optimistic concurrency
/// (Phase 5 of the Madrassa-360 multi-tenant SaaS transformation).
///
/// Responsibilities:
///   * PUSH: claim this tenant's [sync_queue] rows (FIFO per entity),
///     apply each through the server `sync_apply` RPC, mark done/failed
///     transactionally, exponential backoff (5s ×2, 5 retries → dead_letter).
///   * PULL: per entity, read the watermark from [sync_state], fetch
///     `server_version > watermark` pages (+ a tombstone pass for
///     `deleted_at`), upsert locally, advance the watermark.
///   * CONFLICTS (mission §23 + 016_sync.sql):
///       - the RPC returns `{ok:false, reason, server_revision, server_row,
///         financial}`; the server's `financial` flag is authoritative.
///       - normal entities: revision decides a conflict exists; auto-rebase
///         (full-row overwrite) only when the local edit provably postdates
///         the server edit on the SERVER clock (084 `server_time` corrects
///         device-clock skew — Wave C). Otherwise park for review.
///         If the retry still conflicts, park it in [sync_conflicts].
///       - FINANCIAL entities: on ANY conflict, write a [sync_conflicts]
///         row and NEVER overwrite server data. The local row is left
///         untouched (dirty-flagged for review via the conflict record);
///         the queue row is parked as `dead_letter` so push never retries
///         it automatically.
///
/// Multi-tenancy: one engine instance per ACTIVE tenant. The engine is
/// created by [syncEngineProvider], which watches `currentTenantIdProvider`
/// and therefore recreates (disposing the old engine) on tenant switch.
/// Every queue row, local row and conflict row carries `tenant_id`, and
/// the engine only ever touches rows for its own [tenantId].
///
/// Crash safety:
///   * A queue row is marked `done` only inside the SAME Drift transaction
///     as the local `server_revision` bookkeeping update.
///   * Claiming sets `sync_status='in_progress'` with a 2-minute lease in
///     `next_retry_at`; on [start], stale `in_progress` rows whose lease
///     expired are reclaimed to `pending` (survives process death mid-push).
///   * Pull never clobbers unpushed local work: rows with a non-`done`
///     queue entry or an unresolved conflict are skipped on pull (they
///     converge via push / review).
///
/// REAL CONTRACTS (verified against the siblings' landed files — the task
/// brief's preliminary description differed, this is authoritative):
///   * `lib/data/local/app_database.dart` — Drift `AppDatabase`. Entity
///     tables are ENVELOPES: `id, tenant_id, indexed cols, revision,
///     server_revision, updated_at, deleted_at, data` where `data` is the
///     full row as JSON and all timestamps are INTEGER epoch millis.
///     `revision` = local mutation counter; `server_revision` = last known
///     server `revision` (the optimistic-concurrency base).
///   * `sync_queue`: operation_id PK, tenant_id, entity, entity_id,
///     operation CHECK IN ('create','update','delete'), payload_json,
///     base_revision, created_at INT ms, sync_status, retry_count,
///     last_error NULLABLE, next_retry_at INT ms NULLABLE.
///   * `sync_conflicts`: id INTEGER PK autoincrement, tenant_id, entity,
///     entity_id, local_payload_json, server_payload_json,
///     server_revision, created_at INT ms, resolved INT 0/1. There are NO
///     operation/reason/resolution columns — those are encoded as `_op`,
///     `_reason`, `_financial`, `_resolution`, `_resolved_at` keys inside
///     `local_payload_json` (stripped before any retry payload).
///   * `sync_state` (table `sync_state`): PK(entity, tenant_id),
///     last_server_version, last_pull_at.
///   * `supabase/migrations/016_sync.sql` — `sync_apply(p_entity,
///     p_entity_id, p_base_revision, p_payload, p_op)` with
///     p_op IN ('insert','update','delete'). NOTE the queue stores
///     'create' but the RPC wants 'insert' — the engine maps it at call
///     time. `p_base_revision` is compared against the server row's
///     `revision`; success returns `{ok:true, new_revision}`; conflicts
///     return `{ok:false, reason, server_revision, server_row, financial}`
///     with reason IN ('conflict','already_exists','deleted','not_found').
///   * Pull watermark = server `server_version` (BIGINT sequence); base
///     revision = server `revision` (INT optimistic counter). They are
///     different columns — do not mix them.
///
/// App-resume hook: [notifyAppResumed] is the hook point — wire it to a
/// `WidgetsBindingObserver.didChangeAppLifecycleState(resumed)` in the
/// coordinator's bootstrap (see sync_providers.dart).
///
/// NOTE: no Flutter toolchain is available in this environment, so this
/// file is written carefully but UNCOMPILED. Delimiter balance was
/// checked by script; treat as needing `flutter analyze` before merge.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../data/local/app_database.dart';
import '../errors/error_boundary.dart';
import '../observability/app_logger.dart';
import '../services/supabase_service.dart';
import 'staged_upload_bytes.dart';
part 'sync_types.dart';
part 'sync_push.dart';
part 'sync_conflicts.dart';
part 'sync_dead_letters.dart';
part 'sync_pull.dart';

/// Wave F (wake loop): how long until the next wake-triggered sync
/// cycle, or null for no wake (the periodic timer is the backstop).
///
/// * Backlog (due queue rows or a capped pull) + progress in the
///   last cycle → prompt [backlogDelayMs] re-wake, so a capped
///   backlog keeps draining cycle after cycle.
/// * Backlog without progress (offline, server-outdated, repeated
///   failure) → exponential backoff from [backoffBaseMs], doubling
///   per consecutive no-progress cycle, capped at [periodicMs].
///   This replaces the old unconditional 1 s loop.
/// * No backlog → wake at the next failed row's retry time.
/// * Auth-paused → no wake; re-login ([SyncEngine.clearAuthPaused])
///   is the trigger, not a timer.
///
/// Pure for testing.
@visibleForTesting
int? computeWakeDelayMs({
  required bool backlog,
  required bool fastEligible,
  required bool authPaused,
  required int noProgressStreak,
  required int? nextRetryInMs,
  required int periodicMs,
  int backoffBaseMs = 5000,
  int backlogDelayMs = 1000,
}) {
  if (authPaused) return null;
  final cap = periodicMs < 0 ? 0 : periodicMs;
  if (backlog) {
    if (fastEligible) return backlogDelayMs < cap ? backlogDelayMs : cap;
    final step = noProgressStreak < 1
        ? 0
        : (noProgressStreak - 1 > 10 ? 10 : noProgressStreak - 1);
    var delay = backoffBaseMs << step;
    if (delay < backoffBaseMs) delay = backoffBaseMs; // overflow guard
    return delay > cap ? cap : delay;
  }
  if (nextRetryInMs == null) return null;
  if (nextRetryInMs < 0) return 0;
  return nextRetryInMs > cap ? cap : nextRetryInMs;
}

// ─────────────────────────────────────────────
// SyncEngine
// ─────────────────────────────────────────────

class SyncEngine {
  SyncEngine({
    required AppDatabase db,
    required String tenantId,
    SyncTransport? transport,
    Future<bool> Function()? isOnlineOverride,
    Future<bool?> Function()? membershipCheckOverride,
    Duration periodicInterval = const Duration(minutes: 5),
    int pullPageSize = _pullPageSize,
    int pullMaxPages = _pullMaxPages,
    int pullConcurrency = _pullConcurrency,
    Duration wakeBackoffBase = const Duration(seconds: 5),
    Duration backlogWakeDelay = const Duration(seconds: 1),
  })  : _db = db,
        _tenantId = tenantId,
        _transport = transport ?? SupabaseSyncTransport(),
        _isOnlineOverride = isOnlineOverride,
        _membershipCheckOverride = membershipCheckOverride,
        _periodicInterval = periodicInterval,
        _pullPageSizeOverride = pullPageSize,
        _pullMaxPagesOverride = pullMaxPages,
        _pullConcurrencyOverride = pullConcurrency,
        _wakeBackoffBase = wakeBackoffBase,
        _backlogWakeDelay = backlogWakeDelay;

  /// PERF-H2: how often [start] re-runs a sync cycle even without
  /// connectivity changes, local writes or app-resume. Injectable
  /// so tests can use milliseconds.
  final Duration _periodicInterval;

  /// Wave F (N1): pull page size / per-cycle page cap. Injectable so
  /// regression tests can exercise the cap with a handful of rows
  /// instead of 10,000. Production defaults are the constants in
  /// sync_types.dart (500 × 20).
  final int _pullPageSizeOverride;
  final int _pullMaxPagesOverride;
  int get _effectivePullPageSize =>
      _pullPageSizeOverride < 1 ? 1 : _pullPageSizeOverride;
  int get _effectivePullMaxPages =>
      _pullMaxPagesOverride < 1 ? 1 : _pullMaxPagesOverride;

  /// Wave G (NEW-H2): max entities fetching concurrently within a
  /// dependency-rank group. Injectable so tests can pin the bound
  /// (and 1 restores the old fully-serial pull).
  final int _pullConcurrencyOverride;
  int get _effectivePullConcurrency =>
      _pullConcurrencyOverride < 1 ? 1 : _pullConcurrencyOverride;

  /// Wave F (wake loop): first no-progress wake delay; doubles per
  /// consecutive no-progress cycle up to [_periodicInterval].
  final Duration _wakeBackoffBase;

  /// Wave F: prompt re-wake delay when a cycle made progress and a
  /// push/pull backlog remains.
  final Duration _backlogWakeDelay;

  final AppDatabase _db;
  final String _tenantId;

  /// Injectable network boundary (defaults to Supabase; tests inject fakes).
  final SyncTransport _transport;

  /// Test seam for connectivity (defaults to the platform channel).
  final Future<bool> Function()? _isOnlineOverride;

  /// Sweep W2 (#7): tri-state tenant-membership probe used before a
  /// `not_found` outcome is allowed to delete the local envelope.
  /// The server deliberately conflates "row absent" with "caller is
  /// not a member of the row's tenant" (anti-enumeration), so a user
  /// removed from the tenant would otherwise watch every queued
  /// update converge-delete its local record. True = member,
  /// false = definitively not a member, null = unknown (check
  /// failed). Defaults to [SupabaseSyncTransport.checkMembership]
  /// in production; null with a fake transport keeps the old
  /// converge behaviour for tests that do not exercise this.
  final Future<bool?> Function()? _membershipCheckOverride;

  bool? _membershipCache;
  int _membershipCacheAtMs = 0;

  String get tenantId => _tenantId;

  final _events = StreamController<SyncEvent>.broadcast();

  /// Broadcast lifecycle events (see [SyncEvent]).
  Stream<SyncEvent> get events => _events.stream;

  final _lastSyncAt = StreamController<DateTime?>.broadcast();

  /// Emits the wall-clock time of the last completed [syncNow].
  Stream<DateTime?> get lastSyncAt => _lastSyncAt.stream;
  DateTime? _lastSyncValue;

  /// Latest value of [lastSyncAt] (null until the first completed sync).
  DateTime? get lastSyncValue => _lastSyncValue;

  // ── phase 7: public connectivity state for the shell badge ──────────
  //
  // The engine has listened to connectivity since phase 5 but never
  // exposed it, so the UI could not tell offline from synced. The badge
  // reads this stream; sync logic itself is unchanged.

  final _isOnlineController = StreamController<bool>.broadcast();

  /// Broadcast connectivity state (true = online). Seeded by an initial
  /// [_isOnline] check in [start] and re-emitted on every listener event
  /// that changes the value.
  Stream<bool> get isOnlineStream => _isOnlineController.stream;

  bool? _isOnlineValue;

  /// Latest known connectivity (null until the seed check in [start]
  /// completes — callers treat null as online so the badge never flashes
  /// "offline" before the first check).
  bool? get isOnlineValue => _isOnlineValue;

  StreamSubscription<dynamic>? _connectivitySub;
  Timer? _periodicTimer;
  Timer? _wakeTimer;
  bool _started = false;
  bool _syncRunning = false;

  /// A sync was requested while one was already running — run one
  /// more cycle right after (bounded: never a queue of cycles).
  bool _syncQueued = false;
  bool _disposed = false;

  /// d6: set when the server returns 401/403. While true, push/pull are
  /// paused — retries are NOT burned. Cleared by [clearAuthPaused] after
  /// the user re-authenticates.
  bool _authPaused = false;

  // ── Wave F: wake-loop / pull-backlog state ──────────────────
  //
  // The old wake armed a 1 s timer whenever due queue rows remained,
  // regardless of whether the last cycle could do anything — offline
  // or server-outdated, that re-ran a full pull ~1×/s forever. Now a
  // prompt re-wake requires PROGRESS in the cycle that just ran
  // (queue rows left the due set / reached a terminal state, or a
  // pull watermark advanced with backlog remaining); otherwise the
  // wake backs off exponentially toward the periodic interval.

  /// A pull entity hit the per-cycle page cap with a full last page,
  /// so more rows may remain. Set by pullOnce (sync_pull.dart).
  bool _pullBacklogPending = false;

  /// Watermark advancement (live + tombstone) in the latest pullOnce.
  int _pullAdvanceThisCycle = 0;

  /// Latest cycle earned a prompt backlog re-wake (see above).
  bool _wakeFastEligible = false;

  /// Consecutive cycles/wakes that made no progress (backoff step).
  int _noProgressStreak = 0;

  /// Pull quarantine auto-replay runs at most once per engine
  /// instance (i.e. once per app session / tenant switch), so a
  /// permanently bad row is not retried on every cycle.
  bool _quarantineReplayAttempted = false;

  /// sync_pull_quarantine DDL (incl. Wave F attempts columns) done.
  bool _quarantineTableReady = false;

  /// Wave G (NEW-H2): chain serializing every local-DB section of
  /// the pull path. Entity fetches overlap, but Drift/SQLite here
  /// is one connection: a statement issued while another entity's
  /// page transaction is open would silently join that transaction
  /// (and roll back with it). All pull DB work therefore runs
  /// through _withPullDb (sync_pull.dart), one section at a time,
  /// exactly as the old serial loop executed it.
  Future<void> _pullDbChain = Future<void>.value();

  Duration? _debugNextWakeDelay;

  /// Test seam: delay armed by the most recent wake scheduling.
  @visibleForTesting
  Duration? get debugNextWakeDelay => _debugNextWakeDelay;

  /// Test seam: whether a capped pull left backlog for the next cycle.
  @visibleForTesting
  bool get debugPullBacklogPending => _pullBacklogPending;

  /// Wave G (NEW-H2): true while a capped pull still has backlog
  /// converging via the prompt re-wake (first sync on a new
  /// device). The shell badge reads this so it never claims
  /// "ہم آہنگ" (synced) while history is still arriving.
  bool get pullBacklogPending => _pullBacklogPending;

  /// Whether the queue is paused due to an expired session (d6).
  /// The UI should show "re-login required" instead of a retry spinner.
  bool get authPaused => _authPaused;

  /// Clear the auth-paused flag (call after the user re-authenticates)
  /// and trigger a sync.
  void clearAuthPaused() {
    if (!_authPaused || _disposed) return;
    _authPaused = false;
    _events.add(SyncEvent.authResumed);
    _fireAndForget(syncNow(), 'syncNow');
  }

  /// REG-P2-035: set when the server answers 404/PGRST202 for
  /// `sync_apply_idempotent` — migration 050 is not applied (or the
  /// PostgREST schema cache is stale). While true, push is paused: the
  /// missing RPC is a deployment state, not a transient failure, so
  /// burning retries (5 × backoff → dead_letter) would silently kill
  /// queued work. Pull still runs — reads do not need the RPC.
  /// Cleared by [clearServerOutdated] (or by an app restart, which
  /// recreates the engine); the next push then re-probes the RPC once.
  bool _serverOutdated = false;

  /// Whether push is paused because the sync RPC is missing server-side
  /// (migration 050 not applied). The UI should show a maintenance
  /// message instead of a retry spinner.
  bool get serverOutdated => _serverOutdated;

  /// Clear the server-outdated flag (call after migration 050 is
  /// applied) and trigger a sync.
  void clearServerOutdated() {
    if (!_serverOutdated || _disposed) return;
    _serverOutdated = false;
    _events.add(SyncEvent.serverReady);
    _fireAndForget(syncNow(), 'syncNow');
  }

  // ── lifecycle ──────────────────────────────────────────────

  /// Fire-and-forget wrapper: logs failures to the file log instead of
  /// letting them escape as uncaught async errors (which would surface the
  /// crash screen for a background sync hiccup).
  void _fireAndForget(Future<void> task, String name) {
    unawaited(task.then((_) {}, onError: (Object e, StackTrace st) {
      AppLogger().error('sync.$name failed',
          error: e, stackTrace: st, context: {'tenant_id': _tenantId});
    }));
  }

  /// Subscribe to connectivity changes, reclaim stale claims, and
  /// (PERF-H2) actually trigger sync: an initial cycle on start, a
  /// periodic cycle every [_periodicInterval], and a wake timer at
  /// the next backoff expiry. Previously nothing ran until a
  /// connectivity CHANGE, a local write, or an app-resume — a queue
  /// left over from a previous session (or a failed row whose
  /// backoff expired while the app sat open) could wait forever.
  /// Idempotent. Called by [syncEngineProvider] on creation.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    // Crash safety first, then the initial cycle so reclaimed rows
    // push immediately instead of waiting for the periodic tick.
    _fireAndForget(
      _reclaimStaleClaims().then((_) => syncNow()),
      'initialSync',
    );
    _periodicTimer = Timer.periodic(_periodicInterval, (_) {
      _fireAndForget(syncNow(), 'periodicSync');
    });
    // Phase 7: seed the public connectivity state (the listener below
    // only fires on CHANGES, so without this the badge would not know
    // the state at launch).
    _fireAndForget(_seedIsOnline(), 'isOnlineSeed');
    // Version-tolerant connectivity listener (connectivity_plus 5.x emits
    // List<ConnectivityResult>; older versions emit a single value).
    _connectivitySub = Connectivity().onConnectivityChanged.listen(
      (dynamic event) {
        final results = event is List ? event : [event];
        final online = results.any((r) => r != ConnectivityResult.none);
        _emitIsOnline(online);
        if (online) _fireAndForget(syncNow(), 'syncNow');
      },
      onError: (Object e, StackTrace st) {
        // Phase 7: classify + log through the error boundary instead of
        // swallowing. No UX change — sync retries on the next trigger.
        ErrorBoundary.handleErrorSimple(e, st, tag: 'sync/connectivity');
      },
    );
  }

  /// Hook point for app-resume: wire to
  /// `WidgetsBindingObserver.didChangeAppLifecycleState(AppLifecycleState.resumed)`.
  void notifyAppResumed() {
    if (!_started || _disposed) return;
    _fireAndForget(syncNow(), 'syncNow');
  }

  /// Repositories call this after a local write + enqueue so UI counters
  /// and streams refresh immediately.
  void notifyLocalChange() {
    if (_disposed) return;
    _events.add(SyncEvent.localChanged);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _periodicTimer?.cancel();
    _wakeTimer?.cancel();
    _connectivitySub?.cancel();
    _events.close();
    _lastSyncAt.close();
    _isOnlineController.close();
  }

  // ── connectivity ───────────────────────────────────────────

  /// Initial connectivity check for [isOnlineStream]; never throws
  /// ([_isOnline] fails closed to false).
  Future<void> _seedIsOnline() async {
    if (_disposed) return;
    _emitIsOnline(await _isOnline());
  }

  /// Records + emits a connectivity change (no-op when unchanged, so the
  /// badge does not rebuild on duplicate events).
  void _emitIsOnline(bool online) {
    if (_disposed || _isOnlineValue == online) return;
    _isOnlineValue = online;
    _isOnlineController.add(online);
  }

  Future<bool> _isOnline() async {
    if (_isOnlineOverride != null) {
      try {
        return await _isOnlineOverride();
      } catch (e) {
        AppLogger().warning('SyncEngine._isOnline failed', error: e);
        return false;
      }
    }
    try {
      final dynamic result = await Connectivity().checkConnectivity();
      final results = result is List ? result : [result];
      return results.any((r) => r != ConnectivityResult.none);
    } catch (e) {
      AppLogger().warning('SyncEngine._isOnline failed', error: e);
      return false;
    }
  }

  // ── top-level ──────────────────────────────────────────────

  /// Full cycle: push local ops first, then pull server changes.
  /// No-op when offline or when a cycle is already running.
  ///
  /// Never throws: a background sync hiccup must not surface as an
  /// uncaught async error (crash screen). Failures are logged to the
  /// file log with the tenant id and retried on the next trigger.
  Future<void> syncNow() async {
    if (_disposed) return;
    if (_syncRunning) {
      _syncQueued = true; // one bounded re-run after this cycle
      return;
    }
    if (_authPaused) return; // d6: session dead — wait for re-login
    if (!await _isOnline()) {
      // Wave F: offline is a no-progress cycle — back the wake off
      // instead of re-checking (and, once a stray online read slips
      // through, full-pulling) every second. The connectivity
      // listener re-triggers immediately on reconnect.
      _wakeFastEligible = false;
      _noProgressStreak++;
      _scheduleBackoffWake();
      return;
    }
    _syncRunning = true;
    // Wave F progress snapshot: [due rows, terminal rows]. A cycle
    // earns a prompt backlog re-wake only if due rows drained or
    // rows reached done/dead_letter, or a capped pull advanced.
    var before = const [0, 0];
    var cycleCompleted = false;
    try {
      before = await _queueProgressSnapshot();
      await pushOnce();
      await pullOnce();
      cycleCompleted = true;
      final after = await _queueProgressSnapshot();
      final pushProgress = after[0] < before[0] || after[1] > before[1];
      final pullProgress = _pullAdvanceThisCycle > 0;
      // Server-outdated: push cannot progress, so due queue rows
      // alone never earn a 1 s re-wake (that was the full-pull loop);
      // a capped pull that is still advancing may.
      _wakeFastEligible = (_pullBacklogPending && pullProgress) ||
          (pushProgress && !_serverOutdated && !_authPaused);
      if (pushProgress || pullProgress) {
        _noProgressStreak = 0;
      } else {
        _noProgressStreak++;
      }
      await _purgeDoneQueue(); // d4: bounded outbox hygiene
      _lastSyncValue = DateTime.now();
      if (!_disposed) {
        _lastSyncAt.add(_lastSyncValue);
        _events.add(SyncEvent.syncCompleted);
      }
    } catch (e, st) {
      // Phase 7: classify via the error boundary (taxonomy + health
      // counters + file log) instead of a bare log line. Same UX — the
      // failure is swallowed here and retried on the next trigger.
      ErrorBoundary.logOnly(e, st, tag: 'sync/syncNow');
    } finally {
      _syncRunning = false;
      if (!cycleCompleted) {
        // Wave F: a cycle that threw earns no prompt re-wake.
        _wakeFastEligible = false;
        _noProgressStreak++;
      }
      // PERF-H2: wake exactly when the next failed row's backoff
      // expires instead of waiting for the periodic tick. Wave F:
      // prompt only when the cycle made progress (see above).
      _scheduleBackoffWake();
      if (_syncQueued && !_disposed) {
        _syncQueued = false;
        _fireAndForget(syncNow(), 'queuedSync');
      }
    }
  }

  /// Arm [_wakeTimer] for the earliest future `next_retry_at` among
  /// failed rows (capped at the periodic interval — the periodic
  /// timer is the backstop). No-op before [start] / after dispose.
  void _scheduleBackoffWake() {
    if (!_started || _disposed) return;
    _wakeTimer?.cancel();
    _fireAndForget(_armBackoffWake(), 'backoffWake');
  }

  /// Wave F progress snapshot: [due pending/failed rows, terminal
  /// done/dead_letter rows] for this tenant. Never throws — a failed
  /// snapshot reads as "no progress", which only slows the wake.
  Future<List<int>> _queueProgressSnapshot() async {
    try {
      final rows = await _db.customSelect(
        "SELECT SUM(CASE WHEN sync_status IN ('pending','failed') AND "
        '(next_retry_at IS NULL OR next_retry_at <= ?) '
        'THEN 1 ELSE 0 END) AS due_rows, '
        "SUM(CASE WHEN sync_status IN ('done','dead_letter') "
        'THEN 1 ELSE 0 END) AS terminal_rows '
        'FROM sync_queue WHERE tenant_id = ?',
        variables: [
          Variable.withInt(_nowMs()),
          Variable.withString(_tenantId),
        ],
      ).get();
      if (rows.isEmpty) return const [0, 0];
      return [
        (rows.first.data['due_rows'] as num?)?.toInt() ?? 0,
        (rows.first.data['terminal_rows'] as num?)?.toInt() ?? 0,
      ];
    } catch (e) {
      AppLogger().warning('SyncEngine progress snapshot failed', error: e);
      return const [0, 0];
    }
  }

  Future<void> _armBackoffWake() async {
    try {
      final rows = await _db.customSelect(
        'SELECT MIN(next_retry_at) AS next_at, '
        "SUM(CASE WHEN sync_status = 'pending' AND "
        '(next_retry_at IS NULL OR next_retry_at <= ?) '
        'THEN 1 ELSE 0 END) AS due_pending '
        'FROM sync_queue '
        "WHERE tenant_id = ? AND sync_status IN ('failed','pending')",
        variables: [
          Variable.withInt(_nowMs()),
          Variable.withString(_tenantId),
        ],
      ).get();
      if (_disposed || rows.isEmpty) return;
      final duePending = (rows.first.data['due_pending'] as num?)?.toInt() ?? 0;
      final nextAt = (rows.first.data['next_at'] as num?)?.toInt();
      // Wave F: due work / pull backlog re-wakes promptly ONLY when
      // the last cycle made progress; offline / server-outdated /
      // auth-paused cycles back off instead of looping at 1 s.
      final delayMs = computeWakeDelayMs(
        backlog: duePending > 0 || _pullBacklogPending,
        fastEligible: _wakeFastEligible,
        authPaused: _authPaused,
        noProgressStreak: _noProgressStreak,
        nextRetryInMs: nextAt == null ? null : nextAt - _nowMs() + 50,
        periodicMs: _periodicInterval.inMilliseconds,
        backoffBaseMs: _wakeBackoffBase.inMilliseconds,
        backlogDelayMs: _backlogWakeDelay.inMilliseconds,
      );
      _debugNextWakeDelay =
          delayMs == null ? null : Duration(milliseconds: delayMs);
      if (delayMs == null) return;
      _wakeTimer?.cancel();
      _wakeTimer = Timer(Duration(milliseconds: delayMs), () {
        _fireAndForget(syncNow(), 'backoffWakeSync');
      });
    } catch (e) {
      AppLogger().warning('SyncEngine backoff wake failed', error: e);
    }
  }

  /// The payload actually sent to the RPC: engine-local metadata keys
  /// (everything starting with '_', e.g. `_pending_upload_id`) are
  /// stripped — the server must never see them.
  static Map<String, dynamic> _rpcPayload(_QueueRow row) {
    final payload = Map<String, dynamic>.from(row.payload);
    payload.removeWhere((k, _) => k.startsWith('_'));
    return payload;
  }

  // ── envelope writes ────────────────────────────────────────

  /// Next local `revision` for an envelope row (starts at 1).
  /// Local-first write of a user edit: upserts the envelope row (indexed
  /// columns + `data` JSON), bumps the local `revision`, refreshes
  /// `updated_at`, and PRESERVES `server_revision` (only a successful push
  /// stamps it) and `deleted_at`.
  ///
  /// Always call inside the same transaction as [SyncQueue.enqueue].
  static Future<void> writeLocalRow(
    AppDatabase db, {
    required String table,
    required String id,
    required String tenantId,
    required Map<String, Object?> indexed,
    required Map<String, Object?> data,
  }) {
    return _writeEnvelope(
      db,
      table: table,
      id: id,
      tenantId: tenantId,
      indexed: indexed,
      data: data,
      preserveServerRevision: true,
      includeDeletedAt: false,
    );
  }

  /// Batched envelope upserts: byte-identical SQL shape to [_writeEnvelope]
  /// with `preserveServerRevision: true, includeDeletedAt: false`, but the
  /// local revision is supplied by the caller (pre-fetched in one query)
  /// and all statements run through a single drift [Batch] — one bridge
  /// round-trip instead of one per row.
  static Future<void> writeLocalRows(
    AppDatabase db, {
    required String table,
    required List<EnvelopeWrite> rows,
  }) {
    return db.batch((batch) {
      for (final r in rows) {
        final cs = _ColSet()
          ..add('id', r.id)
          ..add('tenant_id', r.tenantId);
        for (final e in r.indexed.entries) {
          cs.add(e.key, e.value);
        }
        cs
          ..add('revision', r.localRevision)
          ..add('updated_at', _nowMs())
          ..add('data', jsonEncode(r.data));
        // Same SET list as _writeEnvelope: every column except id;
        // server_revision / deleted_at are never touched (preserved).
        final sets =
            cs.cols.where((c) => c != 'id').map((c) => '$c = excluded.$c');
        batch.customStatement(
          'INSERT INTO $table (${cs.colList}) VALUES (${cs.holderList}) '
          'ON CONFLICT(id) DO UPDATE SET ${sets.join(', ')}',
          cs.rawArgs,
        );
      }
    });
  }

  static Future<int> _localRevisionOf(
      AppDatabase db, String table, String id) async {
    try {
      final rows = await db.customSelect(
        'SELECT revision FROM $table WHERE id = ? LIMIT 1',
        variables: [Variable.withString(id)],
      ).get();
      if (rows.isEmpty) return 1;
      return ((rows.first.data['revision'] as num?)?.toInt() ?? 0) + 1;
    } catch (e) {
      AppLogger().warning('SyncEngine._localRevisionOf failed', error: e);
      return 1;
    }
  }

  static Future<void> _writeEnvelope(
    AppDatabase db, {
    required String table,
    required String id,
    required String tenantId,
    required Map<String, Object?> indexed,
    required Map<String, Object?> data,
    required bool preserveServerRevision,
    required bool includeDeletedAt,
    int? updatedAtMs,
    int? serverRevision,
    int? deletedAtMs,
  }) async {
    final rev = await _localRevisionOf(db, table, id);
    final cs = _ColSet()
      ..add('id', id)
      ..add('tenant_id', tenantId);
    for (final e in indexed.entries) {
      cs.add(e.key, e.value);
    }
    cs
      ..add('revision', rev)
      ..add('updated_at', updatedAtMs ?? _nowMs())
      ..add('data', jsonEncode(data));
    if (!preserveServerRevision && serverRevision != null) {
      cs.add('server_revision', serverRevision);
    }
    if (includeDeletedAt) {
      // null emits the NULL literal — clears a stale local tombstone when
      // the server row is live again.
      cs.add('deleted_at', deletedAtMs);
    }
    final sets = cs.cols.where((c) => c != 'id').map((c) => '$c = excluded.$c');
    // Columns NOT in the list are never touched: local writes preserve
    // server_revision/deleted_at; pull passes them explicitly.
    await db.customInsert(
      'INSERT INTO $table (${cs.colList}) VALUES (${cs.holderList}) '
      'ON CONFLICT(id) DO UPDATE SET ${sets.join(', ')}',
      variables: cs.vars,
    );
  }

  /// Soft-delete an envelope row locally: sets `deleted_at`, refreshes
  /// `updated_at`, bumps `revision`, and optionally patches the `data`
  /// JSON (e.g. `is_active: false`). The push side sends op `delete`.
  static Future<void> softDeleteLocalRow(
    AppDatabase db, {
    required String table,
    required String id,
    required String tenantId,
    Map<String, Object?>? dataPatch,
  }) async {
    final now = _nowMs();
    Map<String, dynamic> data = {};
    var rev = 1;
    try {
      final rows = await db.customSelect(
        'SELECT data, revision FROM $table '
        'WHERE id = ? AND tenant_id = ? LIMIT 1',
        variables: [
          Variable.withString(id),
          Variable.withString(tenantId),
        ],
      ).get();
      if (rows.isNotEmpty) {
        try {
          data = Map<String, dynamic>.from(
              jsonDecode(rows.first.data['data'] as String) as Map);
        } catch (e) {
          AppLogger().warning(
              'SyncEngine.softDeleteLocalRow: JSON decode failed, using fallback',
              error: e); /* keep {} */
        }
        rev = ((rows.first.data['revision'] as num?)?.toInt() ?? 0) + 1;
      }
    } catch (e) {
      AppLogger().warning('SyncEngine.softDeleteLocalRow failed',
          error: e); /* keep defaults */
    }
    if (dataPatch != null) data.addAll(dataPatch);
    await db.customUpdate(
      'UPDATE $table SET deleted_at = ?, updated_at = ?, revision = ?, '
      'data = ? WHERE id = ? AND tenant_id = ?',
      variables: [
        Variable.withInt(now),
        Variable.withInt(now),
        Variable.withInt(rev),
        Variable.withString(jsonEncode(data)),
        Variable.withString(id),
        Variable.withString(tenantId),
      ],
    );
  }
}

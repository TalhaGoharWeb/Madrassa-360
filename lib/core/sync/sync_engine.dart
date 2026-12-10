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
///       - normal entities: "latest valid revision wins" — if the server row
///         is newer (`updated_at`), take the server row; otherwise rebase
///         the local op onto the fresh `base_revision` and retry ONCE.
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
///   * Claiming sets `sync_status='in_progress'` with a 10-minute lease in
///     `next_retry_at`; on [start], stale `in_progress` rows whose lease
///     expired are reclaimed to `pending` (survives process death mid-push).
///   * Pull never clobbers unpushed local work: rows with a non-`done`
///     queue entry or an unresolved conflict are skipped on pull (they
///     converge via push / review).
///
/// REAL CONTRACTS (verified against the siblings' landed files — the task
/// brief's preliminary description differed, this is authoritative):
///   * `lib/data/local/app_database.dart` — Drift `AppDatabase`. Entity
///     tables are ENVELOPES: `id, tenant_id, <indexed cols>, revision,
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
import 'dart:io';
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

// ─────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────

/// Client-side fallback financial set (mission §23). The server's
/// `financial` flag in the RPC response is authoritative; this covers the
/// case where the flag is absent.
const Set<String> financialEntities = {
  'invoices',
  'payments',
  'transactions',
  'refunds',
  // Mirrors the server's v_financial list in 016_sync.sql (the server's
  // `financial` flag stays authoritative; this covers a missing flag).
  'accounts',
  'income',
  'expenses',
  'discounts',
  'scholarships',
  'invoice_items',
};

/// Local Drift table per queue entity name.
const Map<String, String> _localTables = {
  'students': 'students',
  'classes': 'classes',
  'darjas': 'darjas',
  'attendance': 'attendance_records',
  'exams': 'exams',
  'results': 'results',
  'announcements': 'announcements',
  'invoices': 'invoices',
  'payments': 'payments',
  // NOTE: 'fees' has NO local table in the sibling's contract — the fee
  // repository enqueues writes (push works; 'fees' is RPC-whitelisted)
  // but keeps reads remote (documented in fee_repository.dart).
  'staff': 'staff',
  'darja_sections': 'darja_sections',
  'library_books': 'library_books',
  'book_issues': 'book_issues',
  'accounts': 'accounts',
  'transactions': 'transactions',
  'income': 'income',
  'expenses': 'expenses',
  'refunds': 'refunds',
  'discounts': 'discounts',
  'scholarships': 'scholarships',
  'invoice_items': 'invoice_items',
};

/// Server table per queue entity name (differs only for attendance).
const Map<String, String> _serverTables = {
  'students': 'students',
  'classes': 'classes',
  'darjas': 'darjas',
  'attendance': 'attendance',
  'exams': 'exams',
  'results': 'results',
  'announcements': 'announcements',
  'invoices': 'invoices',
  'payments': 'payments',
  'staff': 'staff',
  'darja_sections': 'darja_sections',
  'library_books': 'library_books',
  'book_issues': 'book_issues',
  'accounts': 'accounts',
  'transactions': 'transactions',
  'income': 'income',
  'expenses': 'expenses',
  'refunds': 'refunds',
  'discounts': 'discounts',
  'scholarships': 'scholarships',
  'invoice_items': 'invoice_items',
};

/// Entities pulled from the server (all have local tables).
///
/// Reads for the newly-added entities ('staff', 'darja_sections',
/// 'library_books', 'book_issues', 'accounts', 'transactions', 'income',
/// 'expenses', 'refunds', 'discounts', 'scholarships', 'invoice_items')
/// INTENTIONALLY stay remote: their server tables may lack the
/// `server_version` watermark column and migration 016 was never applied
/// here, so there is no watermark to pull against. The local tables are
/// the write-cache + queue support. Pull for them can be enabled once
/// staging is green.
const List<String> _pullEntities = [
  'students',
  'classes',
  'darjas',
  'attendance',
  'exams',
  'results',
  'announcements',
  'invoices',
  'payments',
];

/// Decision for a NORMAL (non-financial) entity conflict once the server
/// row is known to exist. Mirrors the branch inside
/// [SyncEngine._handleConflict]; extracted for unit testing.
enum NormalConflictDecision { takeServer, rebaseAndRetry }

/// True when a conflicted entity must be parked in `sync_conflicts` and
/// NEVER overwrite server data. The server's `financial` flag in the RPC
/// response is authoritative; the client-side [financialEntities] set
/// covers a missing flag. Mirrors the predicate inside
/// [SyncEngine._handleConflict]; extracted for unit testing.
@visibleForTesting
bool isFinancialConflict({
  required bool serverFinancialFlag,
  required String entity,
}) =>
    serverFinancialFlag || financialEntities.contains(entity);

/// Pure decision rule for normal-entity conflicts. Mirrors the branch
/// inside [SyncEngine._handleConflict]; extracted for unit testing.
///
///   * server newer (`updated_at`) → take the server row;
///   * local newer, timestamps tied, or server time unknown → rebase the
///     local op onto the fresh `base_revision` and retry the RPC exactly
///     once;
///   * local time unknown → take the server row.
@visibleForTesting
NormalConflictDecision decideNormalConflict({
  required DateTime? serverUpdatedAt,
  required DateTime? localUpdatedAt,
}) {
  if (localUpdatedAt == null ||
      (serverUpdatedAt != null && serverUpdatedAt.isAfter(localUpdatedAt))) {
    return NormalConflictDecision.takeServer;
  }
  return NormalConflictDecision.rebaseAndRetry;
}

/// REG-P2-055 — deterministic merge rule for conflicting attendance marks.
///
/// An attendance mark is a single enum value (`present` | `absent` |
/// `leave` | `late`) for one (student, class, date) — no free text and no
/// money at stake — so unlike every other entity it does NOT park for
/// manual review on a plain conflict. The merge is:
///
///   * same status on both sides → [AttendanceMergeDecision.sameMark]:
///     both devices agree; converge with no conflict record;
///   * different status → the latest `updated_at` wins; a tie (or an
///     unknown server time) goes to the local mark, mirroring
///     [decideNormalConflict]'s local-wins-ties rule; an unknown local
///     time (or both unknown) fails toward the server;
///   * the local-wins case still goes through the normal rebase+retry
///     once — only a retry that STILL conflicts parks in `sync_conflicts`
///     for the review UI (see [SyncEngine._handleConflict]).
///
/// This is a deliberate, documented exception to the d1 rule ("never
/// silently overwrite the user's local edit"): the only thing a merge can
/// discard is one enum value, and the discarded mark is logged (both
/// statuses + both timestamps) so the merge stays auditable.
enum AttendanceMergeDecision { sameMark, takeServer, takeLocal }

/// Pure merge rule for attendance conflicts. Mirrors the branch inside
/// [SyncEngine._handleConflict]; extracted for unit testing.
@visibleForTesting
AttendanceMergeDecision decideAttendanceMerge({
  required String localStatus,
  required String serverStatus,
  required DateTime? localUpdatedAt,
  required DateTime? serverUpdatedAt,
}) {
  if (localStatus.trim().toLowerCase() == serverStatus.trim().toLowerCase()) {
    return AttendanceMergeDecision.sameMark;
  }
  if (localUpdatedAt == null ||
      (serverUpdatedAt != null && serverUpdatedAt.isAfter(localUpdatedAt))) {
    return AttendanceMergeDecision.takeServer;
  }
  return AttendanceMergeDecision.takeLocal;
}

/// Queue ops that count as conflicts from the RPC.
const Set<String> _conflictReasons = {
  'conflict',
  'already_exists',
  'deleted',
};

const int _claimBatchSize = 25;
const int _maxRetries = 5;
const int _baseBackoffMs = 5000;
const int _claimLeaseMs = 10 * 60 * 1000;
const int _pullPageSize = 500;
const int _pullMaxPages = 20;

const _uuid = Uuid();

/// Milliseconds since epoch, UTC — the timestamp format of the local DB.
int _nowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

// ─────────────────────────────────────────────
// SyncTransport — injectable seam for the network layer
// ─────────────────────────────────────────────

/// Thrown by [SyncTransport] when the server rejects the call with 401/403
/// (expired/invalid session). The engine treats this distinctly from
/// transport failures: it pauses the queue and surfaces "re-login required"
/// INSTEAD of burning retries into dead_letters.
class SyncAuthException implements Exception {
  const SyncAuthException([this.message = 'authentication expired']);
  final String message;
  @override
  String toString() => 'SyncAuthException: $message';
}

/// Thrown by [SyncTransport] when PostgREST reports the sync RPC itself
/// missing — HTTP 404 / code `PGRST202` ("Could not find the function
/// public.sync_apply_idempotent ..."), i.e. migration 050 has not been
/// applied on the server (REG-P2-035). This is a deployment state, not a
/// transient failure: the engine pauses push and surfaces "server update
/// required" INSTEAD of burning retries into dead_letters (the previous
/// behaviour — the 404 was swallowed as a transport failure, so every
/// queued op burned 5 retries and then died as a dead_letter).
class SyncRpcMissingException implements Exception {
  const SyncRpcMissingException(
      [this.message = 'sync_apply_idempotent not found on server']);
  final String message;
  @override
  String toString() => 'SyncRpcMissingException: $message';
}

/// Result of fetching a single server row for conflict handling.
/// Tri-state by design (fixes d2 — transient-as-delete):
///   * [ServerRowFound] — row exists; use it.
///   * [ServerRowAbsent] — server CONFIRMED the row is gone (empty result).
///   * [ServerRowFetchFailed] — exception/timeout; the row's state is
///     UNKNOWN and must be retried, never treated as deleted.
sealed class ServerRowFetch {
  const ServerRowFetch();
}

class ServerRowFound extends ServerRowFetch {
  final Map<String, dynamic> row;
  const ServerRowFound(this.row);
}

class ServerRowAbsent extends ServerRowFetch {
  const ServerRowAbsent();
}

class ServerRowFetchFailed extends ServerRowFetch {
  const ServerRowFetchFailed();
}

/// Network boundary of the sync engine. The default implementation
/// ([SupabaseSyncTransport]) talks to Supabase; tests inject a fake.
/// Only the high-level operations the engine needs — no PostgREST
/// chaining leaks through, so fakes stay small.
abstract class SyncTransport {
  /// Call the idempotent sync RPC. Returns the decoded JSONB map, or null
  /// on transport/timeout failure. Throws [SyncAuthException] on 401/403
  /// and [SyncRpcMissingException] when the RPC does not exist server-side
  /// (migration 050 not applied — REG-P2-035).
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params);

  /// Fetch one server row by id. Never throws — failures surface as
  /// [ServerRowFetchFailed] so callers can't mistake them for absence.
  Future<ServerRowFetch> fetchRow(String table, String tenantId, String id);

  /// One pull page of live rows (deleted_at IS NULL), ordered by
  /// server_version ascending. Throws [SyncAuthException] on 401/403.
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  });

  /// One pull page of tombstones (id + server_version only).
  /// Throws [SyncAuthException] on 401/403.
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  });
}

/// Production transport: Supabase PostgREST + RPC via [SupabaseService].
class SupabaseSyncTransport implements SyncTransport {
  static const _timeout = Duration(seconds: 30);

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    try {
      final raw = await SupabaseService.client
          .rpc('sync_apply_idempotent', params: params)
          .timeout(_timeout);
      if (raw is Map) return Map<String, dynamic>.from(raw);
      return {'ok': false, 'reason': 'bad_rpc_shape'};
    } on AuthException {
      throw const SyncAuthException();
    } on PostgrestException catch (e) {
      AppLogger().warning('SupabaseSyncTransport.applyOp failed', error: e);
      // REG-P2-035: migration 050 not applied — the RPC does not exist.
      // PostgREST answers 404/PGRST202. This is a deployment state, not
      // a transient failure: surfacing it lets the engine pause push
      // instead of burning retries into dead_letters. Any other
      // PostgREST error stays a transport failure (null → backoff).
      if (isMissingFunctionError(e)) {
        throw const SyncRpcMissingException();
      }
      return null;
    } catch (e) {
      AppLogger().warning('SupabaseSyncTransport.applyOp failed', error: e);
      return null;
    }
  }

  /// True when [e] is PostgREST's "function does not exist" error
  /// (HTTP 404, code PGRST202 — "Could not find the function ... in the
  /// schema cache"). Pure so tests can pin the classifier without a
  /// server. The transport only ever calls `sync_apply_idempotent`, so
  /// any missing-function error here is that RPC.
  @visibleForTesting
  static bool isMissingFunctionError(Object e) {
    if (e is! PostgrestException) return false;
    if (e.code == 'PGRST202') return true;
    return e.message.contains('Could not find the function');
  }

  @override
  Future<ServerRowFetch> fetchRow(
      String table, String tenantId, String id) async {
    try {
      final res = await SupabaseService.client
          .from(table)
          .select()
          .eq('tenant_id', tenantId)
          .eq('id', id)
          .maybeSingle()
          .timeout(_timeout);
      if (res == null) return const ServerRowAbsent();
      return ServerRowFound(Map<String, dynamic>.from(res as Map));
    } on AuthException {
      throw const SyncAuthException();
    } catch (e) {
      AppLogger().warning('SupabaseSyncTransport.fetchRow failed', error: e);
      return const ServerRowFetchFailed();
    }
  }

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    try {
      final raw = await SupabaseService.client
          .from(table)
          .select()
          .eq('tenant_id', tenantId)
          .gt('server_version', afterVersion)
          .isFilter('deleted_at', null)
          .order('server_version')
          .limit(limit)
          .timeout(_timeout);
      return (raw as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } on AuthException {
      throw const SyncAuthException();
    }
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    try {
      final raw = await SupabaseService.client
          .from(table)
          .select('id, server_version')
          .eq('tenant_id', tenantId)
          .gt('server_version', afterVersion)
          .not('deleted_at', 'is', null)
          .order('server_version')
          .limit(limit)
          .timeout(_timeout);
      return (raw as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } on AuthException {
      throw const SyncAuthException();
    }
  }
}

/// ISO-8601 UTC string — the timestamp format inside sync payloads and
/// for conflict recency comparison ("latest valid revision wins").

// ─────────────────────────────────────────────
// Public models / events
// ─────────────────────────────────────────────

/// Lifecycle events emitted by the engine (broadcast).
enum SyncEvent {
  /// A local write was enqueued — UI counters should refresh.
  localChanged,

  /// A push pass finished (rows may still be pending/failed).
  pushCompleted,

  /// A pull pass finished.
  pullCompleted,

  /// A full push→pull cycle finished.
  syncCompleted,

  /// The server rejected a call with 401/403 — the session is dead.
  /// The queue is paused; the UI should prompt re-login, not retry.
  authExpired,

  /// The server answered 404/PGRST202 for `sync_apply_idempotent` —
  /// migration 050 is not applied (REG-P2-035). Push is paused; the UI
  /// should show a maintenance message ("server update required"), not
  /// a retry spinner. Pull still runs — reads do not need the RPC.
  serverOutdated,

  /// The auth pause was cleared after re-authentication — the queue
  /// resumes; the UI re-login banner should hide (REG-P1-004).
  authResumed,

  /// The server-outdated pause was cleared (migration 050 applied) —
  /// push resumes; the UI maintenance banner should hide (REG-P2-035).
  serverReady,
}

/// One row of `sync_conflicts` (unresolved items for review).
///
/// The sibling's table has no operation/reason/resolution columns; those
/// travel as `_op`, `_reason`, `_financial`, `_resolution`, `_resolved_at`
/// keys inside [localPayload] and are stripped by [cleanLocalPayload]
/// before any retry.
class SyncConflict {
  final int id;
  final String tenantId;
  final String entity;
  final String entityId;
  final Map<String, dynamic> localPayload;
  final Map<String, dynamic>? serverPayload;
  final int serverRevision;
  final bool resolved;
  final int createdAtMs;

  const SyncConflict({
    required this.id,
    required this.tenantId,
    required this.entity,
    required this.entityId,
    required this.localPayload,
    this.serverPayload,
    required this.serverRevision,
    required this.resolved,
    required this.createdAtMs,
  });

  /// String form of the integer PK, for UI keys.
  String get conflictId => id.toString();

  String get operation => '${localPayload['_op'] ?? 'update'}';
  String get reason => '${localPayload['_reason'] ?? 'conflict'}';
  bool get isFinancial => localPayload['_financial'] == true;
  String get status => resolved ? 'resolved' : 'unresolved';

  DateTime get createdAt =>
      DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true).toLocal();

  /// Payload safe to re-enqueue (review metadata stripped).
  Map<String, dynamic> get cleanLocalPayload => {
        for (final e in localPayload.entries)
          if (!e.key.startsWith('_')) e.key: e.value,
      };

  static Map<String, dynamic>? _decode(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(s) as Map);
    } catch (e) {
      AppLogger().warning(
          'SyncConflict._decode: JSON decode failed, using fallback',
          error: e);
      return null;
    }
  }

  factory SyncConflict.fromRow(Map<String, dynamic> r) {
    return SyncConflict(
      id: (r['id'] as num).toInt(),
      tenantId: (r['tenant_id'] ?? '') as String,
      entity: (r['entity'] ?? '') as String,
      entityId: (r['entity_id'] ?? '') as String,
      localPayload: _decode(r['local_payload_json'] as String?) ?? const {},
      serverPayload: _decode(r['server_payload_json'] as String?),
      serverRevision: (r['server_revision'] as num?)?.toInt() ?? 0,
      resolved: ((r['resolved'] as num?)?.toInt() ?? 0) == 1,
      createdAtMs: (r['created_at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One `dead_letter` row of `sync_queue` for the dead-letter review UI
/// (d7). Dead letters are ops that exhausted retries or were parked by
/// conflict handling — they need an explicit user decision (retry/discard)
/// and are never auto-purged.
class DeadLetter {
  final String operationId;
  final String tenantId;
  final String entity;
  final String entityId;
  final String operation; // create | update | delete
  final int retryCount;
  final String? lastError;
  final int createdAtMs;

  const DeadLetter({
    required this.operationId,
    required this.tenantId,
    required this.entity,
    required this.entityId,
    required this.operation,
    required this.retryCount,
    this.lastError,
    required this.createdAtMs,
  });

  DateTime get createdAt =>
      DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true).toLocal();

  factory DeadLetter.fromData(Map<String, dynamic> d) => DeadLetter(
        operationId: (d['operation_id'] ?? '') as String,
        tenantId: (d['tenant_id'] ?? '') as String,
        entity: (d['entity'] ?? '') as String,
        entityId: (d['entity_id'] ?? '') as String,
        operation: (d['operation'] ?? '') as String,
        retryCount: (d['retry_count'] as num?)?.toInt() ?? 0,
        lastError: d['last_error'] as String?,
        createdAtMs: (d['created_at'] as num?)?.toInt() ?? 0,
      );
}

// ─────────────────────────────────────────────
// Small SQL builder (NULL-safe: emits NULL literals, never null Variables)
// ─────────────────────────────────────────────

class _ColSet {
  final List<String> cols = [];
  final List<String> holders = [];
  final List<Variable> vars = [];

  /// Raw Dart values parallel to [vars], for drift [Batch.customStatement]
  /// (which takes values, not [Variable]s). `bool` is normalized to
  /// 0/1 to match SQLite semantics exactly.
  final List<Object?> rawArgs = [];

  void add(String col, Object? v) {
    cols.add(col);
    if (v == null) {
      holders.add('NULL');
    } else {
      holders.add('?');
      vars.add(_toVariable(v));
      rawArgs.add(v is bool ? (v ? 1 : 0) : v);
    }
  }

  String get colList => cols.join(', ');
  String get holderList => holders.join(', ');
}

Variable _toVariable(Object v) {
  if (v is int) return Variable.withInt(v);
  if (v is double) return Variable.withReal(v);
  if (v is bool) return Variable.withBool(v);
  return Variable.withString('$v');
}

// ─────────────────────────────────────────────
// LocalRows — envelope read helpers shared by repositories
// ─────────────────────────────────────────────

/// Read helpers for the envelope tables (`data` JSON + indexed columns).
/// Returned maps carry the raw SQL columns plus the decoded payload under
/// the `_data` key.
class LocalRows {
  LocalRows._();

  static Map<String, dynamic>? _decode(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(s) as Map);
    } catch (e) {
      AppLogger().warning(
          'LocalRows._decode: JSON decode failed, using fallback',
          error: e);
      return null;
    }
  }

  static Map<String, dynamic> _withData(Map<String, dynamic> row) {
    final decoded = _decode(row['data'] as String?) ?? const {};
    return {...row, '_data': decoded};
  }

  static Future<Map<String, dynamic>?> byId(
    AppDatabase db,
    String table,
    String tenantId,
    String id,
  ) async {
    try {
      final rows = await db.customSelect(
        'SELECT * FROM $table WHERE id = ? AND tenant_id = ? '
        'AND deleted_at IS NULL LIMIT 1',
        variables: [
          Variable.withString(id),
          Variable.withString(tenantId),
        ],
      ).get();
      if (rows.isEmpty) return null;
      return _withData(rows.first.data);
    } catch (e) {
      AppLogger().warning('LocalRows.byId failed', error: e);
      return null;
    }
  }

  /// Raw SELECT passthrough. The query MUST include a `data` column (or
  /// alias) for the decoded payload.
  static Future<List<Map<String, dynamic>>> query(
    AppDatabase db,
    String sql, [
    List<Variable> variables = const [],
  ]) async {
    try {
      final rows = await db.customSelect(sql, variables: variables).get();
      return rows.map((r) => _withData(r.data)).toList();
    } catch (e) {
      AppLogger().warning('LocalRows.query failed', error: e);
      return [];
    }
  }
}

// ─────────────────────────────────────────────
// SyncQueue — enqueue helper shared by repositories
// ─────────────────────────────────────────────

/// Static helpers for the `sync_queue` table, used by repositories inside
/// their own write transactions (local upsert + enqueue are atomic).

/// One envelope upsert for [SyncEngine.writeLocalRows]: the local row
/// content plus the caller-precomputed local [localRevision].
class EnvelopeWrite {
  final String id;
  final String tenantId;
  final Map<String, Object?> indexed;
  final Map<String, Object?> data;
  final int localRevision;

  const EnvelopeWrite({
    required this.id,
    required this.tenantId,
    required this.indexed,
    required this.data,
    required this.localRevision,
  });
}

/// One sync-queue row for [SyncQueue.enqueueAll].
class QueueWrite {
  final String tenantId;
  final String entity;
  final String entityId;
  final String operation; // create | update | delete
  final Map<String, dynamic> payload;
  final int baseRevision;

  const QueueWrite({
    required this.tenantId,
    required this.entity,
    required this.entityId,
    required this.operation,
    required this.payload,
    required this.baseRevision,
  });
}

class SyncQueue {
  SyncQueue._();

  /// Insert a pending op. `operation` is one of create/update/delete (the
  /// engine maps create→insert for the RPC). Callers must invoke this
  /// inside the same transaction as the local row write (crash safety).
  static Future<void> enqueue(
    AppDatabase db, {
    required String tenantId,
    required String entity,
    required String entityId,
    required String operation, // create | update | delete
    required Map<String, dynamic> payload,
    required int baseRevision,
  }) {
    return enqueueAll(
      db,
      [
        QueueWrite(
          tenantId: tenantId,
          entity: entity,
          entityId: entityId,
          operation: operation,
          payload: payload,
          baseRevision: baseRevision,
        ),
      ],
    );
  }

  /// Batch variant of [enqueue]: all rows through one drift [Batch].
  /// Same SQL shape per row; callers must invoke inside the same
  /// transaction as the local row writes (crash safety).
  static Future<void> enqueueAll(AppDatabase db, List<QueueWrite> rows) {
    return db.batch((batch) {
      for (final r in rows) {
        batch.customStatement(
          'INSERT INTO sync_queue '
          '(operation_id, tenant_id, entity, entity_id, operation, '
          ' payload_json, base_revision, created_at, sync_status, '
          ' retry_count, last_error, next_retry_at) '
          "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', 0, NULL, NULL)",
          [
            _uuid.v4(),
            r.tenantId,
            r.entity,
            r.entityId,
            r.operation,
            jsonEncode(r.payload),
            r.baseRevision,
            _nowMs(),
          ],
        );
      }
    });
  }

  /// Whether a local envelope row exists (classifies the op create/update).
  static Future<bool> rowExists(
    AppDatabase db,
    String table,
    String tenantId,
    String id,
  ) async {
    try {
      final rows = await db.customSelect(
        'SELECT 1 FROM $table WHERE id = ? AND tenant_id = ? LIMIT 1',
        variables: [
          Variable.withString(id),
          Variable.withString(tenantId),
        ],
      ).get();
      return rows.isNotEmpty;
    } catch (e) {
      AppLogger().warning('SyncQueue.rowExists failed', error: e);
      return false;
    }
  }

  /// Last known server `revision` for a local row (0 when unknown) — the
  /// `base_revision` for the next push of this row.
  static Future<int> currentRevision(
    AppDatabase db,
    String table,
    String tenantId,
    String id,
  ) async {
    try {
      final rows = await db.customSelect(
        'SELECT server_revision FROM $table '
        'WHERE id = ? AND tenant_id = ? LIMIT 1',
        variables: [
          Variable.withString(id),
          Variable.withString(tenantId),
        ],
      ).get();
      if (rows.isEmpty) return 0;
      return (rows.first.data['server_revision'] as num?)?.toInt() ?? 0;
    } catch (e) {
      AppLogger().warning('SyncQueue.currentRevision failed', error: e);
      return 0;
    }
  }
}

// ─────────────────────────────────────────────
// Internal queue-row view
// ─────────────────────────────────────────────

class _QueueRow {
  final String operationId;
  final String tenantId;
  final String entity;
  final String entityId;
  final String operation; // create | update | delete
  final String payloadJson;
  final int baseRevision;
  final int createdAtMs;
  final String syncStatus;
  final int retryCount;

  _QueueRow({
    required this.operationId,
    required this.tenantId,
    required this.entity,
    required this.entityId,
    required this.operation,
    required this.payloadJson,
    required this.baseRevision,
    required this.createdAtMs,
    required this.syncStatus,
    required this.retryCount,
  });

  factory _QueueRow.fromData(Map<String, dynamic> d) => _QueueRow(
        operationId: (d['operation_id'] ?? '') as String,
        tenantId: (d['tenant_id'] ?? '') as String,
        entity: (d['entity'] ?? '') as String,
        entityId: (d['entity_id'] ?? '') as String,
        operation: (d['operation'] ?? '') as String,
        payloadJson: (d['payload_json'] ?? '{}') as String,
        baseRevision: (d['base_revision'] as num?)?.toInt() ?? 0,
        createdAtMs: (d['created_at'] as num?)?.toInt() ?? 0,
        syncStatus: (d['sync_status'] ?? '') as String,
        retryCount: (d['retry_count'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> get payload {
    try {
      return Map<String, dynamic>.from(jsonDecode(payloadJson) as Map);
    } catch (e) {
      AppLogger().warning(
          '_QueueRow.get payload: JSON decode failed, using fallback',
          error: e);
      return const {};
    }
  }

  /// The RPC wants 'insert', the queue stores 'create'.
  String get rpcOp => operation == 'create' ? 'insert' : operation;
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
  })  : _db = db,
        _tenantId = tenantId,
        _transport = transport ?? SupabaseSyncTransport(),
        _isOnlineOverride = isOnlineOverride;

  final AppDatabase _db;
  final String _tenantId;

  /// Injectable network boundary (defaults to Supabase; tests inject fakes).
  final SyncTransport _transport;

  /// Test seam for connectivity (defaults to the platform channel).
  final Future<bool> Function()? _isOnlineOverride;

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

  StreamSubscription<dynamic>? _connectivitySub;
  bool _started = false;
  bool _syncRunning = false;
  bool _disposed = false;

  /// d6: set when the server returns 401/403. While true, push/pull are
  /// paused — retries are NOT burned. Cleared by [clearAuthPaused] after
  /// the user re-authenticates.
  bool _authPaused = false;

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

  /// Subscribe to connectivity changes and reclaim stale claims.
  /// Idempotent. Called by [syncEngineProvider] on creation.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    // Crash safety: rows left 'in_progress' by a dead process (lease
    // expired) go back to 'pending'.
    _fireAndForget(_reclaimStaleClaims(), 'reclaimStaleClaims');
    // Version-tolerant connectivity listener (connectivity_plus 5.x emits
    // List<ConnectivityResult>; older versions emit a single value).
    _connectivitySub = Connectivity().onConnectivityChanged.listen(
      (dynamic event) {
        final results = event is List ? event : [event];
        final online = results.any((r) => r != ConnectivityResult.none);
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
    _connectivitySub?.cancel();
    _events.close();
    _lastSyncAt.close();
  }

  // ── connectivity ───────────────────────────────────────────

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
    if (_syncRunning || _disposed) return;
    if (_authPaused) return; // d6: session dead — wait for re-login
    if (!await _isOnline()) return;
    _syncRunning = true;
    try {
      await pushOnce();
      await pullOnce();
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
    }
  }

  // ── PUSH ───────────────────────────────────────────────────

  /// Push all due queue rows for the active tenant, FIFO per entity.
  ///
  /// Connectivity is checked once per entity batch (not per row): the
  /// platform-channel check is expensive, and per-row failures already
  /// back off through the queue. Row push order is unchanged.
  Future<void> pushOnce() async {
    if (_authPaused) return; // d6: session dead — wait for re-login
    if (_serverOutdated) {
      return; // REG-P2-035: RPC missing — wait for migration 050
    }
    if (!await _isOnline()) return;
    final entities = await _pendingEntities();
    for (final entity in entities) {
      if (!await _isOnline()) return; // went offline mid-push
      await _claimBatch(entity);
      final rows = await _claimedRows(entity);
      for (final row in rows) {
        await _pushRow(row);
      }
    }
    if (!_disposed) _events.add(SyncEvent.pushCompleted);
  }

  /// Entities with due work, oldest-first (drives FIFO-per-entity order).
  /// Includes `failed` rows whose backoff has expired (they re-enter the
  /// queue); `dead_letter` rows are never auto-retried.
  Future<List<String>> _pendingEntities() async {
    final now = _nowMs();
    final rows = await _db.customSelect(
      'SELECT entity FROM sync_queue '
      "WHERE tenant_id = ? AND sync_status IN ('pending','failed') "
      'AND (next_retry_at IS NULL OR next_retry_at <= ?) '
      'GROUP BY entity ORDER BY MIN(created_at)',
      variables: [
        Variable.withString(_tenantId),
        Variable.withInt(now),
      ],
    ).get();
    return rows.map((r) => (r.data['entity'] ?? '') as String).toList();
  }

  /// Atomically claim up to [_claimBatchSize] due rows for [entity]
  /// (`pending`, plus `failed` rows whose backoff expired), stamping a
  /// 10-minute lease in `next_retry_at` (crash-safety, see [start]).
  Future<void> _claimBatch(String entity) async {
    final now = _nowMs();
    final leaseUntil = now + _claimLeaseMs;
    await _db.customUpdate(
      'UPDATE sync_queue SET sync_status = ?, next_retry_at = ? '
      'WHERE operation_id IN ('
      '  SELECT operation_id FROM sync_queue '
      '  WHERE tenant_id = ? AND entity = ? '
      "  AND sync_status IN ('pending','failed') "
      '  AND (next_retry_at IS NULL OR next_retry_at <= ?) '
      '  ORDER BY created_at LIMIT ?'
      ')',
      variables: [
        Variable.withString('in_progress'),
        Variable.withInt(leaseUntil),
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withInt(now),
        Variable.withInt(_claimBatchSize),
      ],
    );
  }

  Future<List<_QueueRow>> _claimedRows(String entity) async {
    final rows = await _db.customSelect(
      'SELECT * FROM sync_queue '
      "WHERE tenant_id = ? AND entity = ? AND sync_status = 'in_progress' "
      'ORDER BY created_at',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(entity),
      ],
    ).get();
    return rows.map((r) => _QueueRow.fromData(r.data)).toList();
  }

  /// Reclaim rows whose claim lease expired (previous process died mid-push).
  Future<void> _reclaimStaleClaims() async {
    final now = _nowMs();
    await _db.customUpdate(
      'UPDATE sync_queue SET sync_status = ?, next_retry_at = NULL '
      "WHERE tenant_id = ? AND sync_status = 'in_progress' "
      'AND next_retry_at IS NOT NULL AND next_retry_at < ?',
      variables: [
        Variable.withString('pending'),
        Variable.withString(_tenantId),
        Variable.withInt(now),
      ],
    );
  }

  /// Push one claimed row through the `sync_apply` RPC.
  ///
  /// ORDERING RULE: file bytes must reach the bucket BEFORE any DB row
  /// referencing the future public URL is pushed. A queue row carrying a
  /// `_pending_upload_id` payload key is not releasable until its upload
  /// is done — the RPC must never see a URL the server cannot resolve yet.
  Future<void> _pushRow(_QueueRow row) async {
    final uploadId = row.payload['_pending_upload_id'];
    if (uploadId is String && uploadId.isNotEmpty) {
      if (!await _ensureUploadDone(uploadId)) {
        // Upload not complete: keep the row queued with backoff.
        await _recordFailure(row, 'pending upload not complete');
        return;
      }
    }
    Map<String, dynamic>? result;
    try {
      result = await _callSyncApply(
        operationId: row.operationId,
        entity: row.entity,
        entityId: row.entityId,
        baseRevision: row.baseRevision,
        payload: _rpcPayload(row),
        op: row.rpcOp,
      );
    } on SyncAuthException {
      // d6: 401/403 — the session is dead. Release the claim (don't leave
      // it in_progress), pause the queue, surface re-login; do NOT burn a
      // retry or dead-letter the row.
      await _releaseClaim(row);
      _onAuthExpired();
      return;
    } on SyncRpcMissingException {
      // REG-P2-035: migration 050 not applied — the RPC does not exist.
      // Release the claim (don't leave it in_progress), pause push,
      // surface maintenance; do NOT burn a retry or dead-letter the row.
      await _releaseClaim(row);
      _onServerOutdated();
      return;
    }
    if (result == null) {
      // Transport / timeout / went-offline: backoff, keep queued.
      await _recordFailure(row, 'transport error');
      return;
    }

    if (result['ok'] == true) {
      final newRev =
          (result['new_revision'] as num?)?.toInt() ?? row.baseRevision;
      await _markDone(row, newRev);
      return;
    }
    final reason = '${result['reason'] ?? 'unknown'}';
    if (reason == 'not_found' || reason == 'already_deleted') {
      // Row is gone remotely (deleted, or an update/delete for a missing
      // or already-tombstoned row): converge by dropping the local row
      // and completing the op.
      await _convergeRowDeleted(row);
      return;
    }
    if (_conflictReasons.contains(reason)) {
      await _handleConflict(row, result);
      return;
    }
    await _recordFailure(row, 'server: $reason');
  }

  /// Call the RPC via the injected transport. Returns the decoded JSONB
  /// map, or null on transport/timeout failure. Throws [SyncAuthException]
  /// on 401/403 (callers must NOT burn retries — see d6) and
  /// [SyncRpcMissingException] when the RPC does not exist server-side
  /// (migration 050 not applied — REG-P2-035; callers must NOT burn
  /// retries either).
  ///
  /// d5: the queue's `operation_id` is sent as `p_operation_id`; the
  /// server's `sync_apply_idempotent` (migration 050) dedupes on it and
  /// returns `already_applied: true` instead of re-applying a retried op.
  Future<Map<String, dynamic>?> _callSyncApply({
    required String operationId,
    required String entity,
    required String entityId,
    required int baseRevision,
    required Map<String, dynamic> payload,
    required String op, // insert | update | delete
  }) {
    return _transport.applyOp({
      'p_entity': entity,
      'p_entity_id': entityId,
      'p_base_revision': baseRevision,
      'p_payload': payload,
      'p_op': op,
      'p_operation_id': operationId,
    });
  }

  /// The payload actually sent to the RPC: engine-local metadata keys
  /// (everything starting with '_', e.g. `_pending_upload_id`) are
  /// stripped — the server must never see them.
  static Map<String, dynamic> _rpcPayload(_QueueRow row) {
    final payload = Map<String, dynamic>.from(row.payload);
    payload.removeWhere((k, _) => k.startsWith('_'));
    return payload;
  }

  /// Release a claim without recording a failure (d6: auth expired —
  /// the row goes back to `pending` untouched, retry count preserved).
  Future<void> _releaseClaim(_QueueRow row) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'pending', next_retry_at = NULL "
      'WHERE operation_id = ? AND tenant_id = ?',
      variables: [
        Variable.withString(row.operationId),
        Variable.withString(row.tenantId),
      ],
    );
  }

  /// d6: the server rejected us with 401/403. Pause the queue (no retry
  /// burn), notify the UI to prompt re-login. Idempotent.
  void _onAuthExpired() {
    if (_authPaused || _disposed) return;
    _authPaused = true;
    AppLogger().error('sync: auth expired — queue paused, re-login required',
        context: {'tenant_id': _tenantId});
    _events.add(SyncEvent.authExpired);
  }

  /// REG-P2-035: the server has no `sync_apply_idempotent` (404/PGRST202).
  /// Pause push (no retry burn), notify the UI to show a maintenance
  /// message. Idempotent.
  void _onServerOutdated() {
    if (_serverOutdated || _disposed) return;
    _serverOutdated = true;
    AppLogger().error(
        'sync: sync_apply_idempotent missing — migration 050 not applied, push paused',
        context: {'tenant_id': _tenantId});
    _events.add(SyncEvent.serverOutdated);
  }

  /// Ensures the storage upload behind [uploadId] has completed.
  ///
  /// Returns true when the `pending_uploads` row is missing or already
  /// `done` (nothing to wait for); performs the storage op
  /// (`upload`: `uploadBinary` with upsert; `delete`: `remove`) and marks
  /// the row `done` on success; on any error marks it `failed` with
  /// `retry_count + 1` and returns false.
  Future<bool> _ensureUploadDone(String uploadId) async {
    final rows = await _db.customSelect(
      'SELECT * FROM pending_uploads WHERE id = ? LIMIT 1',
      variables: [Variable.withString(uploadId)],
    ).get();
    if (rows.isEmpty) return true; // unknown upload: nothing to wait for
    final data = rows.first.data;
    if ('${data['status']}' == 'done') return true;

    final op = '${data['op']}';
    final bucket = '${data['bucket']}';
    final destPath = '${data['dest_path']}';
    final localPath = data['local_path'] as String?;
    try {
      if (op == 'upload') {
        if (localPath == null || localPath.isEmpty) {
          throw StateError('pending upload $uploadId has no local_path');
        }
        final bytes = await File(localPath).readAsBytes();
        await SupabaseService.client.storage.from(bucket).uploadBinary(
              destPath,
              bytes,
              fileOptions: const FileOptions(upsert: true),
            );
      } else if (op == 'delete') {
        await SupabaseService.client.storage.from(bucket).remove([destPath]);
      } else {
        throw StateError('unknown pending upload op: $op');
      }
      await _db.customUpdate(
        "UPDATE pending_uploads SET status = 'done', error = NULL "
        'WHERE id = ?',
        variables: [Variable.withString(uploadId)],
      );
      return true;
    } catch (e) {
      AppLogger().warning('SyncEngine._ensureUploadDone failed', error: e);
      final attempts = ((data['retry_count'] as num?)?.toInt() ?? 0) + 1;
      await _db.customUpdate(
        'UPDATE pending_uploads SET status = ?, retry_count = ?, error = ? '
        'WHERE id = ?',
        variables: [
          Variable.withString('failed'),
          Variable.withInt(attempts),
          Variable.withString('$e'),
          Variable.withString(uploadId),
        ],
      );
      return false;
    }
  }

  /// Success: mark the queue row done AND stamp the local envelope's
  /// `server_revision` in the SAME transaction (crash safety).
  Future<void> _markDone(_QueueRow row, int newRevision) async {
    final table = _localTables[row.entity];
    await _db.transaction(() async {
      await _completeQueueRow(row.operationId);
      if (table != null) {
        // Entities without a local table (e.g. 'fees') skip this step.
        await _db.customUpdate(
          'UPDATE $table SET server_revision = ? '
          'WHERE id = ? AND tenant_id = ?',
          variables: [
            Variable.withInt(newRevision),
            Variable.withString(row.entityId),
            Variable.withString(row.tenantId),
          ],
        );
      }
    });
  }

  Future<void> _completeQueueRow(String operationId) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'done', last_error = NULL, "
      'next_retry_at = NULL WHERE operation_id = ?',
      variables: [Variable.withString(operationId)],
    );
  }

  Future<void> _parkQueueRow(String operationId, String message) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'dead_letter', last_error = ?, "
      'next_retry_at = NULL WHERE operation_id = ?',
      variables: [
        Variable.withString(message),
        Variable.withString(operationId),
      ],
    );
  }

  /// Server reports the row gone: drop the local envelope row (if any)
  /// and complete the queue op — both sides converge on "deleted".
  Future<void> _convergeRowDeleted(_QueueRow row) async {
    final table = _localTables[row.entity];
    await _db.transaction(() async {
      if (table != null) {
        // customStatement takes raw values, not Variables.
        await _db.customStatement(
          'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
          [row.entityId, row.tenantId],
        );
      }
      await _completeQueueRow(row.operationId);
    });
  }

  /// Failure: exponential backoff — 5s, 10s, 20s, 40s — then dead_letter
  /// after the 5th failure. Dead letters are surfaced via
  /// `pendingSyncCountProvider`.
  Future<void> _recordFailure(_QueueRow row, String error) async {
    final failures = row.retryCount + 1;
    if (failures >= _maxRetries) {
      await _db.customUpdate(
        "UPDATE sync_queue SET sync_status = 'dead_letter', "
        'retry_count = ?, last_error = ?, next_retry_at = NULL '
        'WHERE operation_id = ?',
        variables: [
          Variable.withInt(failures),
          Variable.withString(error),
          Variable.withString(row.operationId),
        ],
      );
      return;
    }
    final delayMs = _baseBackoffMs * (1 << (failures - 1)); // 5s,10s,20s,40s
    final nextRetry = _nowMs() + delayMs;
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'failed', retry_count = ?, "
      'last_error = ?, next_retry_at = ? WHERE operation_id = ?',
      variables: [
        Variable.withInt(failures),
        Variable.withString(error),
        Variable.withInt(nextRetry),
        Variable.withString(row.operationId),
      ],
    );
  }

  /// d4: bounded outbox — delete `done` queue rows older than 7 days.
  /// Dead letters are NEVER auto-purged (they need explicit user action
  /// via the dead-letter review UI). Hygiene must not fail the sync.
  Future<void> _purgeDoneQueue() async {
    try {
      final cutoff = _nowMs() - const Duration(days: 7).inMilliseconds;
      await _db.customUpdate(
        'DELETE FROM sync_queue WHERE tenant_id = ? '
        "AND sync_status = 'done' AND created_at < ?",
        variables: [
          Variable.withString(_tenantId),
          Variable.withInt(cutoff),
        ],
      );
    } catch (e, st) {
      ErrorBoundary.logOnly(e, st, tag: 'sync/purgeDone');
    }
  }

  // ── conflict handling (mission §23, per 016_sync.sql) ─────────
  /// Conflict-resolution rules (mission §23, per 016_sync.sql):
  ///
  /// The RPC conflict payload is `{ok:false, reason, server_revision,
  /// server_row, financial}` where `financial` is authoritative (the
  /// server's own entity list). `server_revision` is the server row's
  /// current optimistic-concurrency `revision` (NOT `server_version`).
  ///
  /// FINANCIAL entities — on ANY conflict: write a `sync_conflicts` row
  /// and NEVER overwrite server data. The local row is left untouched
  /// (dirty-flagged for review via the conflict record); the queue row is
  /// parked as `dead_letter` so push never retries it automatically.
  ///
  /// NORMAL entities — d1: NEVER silently overwrite the user's local edit.
  ///   1. If the server row is confirmed gone (`deleted` reason, or a
  ///      confirmed-absent fetch) → converge: drop the local row, done.
  ///   2. If the server fetch FAILED (transient) → backoff and retry later;
  ///      the local row is NEVER deleted on a failed fetch (d2).
  ///   3. Otherwise (server newer, local newer, or tie) → park in
  ///      `sync_conflicts` for explicit user review ("Keep server" /
  ///      "Retry local"). The old auto-take-server path is removed: it
  ///      destroyed user edits with no record.
  ///   4. Local-newer rebase: one automatic rebase+retry is still attempted
  ///      (cheap, preserves the common "I edited right after you" case);
  ///      if it still conflicts → park for review.
  Future<void> _handleConflict(_QueueRow row, Map<String, dynamic> rpc) async {
    final reason = '${rpc['reason'] ?? 'conflict'}';
    final serverFinancial = rpc['financial'] == true;
    final isFinancial = isFinancialConflict(
        serverFinancialFlag: serverFinancial, entity: row.entity);
    Map<String, dynamic>? serverRow = rpc['server_row'] is Map
        ? Map<String, dynamic>.from(rpc['server_row'] as Map)
        : null;
    final serverRevision = (rpc['server_revision'] as num?)?.toInt() ?? 0;

    if (isFinancial) {
      await _db.transaction(() async {
        await _insertConflict(row, serverRow, serverRevision,
            reason: reason, financial: true);
        await _parkQueueRow(
            row.operationId, 'financial conflict — held for review');
      });
      return;
    }

    // ── normal entity ──
    // d2: the RPC's `deleted` reason is an EXPLICIT server statement.
    // A null server_row from the RPC is AMBIGUOUS — fetch to confirm.
    if (reason == 'deleted') {
      await _convergeRowDeleted(row);
      return;
    }
    // Resolve the effective server row: RPC-provided, or fetched.
    // (The `deleted`/absent/failed branches above all returned.)
    final Map<String, dynamic> effectiveServerRow;
    if (serverRow != null) {
      effectiveServerRow = serverRow;
    } else {
      switch (await _fetchServerRow(row)) {
        case ServerRowFound(:final row):
          effectiveServerRow = row;
        case ServerRowAbsent():
          // Server confirmed the row is gone → converge on deleted.
          await _convergeRowDeleted(row);
          return;
        case ServerRowFetchFailed():
          // d2: transient failure — backoff and retry later. NEVER delete
          // the local row on a failed fetch.
          await _recordFailure(row, 'conflict row fetch failed — retrying');
          return;
      }
    }

    final serverUpdatedAt = _parseTime(effectiveServerRow['updated_at']);
    final localUpdatedAt = _parseTime(row.payload['updated_at']) ??
        DateTime.fromMillisecondsSinceEpoch(row.createdAtMs, isUtc: true);

    // REG-P2-055: attendance marks merge deterministically (a single enum
    // value — see [decideAttendanceMerge]) instead of parking for review.
    // Only the local-wins case falls through to the generic rebase+retry
    // below; a retry that still conflicts parks for review as usual.
    if (row.entity == 'attendance') {
      final merge = decideAttendanceMerge(
        localStatus: '${row.payload['status'] ?? ''}',
        serverStatus: '${effectiveServerRow['status'] ?? ''}',
        localUpdatedAt: localUpdatedAt,
        serverUpdatedAt: serverUpdatedAt,
      );
      switch (merge) {
        case AttendanceMergeDecision.sameMark:
          // Both devices agree on the mark — converge, no conflict record.
          await _markDone(
              row, serverRevision > 0 ? serverRevision : row.baseRevision);
          return;
        case AttendanceMergeDecision.takeServer:
          // Server mark wins — apply it locally, complete the queued op.
          // The discarded local mark is logged (audit trail for the merge).
          AppLogger().info(
            'sync: attendance merge — server mark wins',
            context: {
              'tenant_id': _tenantId,
              'entity_id': row.entityId,
              'local_status': row.payload['status'],
              'server_status': effectiveServerRow['status'],
              'local_updated_at': row.payload['updated_at'],
              'server_updated_at': effectiveServerRow['updated_at'],
            },
          );
          await _db.transaction(() async {
            await _applyServerRow('attendance', effectiveServerRow);
            await _completeQueueRow(row.operationId);
          });
          return;
        case AttendanceMergeDecision.takeLocal:
          break; // fall through to the generic rebase+retry below
      }
    }

    final decision = decideNormalConflict(
        serverUpdatedAt: serverUpdatedAt, localUpdatedAt: localUpdatedAt);
    if (decision == NormalConflictDecision.takeServer) {
      // d1: server is newer — but the user's local edit is still real work.
      // Park for explicit review instead of silently overwriting.
      await _db.transaction(() async {
        await _insertConflict(row, effectiveServerRow, serverRevision,
            reason: 'server_newer', financial: false);
        await _parkQueueRow(
            row.operationId, 'server has a newer revision — held for review');
      });
      return;
    }

    // Local is newer (or tie) → rebase onto the fresh base_revision and
    // retry the RPC exactly once.
    Map<String, dynamic>? retry;
    try {
      retry = await _callSyncApply(
        operationId: row.operationId,
        entity: row.entity,
        entityId: row.entityId,
        baseRevision: serverRevision,
        payload: _rpcPayload(row),
        op: row.rpcOp,
      );
    } on SyncAuthException {
      _onAuthExpired();
      return;
    }
    if (retry != null && retry['ok'] == true) {
      final newRev = (retry['new_revision'] as num?)?.toInt() ?? serverRevision;
      await _markDone(row, newRev);
      return;
    }
    if (retry == null) {
      await _recordFailure(row, 'rebase transport error');
      return;
    }
    // Retry still rejected → park for human review.
    Map<String, dynamic>? latest = retry['server_row'] is Map
        ? Map<String, dynamic>.from(retry['server_row'] as Map)
        : null;
    if (latest == null) {
      switch (await _fetchServerRow(row)) {
        case ServerRowFound(:final row):
          latest = row;
        case ServerRowAbsent():
        case ServerRowFetchFailed():
          break; // park with a null server row; user still decides
      }
    }
    final latestRev =
        (retry['server_revision'] as num?)?.toInt() ?? serverRevision;
    await _db.transaction(() async {
      await _insertConflict(row, latest, latestRev,
          reason: 'conflict_after_rebase', financial: false);
      await _parkQueueRow(
          row.operationId, 'conflict persisted after rebase — held for review');
    });
  }

  /// Fetch the authoritative server row for a conflicted entity
  /// (fallback when the RPC omits `server_row`). Tri-state (d2): failures
  /// are distinguishable from confirmed absence.
  Future<ServerRowFetch> _fetchServerRow(_QueueRow row) async {
    final serverTable = _serverTables[row.entity];
    if (serverTable == null) return const ServerRowAbsent();
    return _transport.fetchRow(serverTable, row.tenantId, row.entityId);
  }

  /// Park a conflict for human review. Review metadata (`_op`, `_reason`,
  /// `_financial`, `_operation_id`) is encoded inside `local_payload_json` —
  /// the sibling's table has no dedicated columns for it. `_operation_id`
  /// lets "Keep server" complete exactly the conflicted op (d3).
  Future<void> _insertConflict(
    _QueueRow row,
    Map<String, dynamic>? serverRow,
    int serverRevision, {
    required String reason,
    required bool financial,
  }) async {
    final localWithMeta = {
      ...row.payload,
      '_op': row.operation,
      '_reason': reason,
      '_financial': financial,
      '_operation_id': row.operationId,
    };
    final cs = _ColSet()
      ..add('tenant_id', row.tenantId)
      ..add('entity', row.entity)
      ..add('entity_id', row.entityId)
      ..add('local_payload_json', jsonEncode(localWithMeta))
      ..add(
          'server_payload_json', serverRow == null ? '' : jsonEncode(serverRow))
      ..add('server_revision', serverRevision)
      ..add('created_at', _nowMs())
      ..add('resolved', 0);
    await _db.customInsert(
      'INSERT INTO sync_conflicts (${cs.colList}) VALUES (${cs.holderList})',
      variables: cs.vars,
    );
  }

  // ── conflict review actions (used by conflict_review_screen.dart) ──

  Future<SyncConflict?> _getConflict(int id) async {
    final rows = await _db.customSelect(
      'SELECT * FROM sync_conflicts WHERE id = ? AND tenant_id = ? '
      'LIMIT 1',
      variables: [
        Variable.withInt(id),
        Variable.withString(_tenantId),
      ],
    ).get();
    if (rows.isEmpty) return null;
    return SyncConflict.fromRow(rows.first.data);
  }

  /// "Keep server": discard the local change, apply the fresh server row
  /// locally, resolve the conflict and complete the parked queue row.
  ///
  /// d3: completes ONLY the conflicted `operation_id` (stored as
  /// `_operation_id` in the conflict record). The old code marked every
  /// non-done queue row for the entity done, silently dropping newer user
  /// work queued after the conflict was parked.
  Future<void> resolveConflictKeepServer(int conflictId) async {
    final conflict = await _getConflict(conflictId);
    if (conflict == null || conflict.resolved) return;
    final serverTable = _serverTables[conflict.entity] ?? conflict.entity;
    Map<String, dynamic>? serverRow;
    try {
      switch (await _transport.fetchRow(
          serverTable, _tenantId, conflict.entityId)) {
        case ServerRowFound(:final row):
          serverRow = row;
        case ServerRowAbsent():
        case ServerRowFetchFailed():
          break; // treat as deleted below
      }
    } on SyncAuthException {
      _onAuthExpired();
      return;
    }
    final table = _localTables[conflict.entity];
    await _db.transaction(() async {
      if (table != null) {
        if (serverRow != null) {
          await _applyServerRow(conflict.entity, serverRow);
        } else {
          // Server row deleted remotely → drop the local row too.
          // customStatement takes raw values, not Variables.
          await _db.customStatement(
            'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
            [conflict.entityId, _tenantId],
          );
        }
      }
      await _completeConflictQueueRow(conflict);
      await _markConflictResolved(conflict, 'kept_server');
    });
    notifyLocalChange();
  }

  /// Complete the queue row(s) parked for [conflict] — and ONLY those.
  /// Prefers the exact `_operation_id` stored at park time; legacy rows
  /// without it fall back to `dead_letter` rows for the same entity_id
  /// (never pending/failed/in_progress — those are newer user work).
  Future<void> _completeConflictQueueRow(SyncConflict conflict) async {
    final opId = conflict.localPayload['_operation_id'];
    if (opId is String && opId.isNotEmpty) {
      await _db.customUpdate(
        "UPDATE sync_queue SET sync_status = 'done', last_error = NULL, "
        'next_retry_at = NULL WHERE operation_id = ? AND tenant_id = ?',
        variables: [
          Variable.withString(opId),
          Variable.withString(_tenantId),
        ],
      );
      return;
    }
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'done', last_error = NULL, "
      'next_retry_at = NULL '
      'WHERE tenant_id = ? AND entity = ? AND entity_id = ? '
      "AND sync_status = 'dead_letter'",
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(conflict.entity),
        Variable.withString(conflict.entityId),
      ],
    );
  }

  /// "Retry local as new revision": re-enqueue the local payload with a
  /// fresh base_revision. NON-FINANCIAL entities only — financial conflicts
  /// must be corrected through the finance reversal flow.
  Future<void> resolveConflictRetryLocal(int conflictId) async {
    final conflict = await _getConflict(conflictId);
    if (conflict == null || conflict.resolved) return;
    if (conflict.isFinancial) {
      throw StateError(
          'Financial entity ${conflict.entity}: corrections must go '
          'through the finance reversal flow, not sync retry.');
    }
    int freshBase = conflict.serverRevision;
    if (freshBase == 0) {
      final serverTable = _serverTables[conflict.entity] ?? conflict.entity;
      try {
        switch (await _transport.fetchRow(
            serverTable, _tenantId, conflict.entityId)) {
          case ServerRowFound(:final row):
            freshBase = (row['revision'] as num?)?.toInt() ?? 0;
          case ServerRowAbsent():
          case ServerRowFetchFailed():
            break; // keep 0
        }
      } on SyncAuthException {
        _onAuthExpired();
        return;
      }
    }
    await _db.transaction(() async {
      await SyncQueue.enqueue(
        _db,
        tenantId: _tenantId,
        entity: conflict.entity,
        entityId: conflict.entityId,
        operation: conflict.operation,
        payload: conflict.cleanLocalPayload,
        baseRevision: freshBase,
      );
      await _markConflictResolved(conflict, 'retried_local');
    });
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
  }

  Future<void> _markConflictResolved(
      SyncConflict conflict, String resolution) async {
    final local = Map<String, dynamic>.from(conflict.localPayload)
      ..['_resolution'] = resolution
      ..['_resolved_at'] = _nowMs();
    await _db.customUpdate(
      'UPDATE sync_conflicts SET resolved = 1, local_payload_json = ? '
      'WHERE id = ? AND tenant_id = ?',
      variables: [
        Variable.withString(jsonEncode(local)),
        Variable.withInt(conflict.id),
        Variable.withString(_tenantId),
      ],
    );
  }

  // ── dead-letter review (d7) ────────────────────────────────

  /// One `dead_letter` queue row for the review UI.
  /// (Defined here so the UI and providers share the shape.)
  Future<List<DeadLetter>> deadLetters() async {
    final rows = await _db.customSelect(
      'SELECT * FROM sync_queue WHERE tenant_id = ? '
      "AND sync_status = 'dead_letter' ORDER BY created_at DESC",
      variables: [Variable.withString(_tenantId)],
    ).get();
    return rows.map((r) => DeadLetter.fromData(r.data)).toList();
  }

  /// Retry one dead letter: reset to pending with a clean retry count and
  /// kick a sync. The wire idempotency (d5) makes this safe to press twice.
  Future<void> retryDeadLetter(String operationId) async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'pending', retry_count = 0, "
      'last_error = NULL, next_retry_at = NULL '
      'WHERE operation_id = ? AND tenant_id = ? '
      "AND sync_status = 'dead_letter'",
      variables: [
        Variable.withString(operationId),
        Variable.withString(_tenantId),
      ],
    );
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
  }

  /// Retry every dead letter for the tenant.
  Future<void> retryAllDeadLetters() async {
    await _db.customUpdate(
      "UPDATE sync_queue SET sync_status = 'pending', retry_count = 0, "
      'last_error = NULL, next_retry_at = NULL '
      "WHERE tenant_id = ? AND sync_status = 'dead_letter'",
      variables: [Variable.withString(_tenantId)],
    );
    notifyLocalChange();
    _fireAndForget(syncNow(), 'syncNow');
  }

  /// Permanently discard one dead letter (explicit user action only —
  /// dead letters are never auto-purged). The local envelope row is left
  /// untouched; only the queued op is dropped.
  Future<void> discardDeadLetter(String operationId) async {
    await _db.customUpdate(
      'DELETE FROM sync_queue WHERE operation_id = ? AND tenant_id = ? '
      "AND sync_status = 'dead_letter'",
      variables: [
        Variable.withString(operationId),
        Variable.withString(_tenantId),
      ],
    );
    notifyLocalChange();
  }

  // ── PULL ───────────────────────────────────────────────────

  /// Pull server changes per entity using `sync_state` watermarks.
  Future<void> pullOnce() async {
    if (_authPaused) return; // d6: session dead — wait for re-login
    if (!await _isOnline()) return;
    for (final entity in _pullEntities) {
      try {
        await _pullEntity(entity);
      } on SyncAuthException {
        // d6: pause the queue, surface re-login — don't swallow.
        _onAuthExpired();
        return;
      } catch (e, st) {
        // One entity's pull must not abort the others; the watermark only
        // advances inside the transaction that applied the rows.
        // Phase 7: classify + log through the error boundary (same UX).
        ErrorBoundary.handleErrorSimple(e, st, tag: 'sync/pull:$entity');
      }
    }
    if (!_disposed) _events.add(SyncEvent.pullCompleted);
  }

  Future<void> _pullEntity(String entity) async {
    final serverTable = _serverTables[entity]!;
    final startWm = await _getWatermark(entity);
    var liveMax = startWm;

    // Rows the pull side must not clobber: unpushed local work (any
    // non-done queue entry) or rows parked in unresolved conflicts.
    final protected = await _protectedEntityIds(entity);

    // Pass 1: live rows (deleted_at IS NULL), paged by server_version.
    var pages = 0;
    while (pages++ < _pullMaxPages) {
      final rows = await _transport.fetchLivePage(
        table: serverTable,
        tenantId: _tenantId,
        afterVersion: liveMax,
        limit: _pullPageSize,
      );
      if (rows.isEmpty) break;

      var pageMax = liveMax;
      await _db.transaction(() async {
        for (final r in rows) {
          final id = '${r['id']}';
          if (!protected.contains(id)) {
            await _applyServerRow(entity, r);
          }
          // The watermark advances over ALL fetched rows — even protected
          // ones, which converge via push/review. (Not advancing would
          // re-pull them forever against our own pending writes.)
          pageMax = max(pageMax, _serverVersionOf(r));
        }
        await _setWatermark(entity, pageMax);
      });
      liveMax = pageMax;
      if (rows.length < _pullPageSize) break;
    }

    // Pass 2: tombstones (deleted_at NOT NULL) since the ORIGINAL
    // watermark — interleaved versions are safe because deletes are
    // idempotent and the final watermark is max(live, tombstone).
    var tombMax = startWm;
    pages = 0;
    while (pages++ < _pullMaxPages) {
      final tombs = await _transport.fetchTombstonePage(
        table: serverTable,
        tenantId: _tenantId,
        afterVersion: tombMax,
        limit: _pullPageSize,
      );
      if (tombs.isEmpty) break;
      final table = _localTables[entity]!;
      await _db.transaction(() async {
        for (final t in tombs) {
          final id = '${t['id']}';
          if (!protected.contains(id)) {
            // customStatement takes raw values, not Variables.
            await _db.customStatement(
              'DELETE FROM $table WHERE id = ? AND tenant_id = ?',
              [id, _tenantId],
            );
          }
          tombMax = max(tombMax, _serverVersionOf(t));
        }
        await _setWatermark(entity, max(liveMax, tombMax));
      });
      if (tombs.length < _pullPageSize) break;
    }
  }

  /// Entity ids the pull side must not touch for [entity].
  Future<Set<String>> _protectedEntityIds(String entity) async {
    final rows = await _db.customSelect(
      'SELECT entity_id FROM sync_queue WHERE tenant_id = ? '
      "AND entity = ? AND sync_status <> 'done' "
      'UNION '
      'SELECT entity_id FROM sync_conflicts WHERE tenant_id = ? '
      'AND entity = ? AND resolved = 0',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(entity),
        Variable.withString(_tenantId),
        Variable.withString(entity),
      ],
    ).get();
    return rows.map((r) => '${r.data['entity_id']}').toSet();
  }

  Future<int> _getWatermark(String entity) async {
    final rows = await _db.customSelect(
      'SELECT last_server_version FROM sync_state '
      'WHERE entity = ? AND tenant_id = ? LIMIT 1',
      variables: [
        Variable.withString(entity),
        Variable.withString(_tenantId),
      ],
    ).get();
    if (rows.isEmpty) return 0;
    return (rows.first.data['last_server_version'] as num?)?.toInt() ?? 0;
  }

  Future<void> _setWatermark(String entity, int watermark) async {
    await _db.customInsert(
      'INSERT INTO sync_state '
      '(entity, tenant_id, last_server_version, last_pull_at) '
      'VALUES (?, ?, ?, ?) '
      'ON CONFLICT(entity, tenant_id) DO UPDATE SET '
      'last_server_version = excluded.last_server_version, '
      'last_pull_at = excluded.last_pull_at',
      variables: [
        Variable.withString(entity),
        Variable.withString(_tenantId),
        Variable.withInt(watermark),
        Variable.withInt(_nowMs()),
      ],
    );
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

  /// Apply a server row to the local envelope: indexed columns are
  /// best-effort hints (the `data` JSON is authoritative); the local
  /// `revision` counter is preserved; `updated_at`/`deleted_at` mirror the
  /// server's stamps (millis); `server_revision` records the server's
  /// optimistic `revision`.
  ///
  /// No-op for entities without a local table (e.g. `fees`).
  Future<void> _applyServerRow(String entity, Map<String, dynamic> row) async {
    final table = _localTables[entity];
    if (table == null) return;
    final id = '${row['id']}';
    final tenant = '${row['tenant_id'] ?? _tenantId}';
    final updatedMs =
        _parseTime(row['updated_at'])?.millisecondsSinceEpoch ?? _nowMs();
    final deletedRaw = row['deleted_at'];
    final deletedMs = deletedRaw == null
        ? null
        : _parseTime(deletedRaw)?.millisecondsSinceEpoch ?? _nowMs();
    await _writeEnvelope(
      _db,
      table: table,
      id: id,
      tenantId: tenant,
      indexed: _envelopeFor(entity, row),
      data: row,
      preserveServerRevision: false,
      includeDeletedAt: true,
      updatedAtMs: updatedMs,
      serverRevision: (row['revision'] as num?)?.toInt(),
      deletedAtMs: deletedMs,
    );
  }

  /// Best-effort extraction of a table's indexed envelope columns from a
  /// server row. Missing/unknown keys become NULL — the `data` JSON stays
  /// the source of truth, these columns only accelerate local queries.
  static Map<String, Object?> _envelopeFor(
      String entity, Map<String, dynamic> row) {
    Object? pick(List<String> keys) {
      for (final k in keys) {
        if (row[k] != null) return row[k];
      }
      return null;
    }

    switch (entity) {
      case 'students':
        return {
          'name': row['name'],
          'roll_no': row['roll_no'],
          'class_id': row['class_id'],
        };
      case 'classes':
        return {
          'name': row['name'],
          'darja_id': row['darja_id'],
        };
      case 'darjas':
        return {
          'name': row['name'],
        };
      case 'attendance':
        return {
          'student_id': row['student_id'],
          'class_id': row['class_id'],
          'date': row['date'],
          'status': row['status'],
        };
      case 'invoices':
        return {
          'student_id': row['student_id'],
          'status': row['status'],
          'total': pick(['total', 'amount_due', 'grand_total']),
        };
      case 'payments':
        return {
          'student_id': row['student_id'],
          'invoice_id': row['invoice_id'],
          'amount': pick(['amount', 'amount_paid']),
        };
      case 'exams':
        return {
          'name': row['name'],
          'class_id': row['class_id'],
        };
      case 'results':
        return {
          'exam_id': row['exam_id'],
          'student_id': row['student_id'],
          'marks': pick(['marks_obtained', 'marks']),
        };
      case 'announcements':
        return {
          'title': row['title'],
          'audience': pick(['audience', 'target']),
        };
      default:
        return const {};
    }
  }

  // ── small helpers ──────────────────────────────────────────

  /// Server `server_version` (BIGINT pull watermark).
  static int _serverVersionOf(Map<String, dynamic> row) =>
      (row['server_version'] as num?)?.toInt() ?? 0;

  static DateTime? _parseTime(dynamic v) {
    if (v == null) return null;
    if (v is int) {
      // Epoch millis (defensive: some payloads may already be numeric).
      return DateTime.fromMillisecondsSinceEpoch(v, isUtc: true);
    }
    try {
      return DateTime.parse('$v');
    } catch (e) {
      AppLogger().warning('SyncEngine._parseTime failed', error: e);
      return null;
    }
  }
}

part of 'sync_engine.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from sync_engine.dart; behaviour unchanged.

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

/// PERF-H2 bound: at most this many 25-row claim batches per entity
/// per sync cycle (500 rows); the next cycle continues the backlog.
const int _maxClaimBatchesPerCycle = 20;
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
  /// SQLite rowid — the exact insertion order of the queue. `created_at`
  /// is only millisecond-resolution, so chained ops enqueued in the same
  /// millisecond cannot be ordered by it; re-basing (SYNC-C2) keys off
  /// this instead. 0 when the SELECT did not project it.
  final int rowId;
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
    this.rowId = 0,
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
        rowId: (d['_rowid'] as num?)?.toInt() ?? 0,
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

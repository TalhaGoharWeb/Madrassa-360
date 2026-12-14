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
  // Sweep W2: fee vouchers move money exactly like invoices; the
  // server list gains 'fees' in migration 090. The one exception is
  // the already_exists upsert rebase (fee_repository enqueues every
  // upsert as create) — see _handleConflict.
  'fees',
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
  // Wave F: 'refunds'/'discounts'/'scholarships' deliberately absent —
  // their local Drift tables were dropped in schema v3, so mapping
  // them here made _markDone UPDATE a non-existent table and abort
  // every sync cycle. Queued ops for them are parked honestly by
  // pushOnce (see [_legacyParkedEntities]).
  'invoice_items': 'invoice_items',
};

/// Wave F (legacy wedge): entities whose local tables were dropped
/// (Drift v3) but which an old install may still have queued ops for.
/// Such an op can never converge locally; pushing it blind would
/// apply a possibly years-stale financial payload, and the old code
/// threw on the missing table and aborted EVERY cycle permanently.
/// pushOnce parks them as dead letters with a visible reason —
/// never silently deleted, never auto-applied.
const Set<String> _legacyParkedEntities = {
  'refunds',
  'discounts',
  'scholarships',
};

/// Entities push knows how to apply: every server-table entity plus
/// 'fees' (RPC-whitelisted, no local table). Anything else queued
/// (e.g. written by a newer app, then downgraded) is parked like a
/// legacy op instead of being sent to an RPC that cannot know it.
bool _isKnownPushEntity(String entity) =>
    entity == 'fees' || _serverTables.containsKey(entity);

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
/// SYNC-H4 (Wave D): pull used to cover only 9 entities. Staff,
/// library and finance envelopes were write-cache only, so a second
/// device (or a direct-module edit) never refreshed them — and the
/// next local edit pushed the STALE full-row envelope over newer
/// server work. The old comment claimed these tables might lack
/// `server_version`; migration 016 adds it (plus `revision` /
/// `deleted_at`) to all 26 sync tables, staff/library/finance
/// included, so there IS a watermark to pull against. The real gap
/// was that direct PostgREST UPDATEs never re-stamped
/// `server_version` (only INSERT trigger + sync_apply did), so
/// direct edits were invisible to pull — migration 086 adds a
/// BEFORE UPDATE stamp trigger on every sync table. Until 086 is
/// applied, extending pull still converges inserts and sync_apply
/// writes; it cannot regress anything (protected-row + stale-
/// revision guards in sync_pull.dart).
///
/// 'refunds'/'discounts'/'scholarships' stay out: their local tables
/// were dropped in Drift v3 (no envelope to pull into).
const List<String> _pullEntities = [
  'darjas',
  'classes',
  'darja_sections',
  'students',
  'staff',
  'attendance',
  'exams',
  'results',
  'announcements',
  'library_books',
  'book_issues',
  'accounts',
  'invoices',
  'invoice_items',
  'payments',
  'transactions',
  'income',
  'expenses',
];

/// SYNC-H3 (Wave D): FK dependency rank per queue entity — parents
/// push before dependents. Push used to order entities by oldest
/// queued row only, so e.g. a payment could reach the server before
/// its invoice/student, hit a foreign-key violation, burn all 5
/// retries and dead-letter even though the parent was queued right
/// behind it. Ranks follow the FK graph in the migration chain
/// (014 finance, 006 academic, 076 library): darjas → classes
/// (darja_id) → students (class_id) → attendance/exams/invoices →
/// invoice_items/payments (invoice_id) → refunds (payment_id);
/// accounts before transactions/income/expenses (account_id).
/// Unknown entities rank last (they still push; the FK-defer path
/// in sync_push.dart covers ordering this table cannot know).
const Map<String, int> _entityDependencyRank = {
  'darjas': 0,
  'accounts': 0,
  'library_books': 0,
  'staff': 0,
  'announcements': 0,
  'classes': 1, // darja_id → darjas
  'darja_sections': 1, // darja_id → darjas
  'students': 2, // class_id → classes
  'attendance': 3, // student_id + class_id
  'exams': 3, // class_id
  'invoices': 3, // student_id
  'fees': 3, // student_id
  'discounts': 3, // student_id
  'scholarships': 3, // student_id
  'book_issues': 3, // book_id + student_id
  'results': 4, // exam_id + student_id
  'invoice_items': 4, // invoice_id
  'payments': 4, // invoice_id + student_id + account_id
  'transactions': 4, // account_id
  'income': 4, // account_id
  'expenses': 4, // account_id
  'refunds': 5, // payment_id + invoice_id
};

/// Order [entities] parents-first by [_entityDependencyRank],
/// preserving the input (oldest-queued-first) order within a rank.
/// Pure for testing.
@visibleForTesting
List<String> orderEntitiesByDependency(List<String> entities) {
  final indexed = entities.asMap().entries.toList()
    ..sort((a, b) {
      final ra = _entityDependencyRank[a.value] ?? 99;
      final rb = _entityDependencyRank[b.value] ?? 99;
      if (ra != rb) return ra.compareTo(rb);
      return a.key.compareTo(b.key);
    });
  return [for (final e in indexed) e.value];
}

/// Wave G (NEW-H2): [_pullEntities] grouped by dependency rank,
/// groups in ascending rank order, input order preserved within a
/// group. Pull runs groups sequentially (a parent entity fully
/// lands before any dependent starts — the ordering the old
/// serial loop guaranteed) and entities within a group
/// concurrently (bounded by [_pullConcurrency]). Entities in one
/// group have no FK relationship with each other by construction
/// of [_entityDependencyRank]. Pure for testing.
@visibleForTesting
List<List<String>> pullEntityRankGroups() {
  final byRank = <int, List<String>>{};
  for (final entity in _pullEntities) {
    byRank
        .putIfAbsent(_entityDependencyRank[entity] ?? 99, () => [])
        .add(entity);
  }
  final ranks = byRank.keys.toList()..sort();
  return [for (final rank in ranks) byRank[rank]!];
}

/// True when a sync_apply outcome means "a foreign-key parent row is
/// not on the server yet" (SYNC-H3). Migration 086's wrapper returns
/// reason `fk_parent_missing` without recording the operation as
/// applied; the transport also maps a raw PostgREST 23503 to the
/// same reason so pre-086 servers behave identically. Such failures
/// must NOT burn retries while the parent is still queued locally.
@visibleForTesting
bool isFkParentMissingReason(String reason) =>
    reason == 'fk_parent_missing' || reason == 'foreign_key_violation';

/// Sweep W2: FK column → parent queue entity. The FK-defer check
/// used to match ANY string payload value against queued entity_ids,
/// so an unrelated queued row whose id happened to equal e.g. a
/// phone number / roll number / free-text field kept a genuinely
/// broken op deferring (and an honest failure was masked as
/// "waiting for parent"). Only values under a known FK column, and
/// only queued rows of the matching parent entity, count.
const Map<String, String> fkColumnParentEntity = {
  'student_id': 'students',
  'class_id': 'classes',
  'darja_id': 'darjas',
  'section_id': 'darja_sections',
  'darja_section_id': 'darja_sections',
  'exam_id': 'exams',
  'invoice_id': 'invoices',
  'payment_id': 'payments',
  'fee_id': 'fees',
  'account_id': 'accounts',
  'book_id': 'library_books',
  'staff_id': 'staff',
  'teacher_id': 'staff',
};

/// (parentEntity, parentId) pairs a payload references through known
/// FK columns. Pure for testing.
@visibleForTesting
List<(String, String)> fkParentRefs(Map<String, dynamic> payload) => [
      for (final e in payload.entries)
        if (fkColumnParentEntity[e.key] != null &&
            e.value is String &&
            (e.value as String).isNotEmpty)
          (fkColumnParentEntity[e.key]!, e.value as String),
    ];

/// Sweep W2: `forbidden:*` outcomes (not_member, missing_permission,
/// scope, manual-ledger guards, …) are a permission/validation
/// state of THIS op — retrying cannot change the answer, and it is
/// not a dead session either. Push parks them immediately as dead
/// letters with an Urdu permission reason instead of burning the
/// retry budget or pausing the whole queue for re-login.
@visibleForTesting
bool isForbiddenReason(String reason) =>
    reason == 'forbidden' || reason.startsWith('forbidden:');

/// Sweep W2: non-retryable malformed-payload outcome (22P02).
@visibleForTesting
bool isInvalidInputReason(String reason) => reason.startsWith('invalid_input');

/// SYNC-H5 (Wave D) pull merge: the server row wins for every key it
/// carries (including explicit nulls — a cleared field stays
/// cleared), but keys present ONLY in the local envelope are
/// preserved. Those are fields this device knows and the server row
/// does not: 071 admission fields / 074 custom_values written by a
/// newer app against an older server schema, or local-only metadata.
/// Replacing the envelope wholesale (the old behaviour) silently
/// dropped them on every pull. Pure for testing.
@visibleForTesting
Map<String, dynamic> mergePulledRow({
  required Map<String, dynamic>? localData,
  required Map<String, dynamic> serverRow,
}) {
  if (localData == null || localData.isEmpty) {
    return Map<String, dynamic>.from(serverRow);
  }
  return {
    for (final e in localData.entries)
      if (!serverRow.containsKey(e.key)) e.key: e.value,
    ...serverRow,
  };
}

/// Decision for a NORMAL (non-financial) entity conflict once the server
/// row is known to exist. Mirrors the branch inside
/// [SyncEngine._handleConflict]; extracted for unit testing.
///
/// `takeServer` is a historical name: the engine PARKS the conflict for
/// explicit review (d1) rather than applying the server row silently.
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

/// Wave C (clock-skew LWW): how far a timestamp may sit in the future
/// (after clock correction) before it is treated as untrusted. Covers
/// RPC latency + small clock drift between edit and push.
const Duration _clockTrustTolerance = Duration(minutes: 5);

/// Correct a client-clock timestamp onto the server's clock.
///
/// The server row's `updated_at` is server-stamped (046), while the
/// local payload's `updated_at` comes from the device clock — comparing
/// them raw let a device set hours ahead "win" every conflict and
/// full-row-overwrite newer server work. Migration 084 makes
/// `sync_apply_idempotent` return `server_time`; with the device's
/// `localNow` sampled at the same moment, the offset
/// `localNow - serverNow` is the device clock error, and subtracting it
/// puts the local edit time on the server clock (assuming the offset
/// was the same when the edit was made — true for a mis-set clock,
/// which is the failure mode that matters).
///
/// Returns null when the comparison cannot be trusted: no server time
/// (pre-084 server), a missing local timestamp, or a corrected local
/// time still in the future beyond [_clockTrustTolerance] (clock was
/// changed between edit and push, or the payload time is fabricated).
/// Callers must park for review on null — never auto-overwrite.
@visibleForTesting
DateTime? correctLocalTime({
  required DateTime? localUpdatedAt,
  required DateTime? serverNow,
  required DateTime? localNow,
}) {
  if (localUpdatedAt == null || serverNow == null || localNow == null) {
    return null;
  }
  final corrected = localUpdatedAt.subtract(localNow.difference(serverNow));
  if (corrected.isAfter(serverNow.add(_clockTrustTolerance))) return null;
  return corrected;
}

/// Pure decision rule for normal-entity conflicts. Mirrors the branch
/// inside [SyncEngine._handleConflict]; extracted for unit testing.
///
/// Revision is the authority that a conflict exists at all (the server
/// revision moved past our base — someone else edited). Auto-rebase
/// (full-row overwrite of their edit) is allowed ONLY when the local
/// edit provably happened after the server edit on the SERVER clock:
/// both timestamps present, server time known (084), corrected local
/// strictly after server. Server-newer, tied, unknown, or untrusted
/// timestamps all park for explicit review.
@visibleForTesting
NormalConflictDecision decideNormalConflict({
  required DateTime? serverUpdatedAt,
  required DateTime? localUpdatedAt,
  DateTime? serverNow,
  DateTime? localNow,
}) {
  final corrected = correctLocalTime(
    localUpdatedAt: localUpdatedAt,
    serverNow: serverNow,
    localNow: localNow,
  );
  if (corrected == null || serverUpdatedAt == null) {
    return NormalConflictDecision.takeServer; // park for review
  }
  if (serverNow != null &&
      serverUpdatedAt.isAfter(serverNow.add(_clockTrustTolerance))) {
    return NormalConflictDecision.takeServer; // untrusted server stamp
  }
  return corrected.isAfter(serverUpdatedAt)
      ? NormalConflictDecision.rebaseAndRetry
      : NormalConflictDecision.takeServer;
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
///   * different status → the latest edit wins ON THE SERVER CLOCK
///     (Wave C: local time corrected via [correctLocalTime]); a tie,
///     unknown, or untrusted timestamp → [AttendanceMergeDecision.parkForReview]
///     instead of guessing with a possibly skewed device clock;
///   * the local-wins case still goes through the normal rebase+retry
///     once — only a retry that STILL conflicts parks in `sync_conflicts`
///     for the review UI (see [SyncEngine._handleConflict]).
///
/// This is a deliberate, documented exception to the d1 rule ("never
/// silently overwrite the user's local edit"): the only thing a merge can
/// discard is one enum value, and the discarded mark is logged (both
/// statuses + both timestamps) so the merge stays auditable.
enum AttendanceMergeDecision { sameMark, takeServer, takeLocal, parkForReview }

/// Pure merge rule for attendance conflicts. Mirrors the branch inside
/// [SyncEngine._handleConflict]; extracted for unit testing.
@visibleForTesting
AttendanceMergeDecision decideAttendanceMerge({
  required String localStatus,
  required String serverStatus,
  required DateTime? localUpdatedAt,
  required DateTime? serverUpdatedAt,
  DateTime? serverNow,
  DateTime? localNow,
}) {
  if (localStatus.trim().toLowerCase() == serverStatus.trim().toLowerCase()) {
    return AttendanceMergeDecision.sameMark;
  }
  final corrected = correctLocalTime(
    localUpdatedAt: localUpdatedAt,
    serverNow: serverNow,
    localNow: localNow,
  );
  if (corrected == null || serverUpdatedAt == null) {
    return AttendanceMergeDecision.parkForReview;
  }
  if (serverNow != null &&
      serverUpdatedAt.isAfter(serverNow.add(_clockTrustTolerance))) {
    return AttendanceMergeDecision.parkForReview;
  }
  if (corrected.isAfter(serverUpdatedAt)) {
    return AttendanceMergeDecision.takeLocal;
  }
  if (serverUpdatedAt.isAfter(corrected)) {
    return AttendanceMergeDecision.takeServer;
  }
  return AttendanceMergeDecision.parkForReview; // exact tie: do not guess
}

/// Queue ops that count as conflicts from the RPC.
const Set<String> _conflictReasons = {'conflict', 'already_exists', 'deleted'};

const int _claimBatchSize = 25;

/// PERF-H2 bound: at most this many 25-row claim batches per entity
/// per sync cycle (500 rows); the next cycle continues the backlog.
const int _maxClaimBatchesPerCycle = 20;

/// Wave F (N3): failure budget before dead-lettering. Was 5 with a
/// 5s base — delays 2.5–40s, so ~75 seconds of bad network killed
/// the whole queue and the 10-minute cap in [backoffDelayMs] was
/// dead code (unreachable below failure 8). 10 failures walk the
/// full curve (5s→10m cap) over roughly half an hour, so a network
/// outage or server restart is ridden out instead of dead-lettered.
const int _maxRetries = 10;
const int _baseBackoffMs = 5000;

/// Wave C: claim lease shortened 10min → 2min, kept alive by a 30s
/// heartbeat while a batch is actually pushing (sync_push.dart). A
/// process death mid-push now strands rows for at most ~2 minutes
/// (reclaimed at the next push cycle), not 10.
const int _claimLeaseMs = 2 * 60 * 1000;
const int _claimHeartbeatMs = 30 * 1000;
const int _pullPageSize = 500;
const int _pullMaxPages = 20;

/// Wave G (NEW-H2): entities pulled concurrently within one
/// dependency-rank group. An idle cycle used to be 18 entities ×
/// (live + tombstone) = 36 SEQUENTIAL requests (~11 s at 300 ms
/// RTT, every 5 min), and first-sync convergence paid the same
/// serial RTT per page. Fetches now overlap (bounded here so a
/// madrasa-wide reconnect does not stampede PostgREST); local DB
/// applies stay serialized (see _withPullDb in sync_pull.dart)
/// and rank groups stay sequential, so parents still land before
/// dependents and Wave F watermark semantics are unchanged.
const int _pullConcurrency = 6;

const _uuid = Uuid();

/// Milliseconds since epoch, UTC — the timestamp format of the local DB.
int _nowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

/// Wave C (backoff jitter/escalation): exponential base 5s×2^(n-1),
/// capped at 10 minutes, with full-range jitter on the top half
/// ([jitterFraction] 0..1 → delay in [base/2, base]). Without jitter,
/// every device that failed together (server blip, madrasa-wide
/// reconnect) retried in lockstep. Pure for testing; the engine passes
/// a Random fraction.
@visibleForTesting
int backoffDelayMs(int failures, double jitterFraction) {
  final exp = failures < 1 ? 0 : failures - 1;
  var base = _baseBackoffMs * (1 << exp);
  const capMs = 10 * 60 * 1000;
  if (base > capMs) base = capMs;
  final f = jitterFraction.clamp(0.0, 1.0);
  return (base ~/ 2) + ((base - base ~/ 2) * f).round();
}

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
  const SyncRpcMissingException([
    this.message = 'sync_apply_idempotent not found on server',
  ]);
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
      // Wave F (N3): auth/permission rejections arrive as
      // PostgrestException, not AuthException — PGRST301 (JWT
      // expired), 401/403, 42501 (RLS / not authenticated /
      // permission required). The old code returned null (transport
      // failure), so an expired session burned every queued op's
      // retries and dead-lettered the queue in ~75s. These are a
      // session/permission state, not a per-op failure: pause the
      // queue (SyncAuthException → re-login surface), burn nothing.
      if (isAuthOrPermissionError(e)) {
        throw const SyncAuthException();
      }
      // REG-P2-035: migration 050 not applied — the RPC does not exist.
      // PostgREST answers 404/PGRST202. This is a deployment state, not
      // a transient failure: surfacing it lets the engine pause push
      // instead of burning retries into dead_letters. Any other
      // PostgREST error stays a transport failure (null → backoff).
      if (isMissingFunctionError(e)) {
        throw const SyncRpcMissingException();
      }
      // SYNC-H3: a foreign-key violation means a parent row has not
      // reached the server yet — a deferrable ordering state, not a
      // transport failure. Surface it as a structured outcome so the
      // engine can wait for the queued parent instead of burning
      // retries into dead_letter. (Migration 086 returns the same
      // reason from inside the RPC; this covers pre-086 servers,
      // where the raised 23503 rolls the whole RPC back, so no
      // applied-op record can replay the failure.)
      if (isForeignKeyError(e)) {
        return {'ok': false, 'reason': 'fk_parent_missing'};
      }
      // Sweep W2: 22P02 (invalid_text_representation — e.g. an empty
      // string where a UUID belongs) can never succeed on retry; the
      // payload itself is malformed. Surface a structured
      // non-retryable reason so push parks it immediately with an
      // honest message instead of burning 10 retries as a phantom
      // "transport error".
      if (isInvalidInputError(e)) {
        return {'ok': false, 'reason': 'invalid_input:22P02'};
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

  /// True when [e] is Postgres SQLSTATE 23503 (foreign_key_violation)
  /// surfaced through PostgREST. Pure so tests can pin it.
  @visibleForTesting
  static bool isForeignKeyError(Object e) {
    if (e is! PostgrestException) return false;
    if (e.code == '23503') return true;
    return e.message.contains('violates foreign key constraint');
  }

  /// True when [e] is Postgres SQLSTATE 22P02
  /// (invalid_text_representation) — a malformed value in the
  /// payload (classically `''` for a UUID column). Non-retryable:
  /// the same payload fails identically forever. Pure for testing.
  @visibleForTesting
  static bool isInvalidInputError(Object e) {
    if (e is! PostgrestException) return false;
    if (e.code == '22P02') return true;
    return e.message.contains('invalid input syntax');
  }

  /// Wave F (N3): true when [e] is an auth/permission rejection —
  /// the session is expired/invalid or the caller lacks permission
  /// (PGRST301 JWT expired, HTTP 401/403, SQLSTATE 42501
  /// insufficient_privilege — RLS denials, 'not authenticated',
  /// 'mfa_required', 'x required' permission gates all raise it).
  /// Such errors must PAUSE the queue for re-login / permission
  /// review, never burn per-op retries into dead letters. Pure so
  /// tests can pin the classifier without a server.
  @visibleForTesting
  static bool isAuthOrPermissionError(Object e) {
    if (e is AuthException) return true;
    if (e is! PostgrestException) return false;
    const codes = {'PGRST301', 'PGRST302', '401', '403', '42501'};
    if (codes.contains(e.code)) return true;
    final m = e.message.toLowerCase();
    return m.contains('jwt expired') ||
        m.contains('jwt is expired') ||
        m.contains('not authenticated') ||
        m.contains('permission denied') ||
        m.contains('insufficient privilege');
  }

  /// Sweep W2 (#7): tri-state membership probe via
  /// `check_tenant_access` (038/049). Non-members get
  /// `{allowed:false, reason:'forbidden'}`; a missing tenant gives
  /// reason 'not_found' — both mean "not a member here" (false).
  /// Suspended/expired tenants still have members (true) — their
  /// sync outcomes are not the not_found conflation. Any failure is
  /// null (unknown), never a guess.
  Future<bool?> checkMembership(String tenantId) async {
    try {
      final raw = await SupabaseService.client.rpc('check_tenant_access',
          params: {'p_tenant_id': tenantId}).timeout(_timeout);
      if (raw is! Map) return null;
      final reason = '${raw['reason'] ?? ''}';
      if (raw['allowed'] == true) return true;
      if (reason == 'forbidden' || reason == 'not_found') return false;
      if (reason == 'suspended' || reason == 'expired') return true;
      return null;
    } catch (e) {
      AppLogger()
          .warning('SupabaseSyncTransport.checkMembership failed', error: e);
      return null;
    }
  }

  @override
  Future<ServerRowFetch> fetchRow(
    String table,
    String tenantId,
    String id,
  ) async {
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
    } on PostgrestException catch (e) {
      // Wave F (N3): an expired session here used to read as a
      // transient fetch failure and burn the conflicted op's
      // retries. Surface it as the auth pause it is; callers
      // already handle SyncAuthException.
      if (isAuthOrPermissionError(e)) {
        throw const SyncAuthException();
      }
      AppLogger().warning('SupabaseSyncTransport.fetchRow failed', error: e);
      return const ServerRowFetchFailed();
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
    } on PostgrestException catch (e) {
      // Wave F (N3): expired session / permission denial on pull
      // is the auth pause, not a generic pull failure.
      if (isAuthOrPermissionError(e)) {
        throw const SyncAuthException();
      }
      rethrow;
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
          // Sweep W2: deleted_at must ride along — a quarantined
          // tombstone payload without it replayed as a LIVE row and
          // resurrected a zombie envelope (see sync_pull.dart).
          .select('id, server_version, deleted_at')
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
    } on PostgrestException catch (e) {
      // Wave F (N3): expired session / permission denial on pull
      // is the auth pause, not a generic pull failure.
      if (isAuthOrPermissionError(e)) {
        throw const SyncAuthException();
      }
      rethrow;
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
        error: e,
      );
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
        error: e,
      );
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
        variables: [Variable.withString(id), Variable.withString(tenantId)],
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
    return enqueueAll(db, [
      QueueWrite(
        tenantId: tenantId,
        entity: entity,
        entityId: entityId,
        operation: operation,
        payload: payload,
        baseRevision: baseRevision,
      ),
    ]);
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
        variables: [Variable.withString(id), Variable.withString(tenantId)],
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
        variables: [Variable.withString(id), Variable.withString(tenantId)],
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

  /// Wave F: carried so the FK-defer path can count its own
  /// deferrals (encoded in the message) and park visibly after a
  /// cap instead of deferring silently forever.
  final String? lastError;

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
    this.lastError,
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
        lastError: d['last_error'] as String?,
      );

  Map<String, dynamic> get payload {
    try {
      return Map<String, dynamic>.from(jsonDecode(payloadJson) as Map);
    } catch (e) {
      AppLogger().warning(
        '_QueueRow.get payload: JSON decode failed, using fallback',
        error: e,
      );
      return const {};
    }
  }

  /// The RPC wants 'insert', the queue stores 'create'.
  String get rpcOp => operation == 'create' ? 'insert' : operation;
}

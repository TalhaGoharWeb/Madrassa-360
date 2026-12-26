/// فیس ریپوزیٹری
/// Fee Repository — QUEUE-FIRST (Phase 5 offline-first sync).
///
/// DOCUMENTED EXCEPTION: the sibling worker's Drift contract
/// (`lib/data/local/app_database.dart`) defines NO local `fees` table, so
/// reads cannot come from Drift. Until a `fees` table is added to the
/// contract, reads stay remote (Supabase) exactly as before. Writes,
/// however, are offline-safe: every write enqueues a `sync_queue` row
/// (entity `fees`) and opportunistically triggers [SyncEngine.syncNow];
/// the engine is the only writer to the server (via the `sync_apply` RPC).
/// Direct Supabase writes are FORBIDDEN in this repository.
///
/// Coordinator follow-up: add a `fees` Drift table (+ server `server_version`
/// / `deleted_at` columns) and this repository becomes fully local-first
/// with no signature changes.
///
/// Conflict policy for `fees`: FINANCIAL (sweep W2 — 'fees' joined
/// `financialEntities` client-side and the server list in migration
/// 090). A true revision conflict parks for review and never
/// overwrites server data.
///
/// Op classification: with no local `fees` table the repo cannot tell a new
/// fee from an existing one, so every upsert enqueues `create` (mapped to
/// `insert` by the engine). If the row already exists the RPC returns
/// `already_exists`, and the engine rebases onto the fresh base_revision
/// and retries as a revision-predicated update — exactly once. That
/// already_exists path is the upsert mechanism, not a conflict; only a
/// retry that still conflicts parks. `sync_apply` ignores
/// `base_revision` on insert, so this is safe.
///
/// Public method signatures are IDENTICAL to the previous implementation.

import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/observability/app_logger.dart';
import '../../core/utils/input_bounds.dart';
import '../../core/utils/json_parse.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../../data/local/app_database.dart' hide SyncQueue;
import '../../core/sync/sync_engine.dart';
import '../../core/services/supabase_service.dart';
import '../models/fee.dart';
import 'network_error.dart';
import '../models/finance.dart';

// ─────────────────────────────────────────────
// Idempotent payment result
// ─────────────────────────────────────────────

/// Result of [IFeeRepository.applyPayment].
///
/// Amounts are INTEGER PAISA (REG-P2-022): the server returns NUMERIC
/// rupees and the repository converts at this boundary
/// (`(rupees * 100).round()` — exact for 2-decimal values). No double
/// money crosses this class.
class FeePaymentResult {
  final String paymentId;
  final String receiptNumber;

  /// Server-minted, per-payment, tenant-scoped (FEE-YYYY-NNNNNN).
  /// Empty when [pending] — the receipt is minted on sync.
  final int newAmountPaid;
  final int newBalance;

  /// True when the idempotency key was already seen: the returned payment
  /// is the ORIGINAL, not a second charge.
  final bool wasDuplicate;

  /// True when offline: the payment is queued and will be applied by the
  /// sync engine (trigger mints the receipt + applies the atomic increment).
  final bool pending;

  /// True when the cumulative totals are UNKNOWN (REG-P3-066): the
  /// timeout-ambiguity probe found the payment but the fee row could
  /// not be fetched, so [newAmountPaid] / [newBalance] are 0 as
  /// "unknown", NOT as fact. Callers must keep the previously known
  /// totals (never display paid 0 / full remaining) when this is set.
  final bool totalsUnknown;

  const FeePaymentResult({
    required this.paymentId,
    required this.receiptNumber,
    required this.newAmountPaid,
    required this.newBalance,
    this.wasDuplicate = false,
    this.pending = false,
    this.totalsUnknown = false,
  });
}

// ─────────────────────────────────────────────
// Server aggregates (migration 082, PERF-C1)
// ─────────────────────────────────────────────

/// One top-pending row for the principal dashboard section.
class PendingFeeRow {
  PendingFeeRow({
    required this.studentName,
    required this.month,
    required double remaining,
    required this.status,
  }) : remainingPaisa = (remaining * 100).round();

  final String studentName;
  final String month;

  /// Paisa still owed (amount_due - amount_paid); rupees getter is
  /// display-only.
  final int remainingPaisa;
  double get remaining => remainingPaisa / 100;
  final FeeStatus status;

  factory PendingFeeRow.fromJson(Map<String, dynamic> j) => PendingFeeRow(
        studentName: jsonString(j['student_name'], 'طالب علم'),
        month: jsonString(j['month']),
        remaining: jsonPaisa(j['remaining']) / 100,
        status: FeeStatusX.fromString(jsonStringOrNull(j['status'])),
      );
}

/// One recently-paid fee row for the dashboard activity feed.
class RecentPaidFeeRow {
  RecentPaidFeeRow({
    required this.studentName,
    required double amountPaid,
    required this.paidDate,
    required this.updatedAt,
  }) : amountPaidPaisa = (amountPaid * 100).round();

  final String studentName;
  final int amountPaidPaisa;
  double get amountPaid => amountPaidPaisa / 100;
  final String? paidDate;
  final String? updatedAt;

  factory RecentPaidFeeRow.fromJson(Map<String, dynamic> j) => RecentPaidFeeRow(
        studentName: jsonString(j['student_name'], 'طالب علم'),
        amountPaid: jsonPaisa(j['amount_paid']) / 100,
        paidDate: jsonStringOrNull(j['paid_date']),
        updatedAt: jsonStringOrNull(j['updated_at']),
      );
}

/// Every fee number the dashboards/hub show, computed by the
/// `dashboard_fee_totals` RPC (082) in ONE bounded response —
/// replaces downloading the entire fee + payment history and
/// folding it on the phone (PERF-C1). Wire amounts are rupees;
/// stored as integer paisa (Wave H).
///
/// Truth rules (server-side, see migration): dues are
/// fees.amount_due - fees.amount_paid; collected amounts come only
/// from POSTED payments; soft-deleted rows never count.
class FeeAggregates {
  FeeAggregates({
    required double pending,
    required this.pendingCount,
    required double monthTarget,
    required double monthCollected,
    required double todayCollected,
    required double outstanding,
    required this.outstandingRecords,
    required this.overdueRecords,
    required this.summaryStudents,
    required this.summaryPaidCount,
    required this.summaryPendingCount,
    required double summaryTotalCollected,
    required double summaryTotalDue,
    required this.topPending,
    required this.recentPaid,
  })  : pendingPaisa = (pending * 100).round(),
        monthTargetPaisa = (monthTarget * 100).round(),
        monthCollectedPaisa = (monthCollected * 100).round(),
        todayCollectedPaisa = (todayCollected * 100).round(),
        outstandingPaisa = (outstanding * 100).round(),
        summaryTotalCollectedPaisa = (summaryTotalCollected * 100).round(),
        summaryTotalDuePaisa = (summaryTotalDue * 100).round();

  // Money stored as integer paisa (Wave H); rupees getters display-only.
  final int pendingPaisa;
  final int pendingCount;
  final int monthTargetPaisa;
  final int monthCollectedPaisa;
  final int todayCollectedPaisa;
  final int outstandingPaisa;
  final int outstandingRecords;
  final int overdueRecords;
  final int summaryStudents;
  final int summaryPaidCount;
  final int summaryPendingCount;
  final int summaryTotalCollectedPaisa;
  final int summaryTotalDuePaisa;
  final List<PendingFeeRow> topPending;
  final List<RecentPaidFeeRow> recentPaid;

  double get pending => pendingPaisa / 100;
  double get monthTarget => monthTargetPaisa / 100;
  double get monthCollected => monthCollectedPaisa / 100;
  double get todayCollected => todayCollectedPaisa / 100;
  double get outstanding => outstandingPaisa / 100;
  double get summaryTotalCollected => summaryTotalCollectedPaisa / 100;
  double get summaryTotalDue => summaryTotalDuePaisa / 100;

  factory FeeAggregates.fromJson(Map<String, dynamic> j) {
    double d(String k) => jsonPaisa(j[k]) / 100;
    int i(String k) => jsonInt(j[k]);
    List<Map<String, dynamic>> rows(String k) => [
          for (final r in (j[k] is List ? j[k] as List : const []))
            if (r is Map) Map<String, dynamic>.from(r),
        ];
    return FeeAggregates(
      pending: d('pending'),
      pendingCount: i('pending_count'),
      monthTarget: d('month_target'),
      monthCollected: d('month_collected'),
      todayCollected: d('today_collected'),
      outstanding: d('outstanding'),
      outstandingRecords: i('outstanding_records'),
      overdueRecords: i('overdue_records'),
      summaryStudents: i('summary_students'),
      summaryPaidCount: i('summary_paid_count'),
      summaryPendingCount: i('summary_pending_count'),
      summaryTotalCollected: d('summary_total_collected'),
      summaryTotalDue: d('summary_total_due'),
      topPending: rows('top_pending').map(PendingFeeRow.fromJson).toList(),
      recentPaid: rows('recent_paid').map(RecentPaidFeeRow.fromJson).toList(),
    );
  }
}

/// Fee-register window size (newest rows). Finance windows use
/// 200; the register is a search surface, so 500 — still one
/// PostgREST page, never a full-history download.
const feeRegisterLimit = 500;

/// Dues window size (oldest unpaid rows first — most urgent).
const outstandingFeesLimit = 500;

// ─────────────────────────────────────────────
// Interface
// ─────────────────────────────────────────────

abstract class IFeeRepository {
  /// Newest-window fee register (Wave G): at most
  /// [feeRegisterLimit] rows, newest first, plus hasMore. This
  /// replaced the full-history download (36k rows / 72 serial
  /// pages at scale, audit Area 3 PARTIAL C1). A non-empty
  /// [query] searches SERVER-side (student name / roll no /
  /// class name) so older rows stay findable; the result is
  /// still the newest bounded window of the matches.
  Future<BoundedList<Fee>> getFeeRegister({
    required String tenantId,
    String query = '',
    int limit = feeRegisterLimit,
  }) =>
      throw UnimplementedError('getFeeRegister');

  /// Register window items only — kept for callers that need a
  /// plain list. NEVER the full history any more (Wave G).
  Future<List<Fee>> getAllFees({required String tenantId});

  /// Dashboard/hub fee numbers from the `dashboard_fee_totals` RPC
  /// (082) — one bounded response, no fee history download.
  Future<FeeAggregates> getFeeAggregates({required String tenantId});

  /// Only rows that still owe money (amount_paid < amount_due).
  /// Live fees has no status column (082 lesson): ids come from
  /// the `outstanding_fee_ids` RPC (085), rows fetched by id.
  Future<List<Fee>> getOutstandingFees({required String tenantId});

  /// Oldest-first bounded dues window (Wave G) + hasMore. Exact
  /// dues totals come from [getFeeAggregates], never from folding
  /// this window.
  Future<BoundedList<Fee>> getOutstandingFeesWindow({
    required String tenantId,
    int limit = outstandingFeesLimit,
  }) =>
      throw UnimplementedError('getOutstandingFeesWindow');

  /// Newest [limit] fee rows (command-palette search window).
  Future<List<Fee>> getRecentFees({required String tenantId, int limit = 200});

  /// Total fees.amount_paid per student for [studentIds] only
  /// (installment progress baseline) — server aggregate RPC
  /// `fee_paid_totals_by_student` (085), one row per student.
  Future<Map<String, double>> getPaidTotalsByStudent(
    List<String> studentIds, {
    required String tenantId,
  });

  /// Worst fee status per student (`fee_status_by_student` RPC,
  /// 082) — one row per student, not per fee.
  Future<Map<String, FeeStatus>> getFeeStatusByStudent(
      {required String tenantId});
  Future<List<Fee>> getFeesByStudent(String studentId,
      {required String tenantId});

  /// [month] is in 'YYYY-MM' format, e.g. '2026-01'
  Future<List<Fee>> getFeesByMonth(String month, {required String tenantId});
  Future<Fee> upsertFee(Fee fee, {required String tenantId});
  Future<void> deleteFee(String id, {required String tenantId});

  /// Applies a payment atomically via the `fee_apply_payment` RPC.
  ///
  /// [amountPaisa] is integer paisa (e.g. 150000 = Rs 1,500). The server
  /// does `amount_paid = amount_paid + amount` in one statement — two
  /// concurrent collectors converge instead of erasing each other.
  ///
  /// [idempotencyKey] MUST be minted once per collection attempt by the
  /// caller and reused across every retry of that attempt (REG-P1-005):
  /// a retry with the same key returns the original payment
  /// (`wasDuplicate: true`), never a second charge. When omitted a fresh
  /// UUID v4 is generated — safe only for one-shot callers, never for a
  /// flow the user can retry.
  ///
  /// When offline, the payment is queued (entity `payments`, op `create`
  /// — the engine maps it to the RPC's `insert` at drain time — carrying
  /// `fee_id` + the idempotency key). The server trigger
  /// `trg_payments_fee_apply` mints the receipt and applies the atomic
  /// increment when the queue drains. Returns `pending: true`.
  /// [paymentMethod] is recorded in the OFFLINE payload only (REG-P3-052):
  /// the online `fee_apply_payment` RPC has no `p_method` parameter and
  /// migration 048 hardcodes `'cash'` server-side, so a non-cash method
  /// reaches the server only through the queued `payments` insert (which
  /// the trigger applies). Recording non-cash online needs a migration
  /// change — follow-up, not this client.
  Future<FeePaymentResult> applyPayment({
    required String feeId,
    required String studentId,
    required int amountPaisa,
    required String tenantId,
    String? idempotencyKey,
    PaymentMethod paymentMethod = PaymentMethod.cash,
  });
}

// ─────────────────────────────────────────────
// Queue-first implementation
// ─────────────────────────────────────────────

class LocalFeeRepository implements IFeeRepository {
  /// [client] is a test seam: production passes nothing and the global
  /// [SupabaseService.client] is used. Unit tests inject a fake client
  /// to prove the idempotency contract without a live database.
  LocalFeeRepository(this._db, this._engine, {SupabaseClient? client})
      : _clientOverride = client;

  final AppDatabase _db;

  /// Null when logged out / no active tenant — writes still enqueue
  /// locally and sync later; the opportunistic trigger is skipped.
  final SyncEngine? _engine;

  final SupabaseClient? _clientOverride;

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  // students → classes embed: Fee.fromJson parses
  // students.classes.name into studentClass; without the embed the
  // class was always '' and fee tiles led with a dangling dash
  // («- ستمبر 2026», phase 11).
  static const _select = '*, students!fees_student_id_fkey(name, roll_no, '
      'classes!students_class_id_fkey(name))';

  // ── Reads: REMOTE (documented exception — no local fees table) ──
  //
  // REG-P2-041 / PERF-H3: every list read pages with `.range()`
  // (fetchAllPages) — PostgREST's 1,000-row cap never truncates
  // silently. Soft-deleted rows are excluded: the server does not
  // hide tombstones, and a deleted fee must not count as dues.
  Future<List<Fee>> _fetchAllFees(
    Future<List<dynamic>> Function(int from, int to) fetchPage, {
    int? maxRows,
  }) =>
      fetchAllPages(fetchPage, Fee.fromJson, maxRows: maxRows);

  /// Rows of an aggregate RPC response in either shape: the
  /// legacy TABLE list (082/085) or the Wave-G JSONB object
  /// `{"rows": [...]}` (088 — a single scalar row, so PostgREST's
  /// 1,000-row cap cannot truncate it, audit NEW-H1). Parsing
  /// both keeps the client correct before AND after 088 applies.
  static List<Map<String, dynamic>> _rpcRows(Object? res) {
    final list = switch (res) {
      final List<dynamic> l => l,
      final Map<dynamic, dynamic> m =>
        (m['rows'] as List<dynamic>? ?? const []),
      _ => const [],
    };
    return [
      for (final row in list)
        if (row is Map<dynamic, dynamic>) Map<String, dynamic>.from(row),
    ];
  }

  @override
  Future<BoundedList<Fee>> getFeeRegister({
    required String tenantId,
    String query = '',
    int limit = feeRegisterLimit,
  }) async {
    final q = query.trim();
    List<String>? studentIds;
    if (q.isNotEmpty) {
      studentIds = await _searchStudentIds(q, tenantId: tenantId);
      if (studentIds.isEmpty) {
        return const BoundedList(<Fee>[], hasMore: false);
      }
    }
    return fetchBounded<Fee>(
      (from, to) {
        var query_ = _client
            .from('fees')
            .select(_select)
            .eq('tenant_id', tenantId)
            .isFilter('deleted_at', null);
        if (studentIds != null) {
          query_ = query_.inFilter('student_id', studentIds);
        }
        return query_
            .order('due_date', ascending: false)
            .order('id')
            .range(from, to);
      },
      Fee.fromJson,
      limit: limit,
    );
  }

  /// Server-side register search (Wave G): student ids whose
  /// name or roll number matches, plus every student of a class
  /// whose name matches — the three fields the register search
  /// always matched client-side, now without downloading the
  /// fee history to filter it. Each probe is bounded; ids are
  /// capped so the fees `in` filter stays a sane URL. Columns
  /// verified against the client/migration chain: students
  /// (id, tenant_id, name, roll_no, class_id, deleted_at),
  /// classes (id, tenant_id, name).
  Future<List<String>> _searchStudentIds(
    String q, {
    required String tenantId,
  }) async {
    // Escape LIKE wildcards in user input so '%' searches for a
    // literal percent, not everything.
    final pattern =
        '%${q.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    Future<List<dynamic>> probe(Future<List<dynamic>> Function() run) =>
        run().withNetworkTimeout();
    final results = await Future.wait([
      probe(() => _client
          .from('students')
          .select('id')
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .ilike('name', pattern)
          .order('id')
          .range(0, 199)),
      probe(() => _client
          .from('students')
          .select('id')
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .ilike('roll_no', pattern)
          .order('id')
          .range(0, 199)),
      probe(() => _client
          .from('classes')
          .select('id')
          .eq('tenant_id', tenantId)
          .ilike('name', pattern)
          .order('id')
          .range(0, 49)),
    ]);
    final ids = <String>{
      for (final row in [...results[0], ...results[1]])
        if (row is Map && row['id'] != null) '${row['id']}',
    };
    final classIds = <String>[
      for (final row in results[2])
        if (row is Map && row['id'] != null) '${row['id']}',
    ];
    if (classIds.isNotEmpty) {
      final rows = await _client
          .from('students')
          .select('id')
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .inFilter('class_id', classIds)
          .order('id')
          .range(0, 499)
          .withNetworkTimeout();
      ids.addAll([
        for (final row in rows)
          if (row['id'] != null) '${row['id']}',
      ]);
    }
    return ids.take(500).toList();
  }

  @override
  Future<List<Fee>> getAllFees({required String tenantId}) async =>
      (await getFeeRegister(tenantId: tenantId)).items;

  @override
  Future<FeeAggregates> getFeeAggregates({required String tenantId}) async {
    final now = DateTime.now();
    String ymd(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final res = await _client.rpc('dashboard_fee_totals', params: {
      'p_tenant_id': tenantId,
      'p_month': '${now.year}-${now.month.toString().padLeft(2, '0')}',
      'p_month_start': ymd(DateTime(now.year, now.month, 1)),
      'p_next_month_start': ymd(DateTime(now.year, now.month + 1, 1)),
      'p_today': ymd(now),
    }).withNetworkTimeout();
    return FeeAggregates.fromJson(Map<String, dynamic>.from(res as Map));
  }

  /// True when [e] means the 085 RPC is not deployed yet
  /// (PostgREST PGRST202 / PG 42883) — the pre-085 fallback path
  /// is then correct-but-slower, never wrong.
  static bool _rpcMissing(Object e) {
    final s = '$e';
    return s.contains('PGRST202') ||
        s.contains('42883') ||
        s.contains('Could not find the function');
  }

  @override
  Future<List<Fee>> getOutstandingFees({required String tenantId}) async =>
      (await getOutstandingFeesWindow(tenantId: tenantId)).items;

  @override
  Future<BoundedList<Fee>> getOutstandingFeesWindow({
    required String tenantId,
    int limit = outstandingFeesLimit,
  }) async {
    try {
      // 088: JSONB {"rows":[...]} — the id list itself can no
      // longer be truncated at 1,000 (NEW-H1). Only the oldest
      // limit ids are materialised as fee rows (Wave G window);
      // hasMore says honestly that more dues exist, and exact
      // totals come from dashboard_fee_totals.
      final res = await _client.rpc('outstanding_fee_ids', params: {
        'p_tenant_id': tenantId,
      }).withNetworkTimeout();
      final ids = <String>[
        for (final row in _rpcRows(res))
          if (row['fee_id'] != null) '${row['fee_id']}',
      ];
      final hasMore = ids.length > limit;
      final windowIds = hasMore ? ids.sublist(0, limit) : ids;
      // Fetch the window's rows in parallel id-chunks (bounded:
      // at most ceil(500/200) = 3 requests at the default limit).
      final chunks = <List<String>>[
        for (var i = 0; i < windowIds.length; i += 200)
          windowIds.sublist(
              i, i + 200 > windowIds.length ? windowIds.length : i + 200),
      ];
      final parts = await Future.wait([
        for (final chunk in chunks)
          _fetchAllFees((from, to) => _client
              .from('fees')
              .select(_select)
              .eq('tenant_id', tenantId)
              .isFilter('deleted_at', null)
              .inFilter('id', chunk)
              .order('due_date')
              .order('id')
              .range(from, to)),
      ]);
      final fees = [for (final part in parts) ...part]..sort((a, b) {
          final byDate = a.dueDate.compareTo(b.dueDate);
          return byDate != 0 ? byDate : a.id.compareTo(b.id);
        });
      return BoundedList(fees, hasMore: hasMore);
    } catch (e) {
      if (!_rpcMissing(e)) rethrow;
      AppLogger().warning('outstanding_fee_ids RPC missing (085 not applied) — '
          'falling back to paged scan + client filter');
    }
    // Pre-085 fallback: NO status filter (live fees has no such
    // column — the old inFilter('status', …) 400'd live). Page
    // oldest-first, keeping only rows still owing, and stop as
    // soon as the window (plus its hasMore sentinel) is full.
    final owing = <Fee>[];
    var offset = 0;
    while (owing.length <= limit) {
      final page = await _fetchFeePage(tenantId, offset);
      if (page.isEmpty) break;
      owing.addAll(page.where((f) => f.amountPaidPaisa < f.amountDuePaisa));
      if (page.length < pagedQueryPageSize) break;
      offset += pagedQueryPageSize;
    }
    final hasMore = owing.length > limit;
    return BoundedList(
      hasMore ? owing.sublist(0, limit) : owing,
      hasMore: hasMore,
    );
  }

  /// One oldest-first page of live fee rows (pre-085 fallback).
  Future<List<Fee>> _fetchFeePage(String tenantId, int offset) async {
    final rows = await _client
        .from('fees')
        .select(_select)
        .eq('tenant_id', tenantId)
        .isFilter('deleted_at', null)
        .order('due_date')
        .order('id')
        .range(offset, offset + pagedQueryPageSize - 1)
        .withNetworkTimeout();
    return [
      for (final row in rows)
        Fee.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<List<Fee>> getRecentFees(
      {required String tenantId, int limit = 200}) async {
    return _fetchAllFees(
      (from, to) => _client
          .from('fees')
          .select(_select)
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .order('due_date', ascending: false)
          .order('id')
          .range(from, to),
      maxRows: limit,
    );
  }

  @override
  Future<Map<String, double>> getPaidTotalsByStudent(
    List<String> studentIds, {
    required String tenantId,
  }) async {
    if (studentIds.isEmpty) return const {};
    try {
      // 085 server aggregate, 088 JSONB shape: one entry per
      // student instead of downloading every fee row. Chunked
      // at 1,000 ids (server input cap is 2,000) so a roster
      // past 1,000 students is never truncated or rejected;
      // chunks run in parallel (bounded by roster/1,000).
      final uniqueIds = studentIds.toSet().toList();
      final chunks = <List<String>>[
        for (var i = 0; i < uniqueIds.length; i += 1000)
          uniqueIds.sublist(
              i, i + 1000 > uniqueIds.length ? uniqueIds.length : i + 1000),
      ];
      final parts = await Future.wait([
        for (final chunk in chunks)
          _client.rpc('fee_paid_totals_by_student', params: {
            'p_tenant_id': tenantId,
            'p_student_ids': chunk,
          }).withNetworkTimeout(),
      ]);
      return {
        for (final res in parts)
          for (final row in _rpcRows(res))
            if (row['student_id'] != null)
              '${row['student_id']}': jsonDouble(row['total_paid']),
      };
    } catch (e) {
      if (!_rpcMissing(e)) rethrow;
      AppLogger()
          .warning('fee_paid_totals_by_student RPC missing (085 not applied) — '
              'falling back to paged client fold');
    }
    final uniqueIds = studentIds.toSet().toList();
    final rowParts = await Future.wait([
      for (var i = 0; i < uniqueIds.length; i += 500)
        fetchAllPages<Map<String, dynamic>>(
          (from, to) => _client
              .from('fees')
              .select('student_id, amount_paid')
              .eq('tenant_id', tenantId)
              .isFilter('deleted_at', null)
              .inFilter(
                  'student_id',
                  uniqueIds.sublist(i,
                      i + 500 > uniqueIds.length ? uniqueIds.length : i + 500))
              .order('id')
              .range(from, to),
          (row) => row,
        ),
    ]);
    final rows = [for (final part in rowParts) ...part];
    final totals = <String, double>{};
    for (final row in rows) {
      final id = jsonStringOrNull(row['student_id']);
      if (id == null) continue;
      totals[id] = (totals[id] ?? 0) + jsonDouble(row['amount_paid']);
    }
    return totals;
  }

  @override
  Future<Map<String, FeeStatus>> getFeeStatusByStudent(
      {required String tenantId}) async {
    final res = await _client.rpc('fee_status_by_student', params: {
      'p_tenant_id': tenantId,
    }).withNetworkTimeout();
    // 088 JSONB {"rows":[...]} (legacy TABLE list also parsed):
    // chips for >1,000 students can no longer be truncated.
    return {
      for (final row in _rpcRows(res))
        if (row['student_id'] != null)
          '${row['student_id']}':
              FeeStatusX.fromString(jsonStringOrNull(row['status'])),
    };
  }

  @override
  Future<List<Fee>> getFeesByStudent(String studentId,
      {required String tenantId}) async {
    return _fetchAllFees((from, to) => _client
        .from('fees')
        .select(_select)
        .eq('tenant_id', tenantId)
        .eq('student_id', studentId)
        .isFilter('deleted_at', null)
        .order('due_date', ascending: false)
        .order('id')
        .range(from, to));
  }

  @override
  Future<List<Fee>> getFeesByMonth(String month,
      {required String tenantId}) async {
    if (!isValidMonthKey(month)) {
      // '2026-13' is a caller bug, not an empty month — say so in
      // the log instead of querying a month that cannot exist.
      AppLogger().warning('getFeesByMonth: invalid month key "$month"');
      return const [];
    }
    return _fetchAllFees((from, to) => _client
        .from('fees')
        .select(_select)
        .eq('tenant_id', tenantId)
        .eq('month', month)
        .isFilter('deleted_at', null)
        .order('due_date', ascending: false)
        .order('id')
        .range(from, to));
  }

  // ── Writes: enqueue only (offline-safe), engine pushes ────────

  @override
  Future<Fee> upsertFee(Fee fee, {required String tenantId}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    // No local table → no local base revision and no existence check.
    // Always enqueue `create` (see header): the engine converts the
    // already_exists conflict into an update via one rebase-and-retry.
    await SyncQueue.enqueue(
      _db,
      tenantId: tenantId,
      entity: 'fees',
      entityId: fee.id,
      operation: 'create',
      payload: {
        ...fee.toJson(),
        'id': fee.id,
        'tenant_id': tenantId,
        'updated_at': now,
      },
      baseRevision: 0,
    );

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
    return fee;
  }

  @override
  Future<void> deleteFee(String id, {required String tenantId}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await SyncQueue.enqueue(
      _db,
      tenantId: tenantId,
      entity: 'fees',
      entityId: id,
      operation: 'delete',
      payload: {'id': id, 'tenant_id': tenantId, 'updated_at': now},
      baseRevision: 0,
    );

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
  }

  // ── Idempotent atomic payment ────────────────────────────────

  @override
  Future<FeePaymentResult> applyPayment({
    required String feeId,
    required String studentId,
    required int amountPaisa,
    required String tenantId,
    String? idempotencyKey,
    PaymentMethod paymentMethod = PaymentMethod.cash,
  }) async {
    if (amountPaisa <= 0) {
      throw ArgumentError('amountPaisa must be positive');
    }
    // One key for the whole call: the online RPC attempt, the
    // timeout-ambiguity probe, and the offline queue entry all share it,
    // so a retried sync converges instead of double-charging. Callers
    // pass an attempt-stable key (REG-P1-005); the fresh UUID here is
    // only the fallback for one-shot callers.
    final key = idempotencyKey ?? const Uuid().v4();
    final userId = _client.auth.currentUser?.id;

    // Online fast path: the RPC applies the atomic increment, guards
    // overpayment, mints the receipt, and is idempotent on the key.
    try {
      final res = await _client.rpc('fee_apply_payment', params: {
        'p_tenant_id': tenantId,
        'p_fee_id': feeId,
        'p_amount_paisa': amountPaisa,
        'p_idempotency_key': key,
        'p_collected_by': userId,
      }).timeout(const Duration(seconds: 30));
      return _parsePaymentResult(res as Map<String, dynamic>);
    } catch (e) {
      // Web has no dart:io SocketException — isSocketOfflineError
      // classifies the browser fetch failure the same way.
      if (isSocketOfflineError(e)) {
        AppLogger().warning('LocalFeeRepository.applyPayment failed', error: e);
        // Definitely offline: queue for the sync engine.
        return _enqueuePayment(
          feeId: feeId,
          studentId: studentId,
          amountPaisa: amountPaisa,
          tenantId: tenantId,
          idempotencyKey: key,
          userId: userId,
          paymentMethod: paymentMethod,
        );
      }
      if (e is! TimeoutException) rethrow;
      AppLogger().warning('LocalFeeRepository.applyPayment failed', error: e);
      // Ambiguous: the RPC may have applied. Check by key before queuing.
      // The probe is scoped by fee as well as key (REG-P3-022): the
      // shared dedupe contract is (tenant_id, idempotency_key, fee_id),
      // so a key seen for another fee must NOT return that fee's payment.
      final existing = await _findPaymentByKey(key, tenantId, feeId);
      if (existing != null) return existing;
      return _enqueuePayment(
        feeId: feeId,
        studentId: studentId,
        amountPaisa: amountPaisa,
        tenantId: tenantId,
        idempotencyKey: key,
        userId: userId,
        paymentMethod: paymentMethod,
      );
    }
  }

  FeePaymentResult _parsePaymentResult(Map<String, dynamic> json) {
    return FeePaymentResult(
      paymentId: json['payment_id'] as String,
      receiptNumber: json['receipt_number'] as String,
      // Server NUMERIC rupees -> integer paisa (exact for 2-decimal
      // values; never keep the double).
      newAmountPaid: ((json['new_amount_paid'] as num) * 100).round(),
      newBalance: ((json['new_balance'] as num) * 100).round(),
      wasDuplicate: json['duplicate'] as bool? ?? false,
    );
  }

  /// Looks up a payment by idempotency key (timeout-ambiguity probe).
  /// Scoped by (tenant_id, idempotency_key, fee_id) — the shared dedupe
  /// contract (REG-P3-022): the same key must never resolve to another
  /// fee's payment. Returns null when offline or not found.
  ///
  /// Cumulative totals come from the FEE row (REG-P3-066): the payment
  /// row alone carries no cumulative paid/balance, so the old code's
  /// 0/0 was zero presented as fact — the receipt step rendered
  /// "paid 0 / full remaining". When the fee row cannot be fetched the
  /// result is returned with [FeePaymentResult.totalsUnknown] set and
  /// callers must keep the previously known totals.
  Future<FeePaymentResult?> _findPaymentByKey(
      String key, String tenantId, String feeId) async {
    try {
      final row = await _client
          .from('payments')
          .select('id, receipt_number, amount')
          .eq('tenant_id', tenantId)
          .eq('idempotency_key', key)
          .eq('fee_id', feeId)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));
      if (row == null) return null;
      final paymentId = row['id'] as String;
      final receiptNumber = (row['receipt_number'] as String?) ?? '';
      try {
        final feeRow = await _client
            .from('fees')
            .select('amount_due, amount_paid')
            .eq('tenant_id', tenantId)
            .eq('id', feeId)
            .maybeSingle()
            .timeout(const Duration(seconds: 15));
        if (feeRow != null) {
          // Server NUMERIC rupees -> integer paisa (exact for
          // 2-decimal values; never keep the double).
          final paidPaisa =
              (((feeRow['amount_paid'] as num?) ?? 0) * 100).round();
          final duePaisa =
              (((feeRow['amount_due'] as num?) ?? 0) * 100).round();
          return FeePaymentResult(
            paymentId: paymentId,
            receiptNumber: receiptNumber,
            newAmountPaid: paidPaisa,
            newBalance: duePaisa - paidPaisa,
            wasDuplicate: true,
          );
        }
      } catch (e) {
        AppLogger().warning(
            'LocalFeeRepository._findPaymentByKey fee fetch failed',
            error: e);
      }
      // Fee row unavailable: totals are UNKNOWN — never 0-as-fact.
      return FeePaymentResult(
        paymentId: paymentId,
        receiptNumber: receiptNumber,
        newAmountPaid: 0,
        newBalance: 0,
        wasDuplicate: true,
        totalsUnknown: true,
      );
    } catch (e) {
      AppLogger()
          .warning('LocalFeeRepository._findPaymentByKey failed', error: e);
      return null;
    }
  }

  /// Offline: enqueue a payments insert carrying fee_id + idempotency key.
  /// When the engine drains the queue, sync_apply inserts the row and the
  /// server trigger trg_payments_fee_apply mints the receipt and applies
  /// the atomic fee increment. The unique index ux_payments_idem makes a
  /// double-enqueue converge (second insert fails closed; the payment
  /// already exists).
  ///
  /// The queued op is 'create', NOT 'insert': the sync_queue CHECK
  /// constraint only allows ('create','update','delete') and the engine
  /// maps create→insert at drain time (`QueueEntry.rpcOp`). Enqueuing
  /// 'insert' throws SqliteException(275) and the offline payment is
  /// lost instead of returning pending:true (found by the REG-P1-005
  /// offline test, 2026-12-10).
  Future<FeePaymentResult> _enqueuePayment({
    required String feeId,
    required String studentId,
    required int amountPaisa,
    required String tenantId,
    required String idempotencyKey,
    required String? userId,
    PaymentMethod paymentMethod = PaymentMethod.cash,
  }) async {
    final paymentId = const Uuid().v4();
    final now = DateTime.now();
    final dateStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    // NUMERIC(14,2) rupees; integer paisa → exact two-decimal string.
    final amountRupees = (amountPaisa / 100).toStringAsFixed(2);

    await SyncQueue.enqueue(
      _db,
      tenantId: tenantId,
      entity: 'payments',
      entityId: paymentId,
      operation: 'create',
      payload: {
        'id': paymentId,
        'tenant_id': tenantId,
        'student_id': studentId,
        'fee_id': feeId,
        'amount': amountRupees,
        'payment_date': dateStr,
        // REG-P3-052: the collector's actually-selected method — never
        // a hardcoded 'cash' (the online RPC still hardcodes it
        // server-side; see applyPayment — migration follow-up).
        'method': paymentMethod.dbValue,
        'status': 'posted',
        'notes': 'Fee collection (queued offline)',
        'created_by': userId,
        'idempotency_key': idempotencyKey,
        'updated_at': now.toUtc().toIso8601String(),
      },
      baseRevision: 0,
    );

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());

    return FeePaymentResult(
      paymentId: paymentId,
      receiptNumber: '',
      newAmountPaid: 0,
      newBalance: 0,
      pending: true,
    );
  }
}

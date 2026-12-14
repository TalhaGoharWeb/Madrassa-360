/// فیس پروائیڈر
/// Fee Provider — repository-backed state management
///
/// PERF-C1 (Wave B): dashboards and summaries read ONE server
/// aggregate ([feeAggregateProvider], migration 082) instead of
/// downloading the entire fee history. [allFeesProvider] remains
/// only for the fee register screen, which lists/searches every
/// row; dues surfaces read [outstandingFeesProvider] (unpaid rows
/// only). All of these share Riverpod's cache — a number is never
/// fetched twice in one session unless invalidated by a mutation.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/paged_query.dart';
import '../core/sync/sync_providers.dart';
import '../data/models/fee.dart';
import '../data/repositories/fee_repository.dart';

export '../data/repositories/fee_repository.dart'
    show
        FeeAggregates,
        PendingFeeRow,
        RecentPaidFeeRow,
        feeRegisterLimit,
        outstandingFeesLimit;

// ─────────────────────────────────────────────
// Repository Provider
// ─────────────────────────────────────────────

/// Test seam: when overridden, the fee repository reads from this
/// client instead of the live one (same pattern as
/// dashboardSupabaseClientProvider). Null in production.
final feeSupabaseClientProvider = Provider<SupabaseClient?>((ref) => null);

final feeRepositoryProvider = Provider<IFeeRepository>((ref) {
  return LocalFeeRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(syncEngineProvider),
    client: ref.watch(feeSupabaseClientProvider),
  );
});

// ─────────────────────────────────────────────
// Server aggregates (one bounded RPC response)
// ─────────────────────────────────────────────

/// Every dashboard/hub fee number from `dashboard_fee_totals`
/// (082). Shared by the principal dashboard, fee summary, today
/// collection and finance hub — fetched once, cached, invalidated
/// by fee mutations. Null when logged out.
final feeAggregateProvider = FutureProvider<FeeAggregates?>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getFeeAggregates(tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Bounded fee lists
// ─────────────────────────────────────────────

/// Fee-register window (Wave G, audit Area 3 C1): newest
/// [feeRegisterLimit] rows + hasMore, keyed by the search query
/// ('' = unfiltered window; otherwise SERVER-side search by
/// student name / roll no / class name, newest matches first).
/// The full fee history is never downloaded for the register.
final feeRegisterProvider = FutureProvider.autoDispose
    .family<BoundedList<Fee>, String>((ref, query) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return const BoundedList(<Fee>[], hasMore: false);
  }
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getFeeRegister(tenantId: tenantId, query: query);
});

/// Register window items only (compat for plain-list callers).
/// NOT the full history any more — dashboards must read
/// [feeAggregateProvider] for exact totals (PERF-C1).
final allFeesProvider = FutureProvider<List<Fee>>((ref) async {
  final window = await ref.watch(feeRegisterProvider('').future);
  return window.items;
});

/// Dues window (Wave G): oldest [outstandingFeesLimit] unpaid
/// rows + hasMore. Exact dues totals come from
/// [feeAggregateProvider] — never fold this window as a total.
final outstandingFeesWindowProvider =
    FutureProvider<BoundedList<Fee>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return const BoundedList(<Fee>[], hasMore: false);
  }
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getOutstandingFeesWindow(tenantId: tenantId);
});

/// Unpaid window rows only — dues list, outstanding balances
/// and installment alerts derive from this bounded window.
final outstandingFeesProvider = FutureProvider<List<Fee>>((ref) async {
  final window = await ref.watch(outstandingFeesWindowProvider.future);
  return window.items;
});

/// Newest 200 fee rows — command-palette search window.
final recentFeesProvider = FutureProvider<List<Fee>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Fee>[];
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getRecentFees(tenantId: tenantId);
});

/// Total amount_paid per student for the given students only
/// (installment progress baseline). Key is the comma-joined,
/// sorted student ids so equal sets share one fetch.
final feePaidTotalsProvider = FutureProvider.autoDispose
    .family<Map<String, double>, String>((ref, idsKey) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null || idsKey.isEmpty) return const {};
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getPaidTotalsByStudent(idsKey.split(','), tenantId: tenantId);
});

/// Worst fee status per student (one RPC row per student) — the
/// student-list chip without downloading fee history.
final feeStatusMapProvider =
    FutureProvider<Map<String, FeeStatus>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const {};
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getFeeStatusByStudent(tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Fees by Student (family provider keyed by studentId)
// ─────────────────────────────────────────────

final feesByStudentProvider = FutureProvider.autoDispose
    .family<List<Fee>, String>((ref, studentId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Fee>[];
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getFeesByStudent(studentId, tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Fees by Month (family provider keyed by YYYY-MM, e.g. "2026-01")
// ─────────────────────────────────────────────

final feesByMonthProvider = FutureProvider.autoDispose
    .family<List<Fee>, String>((ref, yearMonth) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Fee>[];
  final repo = ref.watch(feeRepositoryProvider);
  return repo.getFeesByMonth(yearMonth, tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Fee Summary Stats (from the shared aggregate — no history fold)
// ─────────────────────────────────────────────

class FeeSummary {
  final int totalStudents;
  final int paidCount;
  final int pendingCount;
  final double totalCollected;
  final double totalDue;

  const FeeSummary({
    required this.totalStudents,
    required this.paidCount,
    required this.pendingCount,
    required this.totalCollected,
    required this.totalDue,
  });

  static const zero = FeeSummary(
    totalStudents: 0,
    paidCount: 0,
    pendingCount: 0,
    totalCollected: 0,
    totalDue: 0,
  );
}

final feeSummaryProvider = FutureProvider<FeeSummary>((ref) async {
  final agg = await ref.watch(feeAggregateProvider.future);
  if (agg == null) return FeeSummary.zero;
  return FeeSummary(
    totalStudents: agg.summaryStudents,
    paidCount: agg.summaryPaidCount,
    pendingCount: agg.summaryPendingCount,
    totalCollected: agg.summaryTotalCollected,
    totalDue: agg.summaryTotalDue,
  );
});

// ─────────────────────────────────────────────
// Fee Mutations Notifier
// ─────────────────────────────────────────────

class FeeNotifier extends AsyncNotifier<void> {
  @override
  Future<void> build() async {}

  /// Every cached fee view is stale after a mutation — invalidate
  /// them all so no dashboard keeps pre-mutation numbers.
  void _invalidateFeeViews() {
    ref.invalidate(feeRegisterProvider);
    ref.invalidate(allFeesProvider);
    ref.invalidate(outstandingFeesWindowProvider);
    ref.invalidate(outstandingFeesProvider);
    ref.invalidate(recentFeesProvider);
    ref.invalidate(feeAggregateProvider);
    ref.invalidate(feeStatusMapProvider);
  }

  Future<Fee> save(Fee fee) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) throw StateError('No active tenant');
    final repo = ref.read(feeRepositoryProvider);
    final saved = await repo.upsertFee(fee, tenantId: tenantId);
    _invalidateFeeViews();
    ref.invalidate(feesByStudentProvider(fee.studentId));
    return saved;
  }

  Future<void> delete(String feeId) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) throw StateError('No active tenant');
    final repo = ref.read(feeRepositoryProvider);
    await repo.deleteFee(feeId, tenantId: tenantId);
    _invalidateFeeViews();
  }
}

final feeNotifierProvider =
    AsyncNotifierProvider<FeeNotifier, void>(FeeNotifier.new);

/// ڈیش بورڈ ڈیٹا — رول ڈیش بورڈز
/// Dashboard data providers (Phase 7a).
///
/// Every number on the role dashboards comes from a REAL query here or in
/// an existing provider (`dashboardStatsProvider`, `feeSummaryProvider`,
/// `teacher*` providers). Nothing is hard-coded: when a query fails or the
/// tenant is unresolved, providers return honest empty values (0 / []),
/// and the dashboards render those as empty states — never invented data.
///
/// * [todayCollectionProvider] — fees collected TODAY (paid_date = today).
/// * [examsWithoutResultsProvider] — exams with zero result rows
///   (drives the "نتائج باقی" alert).
/// * [teacherTodayAttendanceStatusProvider] — how many of the teacher's
///   assigned classes have attendance marked today.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/paged_query.dart';
import '../data/models/darja.dart';
import '../data/models/result.dart';
import '../data/models/student.dart';
import 'admin_dashboard_provider.dart';
import 'attendance_provider.dart';
import 'darja_provider.dart';
import 'fee_provider.dart';
import 'finance_provider.dart';
import 'library_provider.dart';
import 'result_provider.dart';
import 'student_provider.dart';
import 'teacher_portal_provider.dart';

/// Total amount collected today (Rs), from POSTED payments whose
/// payment_date is today — the server aggregate (082), shared with
/// every other dashboard. (Previously folded fee rows by paid_date
/// over the full fee history; posted payments are the money truth,
/// REG-P3-039.) 0 when logged out; errors propagate as AsyncError
/// so the UI can distinguish failure from an empty day.
final todayCollectionProvider = FutureProvider<double>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return 0.0;
  final agg = await ref.watch(feeAggregateProvider.future);
  return agg?.todayCollected ?? 0.0;
});

/// Exams that have no results entered yet (drives the "نتائج باقی" alert).
/// Empty when logged out; errors propagate as AsyncError instead of
/// silently hiding the alert.
///
/// Single NOT EXISTS query via [IResultRepository.getExamsWithoutResults] —
/// no per-exam fan-out.
final examsWithoutResultsProvider = FutureProvider<List<Exam>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final repo = ref.watch(resultRepositoryProvider);
  return repo.getExamsWithoutResults(tenantId: tenantId);
});

/// How many of the teacher's assigned classes have attendance marked today.
/// `(done: 0, total: 0)` when logged out or unassigned; errors propagate
/// as AsyncError instead of silently reporting zero progress.
///
/// Single DISTINCT query via [IAttendanceRepository.getMarkedClassIds] —
/// no per-class full fetch.
final teacherTodayAttendanceStatusProvider =
    FutureProvider<({int done, int total})>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return (done: 0, total: 0);
  final classIds = ref.watch(teacherAssignedClassIdsProvider);
  if (classIds.isEmpty) return (done: 0, total: 0);
  final repo = ref.watch(attendanceRepositoryProvider);
  final marked = await repo.getMarkedClassIds(
    classIds: classIds,
    date: DateTime.now(),
    tenantId: tenantId,
  );
  return (done: marked.length, total: classIds.length);
});

// ─────────────────────────────────────────────────────────────
// Phase 7b — clerk / accountant / academic / library / exam data
//
// Same contract as above: every provider bails to an honest empty value
// when there is no tenant or a query fails. StateNotifier-backed sources
// (finance / library / darja) are loaded lazily INSIDE the provider and
// only after the tenant check, so widget tests (no tenant, no Supabase)
// never construct a notifier.
// ─────────────────────────────────────────────────────────────

/// New admissions: students whose `date_of_admit` is within the last 7
/// days. Real rows from [allStudentsProvider]; empty when none.
final newAdmissionsProvider = FutureProvider<List<Student>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final students = await ref.watch(allStudentsProvider.future);
  final cutoff = DateTime.now().subtract(const Duration(days: 7));
  return students.where((s) {
    final admitted = DateTime.tryParse(s.dateOfAdmit ?? '');
    return admitted != null && !admitted.isBefore(cutoff);
  }).toList();
});

/// Accountant's finance overview (Phase 7b, §§10–11).
///
/// * [todayExpenses] — posted ledger expenses with entry_date = today.
/// * [todayIncome] — posted ledger income with entry_date = today.
/// * [cashBalance] — active accounts whose name contains نقد/cash:
///   opening balance ± posted ledger amounts on that account.
///
/// Plain Urdu concepts only — no accounting jargon leaves this provider.
class FinanceOverview {
  final double todayExpenses;
  final double todayIncome;
  final double cashBalance;

  const FinanceOverview({
    required this.todayExpenses,
    required this.todayIncome,
    required this.cashBalance,
  });

  const FinanceOverview.zero()
      : todayExpenses = 0,
        todayIncome = 0,
        cashBalance = 0;
}

final financeOverviewProvider = FutureProvider<FinanceOverview>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const FinanceOverview.zero();
  // PERF-C2: one totals RPC — previously this triggered a full
  // five-table finance load and folded the bounded ledger slice,
  // under-reporting cash/today figures past 200 posted rows.
  final totals = await ref
      .watch(financeRepositoryProvider)
      .getFinanceTotals(tenantId: tenantId);
  // Paisa -> display rupees at this boundary.
  return FinanceOverview(
    todayExpenses: totals.todayExpense / 100,
    todayIncome: totals.todayIncome / 100,
    cashBalance: totals.cashBalance / 100,
  );
});

/// Library overview (Phase 7b, §14): total books, currently issued,
/// and overdue returns (due date passed, not returned). Real rows from
/// the library notifier; honest zeros when the shelf is empty.
class LibraryOverview {
  final int totalBooks;
  final int issued;
  final int overdue;

  const LibraryOverview({
    required this.totalBooks,
    required this.issued,
    required this.overdue,
  });

  const LibraryOverview.zero()
      : totalBooks = 0,
        issued = 0,
        overdue = 0;
}

final libraryOverviewProvider = FutureProvider<LibraryOverview>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const LibraryOverview.zero();
  // PERF-C3: exact head-counts — previously this loaded every book
  // and issue row just to count them (and silently capped at 1,000).
  final client =
      ref.watch(librarySupabaseClientProvider) ?? SupabaseService.client;
  final nowIso = DateTime.now().toUtc().toIso8601String();
  final counts = await Future.wait([
    exactCount(client
        .from('library_books')
        .select('id')
        .eq('tenant_id', tenantId)
        .isFilter('deleted_at', null)),
    exactCount(client
        .from('book_issues')
        .select('id')
        .eq('tenant_id', tenantId)
        .eq('is_returned', false)
        .isFilter('deleted_at', null)),
    exactCount(client
        .from('book_issues')
        .select('id')
        .eq('tenant_id', tenantId)
        .eq('is_returned', false)
        .lt('due_at', nowIso)
        .isFilter('deleted_at', null)),
  ]);
  return LibraryOverview(
    totalBooks: counts[0],
    issued: counts[1],
    overdue: counts[2],
  );
});

/// Darja list for pickers — empty when logged out (never touches
/// Supabase without a tenant).
final safeDarjaListProvider = FutureProvider<List<Darja>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  await ref.watch(darjaProvider.notifier).loadAll();
  final state = ref.read(darjaProvider);
  // Wave H: a failed load must surface as AsyncError so picker
  // error branches (exam wizard, admission darja picker) render
  // honest Urdu + retry instead of a silent empty dropdown.
  if (state.error != null) throw StateError(state.error!);
  return state.darjas;
});

/// Academic overview (Phase 7b, §12): darjas, teachers, students, today's
/// attendance %, and exams still missing results. All real queries.
class AcademicOverview {
  final int darjas;
  final int teachers;
  final int students;

  /// null when today's attendance hasn't started.
  final double? attendancePct;
  final int pendingResults;

  /// True when the underlying counts query failed — UI shows «—»,
  /// never a false 0 (phase 14c).
  final bool countsUnavailable;

  const AcademicOverview({
    required this.darjas,
    required this.teachers,
    required this.students,
    required this.attendancePct,
    required this.pendingResults,
    this.countsUnavailable = false,
  });

  const AcademicOverview.zero()
      : darjas = 0,
        teachers = 0,
        students = 0,
        attendancePct = null,
        pendingResults = 0,
        countsUnavailable = true;
}

final academicOverviewProvider = FutureProvider<AcademicOverview>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const AcademicOverview.zero();
  // PERF (dashboard medium): three independent sources — fetch in
  // parallel instead of serially chaining their latencies.
  final (darjas, stats, pending) = await (
    ref.watch(safeDarjaListProvider.future),
    ref.watch(dashboardStatsProvider.future),
    ref.watch(examsWithoutResultsProvider.future),
  ).wait;
  final marked = stats.todayPresent + stats.todayAbsent + stats.todayLeave;
  final pct = marked == 0 ? null : stats.todayPresent * 100 / marked;
  return AcademicOverview(
    darjas: darjas.length,
    teachers: stats.totalTeachers,
    students: stats.totalStudents,
    attendancePct: pct,
    pendingResults: pending.length,
    countsUnavailable: stats.countsUnavailable,
  );
});

/// Exam overview (Phase 7b, §15).
///
/// * [ongoing] — exams dated within the last 7 days or in the future.
/// * [pendingMarks] — exams with zero result rows (real query).
/// * [ready] — exams with at least one result row.
/// There is no publish flag in the schema, so "published" is honestly
/// NOT reported here (the dashboard shows an empty state for it).
class ExamSummary {
  final int ongoing;
  final int pendingMarks;
  final int ready;
  final int total;

  const ExamSummary({
    required this.ongoing,
    required this.pendingMarks,
    required this.ready,
    required this.total,
  });

  const ExamSummary.zero()
      : ongoing = 0,
        pendingMarks = 0,
        ready = 0,
        total = 0;
}

final examSummaryProvider = FutureProvider<ExamSummary>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const ExamSummary.zero();
  final (exams, pending) = await (
    ref.watch(allExamsProvider.future),
    ref.watch(examsWithoutResultsProvider.future),
  ).wait;
  final pendingIds = pending.map((e) => e.id).toSet();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final weekAgo = today.subtract(const Duration(days: 7));
  var ongoing = 0;
  for (final e in exams) {
    final d = DateTime.tryParse(e.examDate);
    if (d == null) continue;
    final day = DateTime(d.year, d.month, d.day);
    if (!day.isBefore(weekAgo)) ongoing++;
  }
  return ExamSummary(
    ongoing: ongoing,
    pendingMarks: pending.length,
    ready: exams.where((e) => !pendingIds.contains(e.id)).length,
    total: exams.length,
  );
});

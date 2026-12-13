/// Admin dashboard statistics — Phase 4 (SaaS transformation).
///
/// [dashboardStatsProvider] computes every number the admin dashboard shows
/// from live, tenant-scoped Supabase queries. It replaces the hard-coded
/// demo numbers the dashboard previously rendered (142 present, 8 classes,
/// fixed fee totals, a static "January 2026" label and a fake activity
/// feed with invented student names).
///
/// Behaviour contract:
/// * Bails out with [DashboardStats.zero] when logged out (`tenant_id`
///   null) — callers must never query unscoped.
/// * Every query carries an explicit `.eq('tenant_id', …)` filter.
///   (RLS is the server-side enforcement point; this is defence in depth
///   and keeps the numbers correct per tenant.)
/// * PERF-C1/C3 (Wave B): fee numbers come from ONE server
///   aggregate ([feeAggregateProvider], migration 082) shared with
///   every other dashboard — the entire fee history is never
///   downloaded, let alone twice. Headcounts are exact server
///   counts with zero rows transferred ([exactCount]), never ID
///   lists that silently cap at 1,000. Today's attendance is a
///   server aggregate collapsed per student.
/// * "اس ماہ وصولی" comes ONLY from POSTED `payments` rows in the
///   current month (REG-P3-039 / REG-P2-025) — see
///   [aggregateDashboardFeeTotals]. Fee rows never contribute.
/// * On any query failure (offline, etc.) it returns zeros rather than
///   throwing, so the dashboard degrades to honest "0" cards instead of
///   crashing. Numbers shown are always real or zero — never invented.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/observability/app_logger.dart';
import '../core/utils/network_timeout.dart';
import '../core/utils/paged_query.dart';
import 'fee_provider.dart';

import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/date_utils.dart';
import '../core/utils/date_utils.dart' as app_date;
import '../core/utils/money_format.dart';
import '../data/models/academic_calendar.dart';
import '../data/models/attendance_status.dart';

// ─────────────────────────────────────────────
// Models
// ─────────────────────────────────────────────

/// One row of the "recent activities" feed.
class DashboardActivity {
  /// Icon key consumed by the dashboard: 'fee' | 'attendance' |
  /// 'admission' | 'result'. Unknown keys render a generic icon.
  final String iconKey;
  final String title;
  final String subtitle;
  final String timeLabel;
  final DateTime occurredAt;

  const DashboardActivity({
    required this.iconKey,
    required this.title,
    required this.subtitle,
    required this.timeLabel,
    required this.occurredAt,
  });
}

/// All live numbers for the admin dashboard.
class DashboardStats {
  final int totalStudents;
  final int totalTeachers;
  final int totalStaff;
  final int totalClasses;
  final int todayPresent;
  final int todayAbsent;
  final int todayLeave;
  final double pendingFees;

  /// Number of pending / past-due / partial fee rows, and the
  /// largest three (principal dashboard section — previously this
  /// watched the full fee history just to show three rows).
  final int pendingFeeCount;
  final List<PendingFeeRow> topPendingFees;
  final double collectedThisMonth;
  final double monthlyTarget;
  final String monthLabel;
  final List<DashboardActivity> recentActivities;

  /// Per-section load failures (phase 14c): a failed/timed-out query
  /// marks ONLY its section unavailable — the UI shows «—» instead of
  /// a false 0, and other sections keep their real numbers. Before
  /// this, one slow query on 3G zeroed the whole dashboard while the
  /// separate fee providers loaded fine.
  final bool countsUnavailable;
  final bool attendanceUnavailable;
  final bool feesUnavailable;

  const DashboardStats({
    required this.totalStudents,
    required this.totalTeachers,
    required this.totalStaff,
    required this.totalClasses,
    required this.todayPresent,
    required this.todayAbsent,
    required this.todayLeave,
    required this.pendingFees,
    this.pendingFeeCount = 0,
    this.topPendingFees = const [],
    required this.collectedThisMonth,
    required this.monthlyTarget,
    required this.monthLabel,
    required this.recentActivities,
    this.countsUnavailable = false,
    this.attendanceUnavailable = false,
    this.feesUnavailable = false,
  });

  /// Honest empty state — shown logged-out or when queries fail.
  /// All zeros, empty feed: never invented numbers.
  const DashboardStats.zero()
      : totalStudents = 0,
        totalTeachers = 0,
        totalStaff = 0,
        totalClasses = 0,
        todayPresent = 0,
        todayAbsent = 0,
        todayLeave = 0,
        pendingFees = 0,
        pendingFeeCount = 0,
        topPendingFees = const [],
        collectedThisMonth = 0,
        monthlyTarget = 0,
        monthLabel = '',
        recentActivities = const [],
        countsUnavailable = true,
        attendanceUnavailable = true,
        feesUnavailable = true;

  double get monthProgress => monthlyTarget <= 0
      ? 0
      : (collectedThisMonth / monthlyTarget).clamp(0.0, 1.0).toDouble();
}

/// Today's present/absent/leave counts from raw attendance rows,
/// collapsed to ONE status per student across all timings (Phase
/// 13c): present/late in ANY register = present today; else absent
/// in any; else leave. Without this a student marked in Fajr, Asr
/// and Maghrib would count three times. Pure — unit testable.
({int present, int absent, int leave}) aggregateTodayAttendance(
    List<Map<String, dynamic>> rows) {
  final byStudent = <String, List<String>>{};
  for (final r in rows) {
    final studentId = r['student_id'] as String?;
    final status = r['status'] as String?;
    if (studentId == null || status == null) continue;
    byStudent.putIfAbsent(studentId, () => []).add(status);
  }
  var present = 0, absent = 0, leave = 0;
  for (final statuses in byStudent.values) {
    switch (collapseDailyStatus(statuses)) {
      case AttendanceStatus.present:
      case AttendanceStatus.late:
        present++;
      case AttendanceStatus.absent:
        absent++;
      case AttendanceStatus.leave:
        leave++;
      case null:
        break;
    }
  }
  return (present: present, absent: absent, leave: leave);
}

// ─────────────────────────────────────────────
// Fee-side totals (pure — unit testable)
// ─────────────────────────────────────────────

/// Fee-side totals for the admin dashboard.
class DashboardFeeTotals {
  const DashboardFeeTotals({
    required this.pending,
    required this.monthTarget,
    required this.monthCollected,
    required this.paidFees,
  });

  /// Unpaid balances over pending / past-due / partial fee rows.
  final double pending;

  /// This month's fee dues (the progress-bar target).
  final double monthTarget;

  /// "اس ماہ وصولی" — see [aggregateDashboardFeeTotals].
  final double monthCollected;

  /// Fee rows with status 'paid', for the recent-activity feed.
  final List<Map<String, dynamic>> paidFees;
}

/// Aggregate the dashboard's fee numbers from raw `fees` + `payments`
/// rows (REG-P3-039, same rule as FinanceHubOverview under
/// REG-P2-025 — the finance hub was fixed in Wave 3, this dashboard
/// still used the old heuristic).
///
/// * [monthCollected] comes ONLY from POSTED `payments` rows whose
///   `payment_date` falls in [monthKey] ('YYYY-MM'). A fee row whose
///   `paid_date` falls in the month but which has no posted payment
///   behind it contributes 0, and a posted payment counts exactly
///   once even when its fee row also matches the month — the old
///   code summed fee-row `amount_paid` where `month == monthKey`,
///   overcounting partials and counting money with no payment row.
/// * [pending] / [monthTarget] still come from fee rows: pending is
///   the unpaid balance, monthTarget is this month's dues.
/// * Amounts are rupees doubles on both sides: fee `amount_due` /
///   `amount_paid` are rupees, and raw `payments.amount` is the
///   NUMERIC rupees column (the finance model converts it to integer
///   paisa only at its own boundary).
DashboardFeeTotals aggregateDashboardFeeTotals({
  required List<Map<String, dynamic>> feeRows,
  required List<Map<String, dynamic>> paymentRows,
  required String monthKey,
}) {
  var pending = 0.0;
  var monthTarget = 0.0;
  final paidFees = <Map<String, dynamic>>[];
  for (final row in feeRows) {
    final due = (row['amount_due'] as num?)?.toDouble() ?? 0;
    final paid = (row['amount_paid'] as num?)?.toDouble() ?? 0;
    final status = row['status'] as String?;
    if (status == 'pending' || status == 'past_due' || status == 'partial') {
      pending += (due - paid);
    }
    if (status == 'paid') paidFees.add(row);
    if (row['month'] == monthKey) monthTarget += due;
  }

  // REG-P3-039: posted payments only — never fee-row amount_paid.
  var monthCollected = 0.0;
  for (final row in paymentRows) {
    if (row['status'] != 'posted') continue;
    final date = row['payment_date'] as String?;
    if (date == null || !date.startsWith(monthKey)) continue;
    monthCollected += (row['amount'] as num?)?.toDouble() ?? 0;
  }

  return DashboardFeeTotals(
    pending: pending,
    monthTarget: monthTarget,
    monthCollected: monthCollected,
    paidFees: paidFees,
  );
}

// ─────────────────────────────────────────────
// Provider
// ─────────────────────────────────────────────

/// Test seam: when overridden, [dashboardStatsProvider] reads from
/// this client instead of [SupabaseService.client]. Null (the
/// default) means the live client — production behaviour is
/// unchanged. Lets the paging + payments-only collection be proven
/// against a fake PostgREST server without a live database.
final dashboardSupabaseClientProvider =
    Provider<SupabaseClient?>((ref) => null);

final dashboardStatsProvider = FutureProvider<DashboardStats>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const DashboardStats.zero();

  // Each query is isolated: a failure/timeout nulls only its own
  // section (see DashboardStats.*Unavailable), never the whole board.
  Future<T?> safe<T>(Future<T> q, String what) async {
    try {
      return await q.withNetworkTimeout();
    } catch (e) {
      AppLogger().warning('dashboardStatsProvider $what failed', error: e);
      return null;
    }
  }

  try {
    final client =
        ref.watch(dashboardSupabaseClientProvider) ?? SupabaseService.client;
    final now = DateTime.now();
    final todayStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    // PERF-C3: exact head-counts (zero rows transferred) instead of
    // ID lists that silently cap at 1,000. Soft-deleted rows never
    // count. All queries run in parallel.
    final studentsF = safe(
        exactCount(client
            .from('students')
            .select('id')
            .eq('tenant_id', tenantId)
            .eq('is_active', true)
            .isFilter('deleted_at', null)),
        'students count');
    final staffF = safe(
        exactCount(client
            .from('staff')
            .select('id')
            .eq('tenant_id', tenantId)
            .eq('is_active', true)
            .isFilter('deleted_at', null)),
        'staff count');
    // 'تعلیمی' (teaching) department marks teaching staff — the same
    // convention the dashboard used before Phase 4.
    final teachersF = safe(
        exactCount(client
            .from('staff')
            .select('id')
            .eq('tenant_id', tenantId)
            .eq('is_active', true)
            .eq('department', 'تعلیمی')
            .isFilter('deleted_at', null)),
        'teachers count');
    final darjasF = safe(
        exactCount(client
            .from('darjas')
            .select('id')
            .eq('tenant_id', tenantId)
            .isFilter('deleted_at', null)),
        'darjas count');
    // Today's attendance: server aggregate collapsed to one status
    // per student across timings (13c) — the old unbounded row read
    // truncated past 1,000 marks.
    final attendanceF = safe(
        client.rpc('dashboard_attendance_today', params: {
          'p_tenant_id': tenantId,
          'p_date': todayStr,
        }).then((r) => Map<String, dynamic>.from(r as Map)),
        'attendance aggregate');
    // PERF-C1: shared fee aggregate — one bounded RPC response,
    // cached across dashboards, never the fee history.
    final feesF = safe(ref.watch(feeAggregateProvider.future), 'fee aggregate');
    final admissionsF = safe(
        client
            .from('students')
            .select('name, created_at')
            .eq('tenant_id', tenantId)
            .isFilter('deleted_at', null)
            .order('created_at', ascending: false)
            .limit(3)
            .then((r) => r as List),
        'recent admissions');

    final totalStudents = await studentsF;
    final totalStaff = await staffF;
    final totalTeachers = await teachersF;
    final totalClasses = await darjasF;
    final attendance = await attendanceF;
    final fees = await feesF;
    final admissionRows = await admissionsF ?? const [];

    final countsUnavailable = totalStudents == null ||
        totalStaff == null ||
        totalTeachers == null ||
        totalClasses == null;
    final attendanceUnavailable = attendance == null;
    final feesUnavailable = fees == null;

    int att(String k) => (attendance?[k] as num?)?.toInt() ?? 0;

    // ── Recent activity feed (real events, newest first) ──
    final activities = <DashboardActivity>[];

    for (final row in fees?.recentPaid ?? const <RecentPaidFeeRow>[]) {
      final at = DateTime.tryParse(row.paidDate ?? '') ??
          DateTime.tryParse(row.updatedAt ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      activities.add(DashboardActivity(
        iconKey: 'fee',
        title: 'فیس وصولی',
        subtitle: '${row.studentName} - ${formatPK(row.amountPaid)}',
        timeLabel: urduTimeAgo(at),
        occurredAt: at,
      ));
    }

    for (final r in admissionRows) {
      final row = r as Map<String, dynamic>;
      final at = DateTime.tryParse(row['created_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      activities.add(DashboardActivity(
        iconKey: 'admission',
        title: 'نیا داخلہ',
        subtitle: (row['name'] as String?) ?? 'طالب علم',
        timeLabel: urduTimeAgo(at),
        occurredAt: at,
      ));
    }

    activities.sort((a, b) => b.occurredAt.compareTo(a.occurredAt));

    return DashboardStats(
      totalStudents: totalStudents ?? 0,
      totalTeachers: totalTeachers ?? 0,
      totalStaff: totalStaff ?? 0,
      totalClasses: totalClasses ?? 0,
      todayPresent: att('present'),
      todayAbsent: att('absent'),
      todayLeave: att('leave'),
      pendingFees: fees?.pending ?? 0,
      pendingFeeCount: fees?.pendingCount ?? 0,
      topPendingFees: fees?.topPending ?? const [],
      collectedThisMonth: fees?.monthCollected ?? 0,
      monthlyTarget: fees?.monthTarget ?? 0,
      monthLabel: '${app_date.DateUtils.formatMonthName(now)} ${now.year}',
      recentActivities: activities.take(5).toList(),
      countsUnavailable: countsUnavailable,
      attendanceUnavailable: attendanceUnavailable,
      feesUnavailable: feesUnavailable,
    );
  } catch (e) {
    AppLogger().warning('dashboardStatsProvider failed', error: e);
    // Offline or query failure: honest zeros, never invented numbers.
    return const DashboardStats.zero();
  }
});

// ─────────────────────────────────────────────
// Helpers
// ─────────────────────────────────────────────

// ── Shared helpers moved to canonical util files ─────────────────────
// * urduTimeAgo → lib/core/utils/date_utils.dart
// * formatPK    → lib/core/utils/money_format.dart
// (Phase 9: one currency format for every financial surface.)

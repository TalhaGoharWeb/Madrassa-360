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
/// * The `fees` list read and the `payments` list read page through
///   with `.range()` (500-row pages, REG-P2-041) — a register over
///   1,000 rows is never silently truncated.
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

/// Page through a PostgREST list read with `.range()` (500-row pages)
/// and return the FULL list (REG-P2-041 — a single response is capped
/// at 1,000 rows and truncates silently). The loop stops on a short
/// page, so a total that is an exact multiple of the page size costs
/// one extra (empty) request, never a lost row.
Future<List<Map<String, dynamic>>> _fetchAllDashboardRows(
  Future<List<dynamic>> Function(int from, int to) fetchPage,
) async {
  const pageSize = 500;
  final out = <Map<String, dynamic>>[];
  var offset = 0;
  while (true) {
    final page = await fetchPage(offset, offset + pageSize - 1);
    out.addAll(page.map((r) => r as Map<String, dynamic>));
    if (page.length < pageSize) break;
    offset += pageSize;
  }
  return out;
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
  Future<List?> safe(Future<dynamic> q) async {
    try {
      return await q.withNetworkTimeout() as List;
    } catch (e) {
      AppLogger().warning('dashboardStatsProvider query failed', error: e);
      return null;
    }
  }

  try {
    final client =
        ref.watch(dashboardSupabaseClientProvider) ?? SupabaseService.client;
    final now = DateTime.now();
    final todayStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final monthKey = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final monthStart = '$monthKey-01';
    final nextMonth = DateTime(now.year, now.month + 1, 1);
    final nextMonthStart =
        '${nextMonth.year}-${nextMonth.month.toString().padLeft(2, '0')}-01';

    final results = await Future.wait<List?>([
      // 0 — active students
      safe(client
          .from('students')
          .select('id')
          .eq('tenant_id', tenantId)
          .eq('is_active', true)),
      // 1 — active staff (id + department to derive teacher count)
      safe(client
          .from('staff')
          .select('id, department')
          .eq('tenant_id', tenantId)
          .eq('is_active', true)),
      // 2 — darjas (classes)
      safe(client.from('darjas').select('id').eq('tenant_id', tenantId)),
      // 3 — today's attendance marks (student_id included so marks
      // collapse to one status per student across timings — 13c)
      safe(client
          .from('attendance')
          .select('student_id, status')
          .eq('tenant_id', tenantId)
          .eq('date', todayStr)
          .isFilter('deleted_at', null)),
      // 4 — fees (for dues, monthly progress, recent collections).
      // Paged with .range() (REG-P2-041): the old range-less read
      // silently truncated past 1,000 rows. A stable order keeps
      // pages disjoint.
      safe(_fetchAllDashboardRows((from, to) => client
          .from('fees')
          .select(
              'amount_due, amount_paid, status, month, paid_date, updated_at, students(name)')
          .eq('tenant_id', tenantId)
          .order('updated_at', ascending: false)
          .range(from, to))),
      // 5 — recent admissions
      safe(client
          .from('students')
          .select('name, created_at')
          .eq('tenant_id', tenantId)
          .order('created_at', ascending: false)
          .limit(3)),
      // 6 — posted payments in the current month (REG-P3-039): the
      // sole source of "اس ماہ وصولی". Server-side month + status
      // filter, paged with .range() like the fees read above.
      safe(_fetchAllDashboardRows((from, to) => client
          .from('payments')
          .select('amount, payment_date, status')
          .eq('tenant_id', tenantId)
          .eq('status', 'posted')
          .gte('payment_date', monthStart)
          .lt('payment_date', nextMonthStart)
          .range(from, to))),
    ]);

    final studentRows = results[0] ?? const [];
    final staffRows = results[1] ?? const [];
    final darjaRows = results[2] ?? const [];
    final attendanceRows = results[3] ?? const [];
    final feeRows = results[4] ?? const [];
    final admissionRows = results[5] ?? const [];
    final paymentRows = results[6] ?? const [];
    final countsUnavailable =
        results[0] == null || results[1] == null || results[2] == null;
    final attendanceUnavailable = results[3] == null;
    final feesUnavailable = results[4] == null || results[6] == null;

    // ── Headcounts ──
    final totalStudents = studentRows.length;
    final totalStaff = staffRows.length;
    // 'تعلیمی' (teaching) department marks teaching staff — the same
    // convention the dashboard used before Phase 4.
    final totalTeachers = staffRows
        .where((r) => (r as Map<String, dynamic>)['department'] == 'تعلیمی')
        .length;
    final totalClasses = darjaRows.length;

    // ── Today's attendance (collapsed per student across timings) ──
    final todayCounts =
        aggregateTodayAttendance(attendanceRows.cast<Map<String, dynamic>>());
    final present = todayCounts.present;
    final absent = todayCounts.absent;
    final leave = todayCounts.leave;

    // ── Fees (REG-P3-039: month collection from POSTED payments
    // only — fee rows never contribute to monthCollected) ──
    final totals = aggregateDashboardFeeTotals(
      feeRows: feeRows.cast<Map<String, dynamic>>(),
      paymentRows: paymentRows.cast<Map<String, dynamic>>(),
      monthKey: monthKey,
    );
    final pending = totals.pending;
    final monthTarget = totals.monthTarget;
    final monthCollected = totals.monthCollected;
    final paidFees = totals.paidFees;

    // ── Recent activity feed (real events, newest first) ──
    final activities = <DashboardActivity>[];

    paidFees.sort((a, b) => _activityTime(b).compareTo(_activityTime(a)));
    for (final row in paidFees.take(3)) {
      final at = _activityTime(row);
      final student =
          (row['students'] as Map<String, dynamic>?)?['name'] as String? ??
              'طالب علم';
      final amount = (row['amount_paid'] as num?)?.toDouble() ?? 0;
      activities.add(DashboardActivity(
        iconKey: 'fee',
        title: 'فیس وصولی',
        subtitle: '$student - ${formatPK(amount)}',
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
      totalStudents: totalStudents,
      totalTeachers: totalTeachers,
      totalStaff: totalStaff,
      totalClasses: totalClasses,
      todayPresent: present,
      todayAbsent: absent,
      todayLeave: leave,
      pendingFees: pending,
      collectedThisMonth: monthCollected,
      monthlyTarget: monthTarget,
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

/// Best available timestamp for a fee row (paid date, else last update).
DateTime _activityTime(Map<String, dynamic> row) {
  return DateTime.tryParse(row['paid_date'] as String? ?? '') ??
      DateTime.tryParse(row['updated_at'] as String? ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0);
}

// ── Shared helpers moved to canonical util files ─────────────────────
// * urduTimeAgo → lib/core/utils/date_utils.dart
// * formatPK    → lib/core/utils/money_format.dart
// (Phase 9: one currency format for every financial surface.)

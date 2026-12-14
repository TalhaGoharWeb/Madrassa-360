/// In-app notifications — computed alerts (phase 7).
///
/// Live, aggregated alerts derived from EXISTING providers — no new
/// backend, no new table, no Edge Function, no migration. Each alert
/// aggregates a whole category into ONE row (never one row per student
/// or exam), so the section stays short and honest:
///
/// * Fee due — students with an overdue fee row
///   ([outstandingBalancesProvider], [FeeRecordView.isOverdue]).
/// * Absence — today's absent count ([dashboardStatsProvider.todayAbsent]).
/// * Results published — exams in `published`/`locked`
///   ([allExamsProvider], migration 058 state machine).
/// * Homework due — assignments due today/tomorrow
///   ([homeworkDueSoonCountProvider], migration 073).
///
/// An alert only exists while its condition is true; none published
/// means no results alert (the exam dashboard's «—» card stays as-is).
/// Alerts are live state, not inbox rows — no mark-read, no duplicates.
/// Tapping one navigates via [requestShellNav]. Each alert is gated on
/// the matching view permission, so a role that cannot see fees never
/// sees the fee alert.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_permissions.dart';
import '../../core/utils/money_format.dart';
import '../../data/models/installments.dart';
import '../../data/models/result.dart';
import '../../presentation/shell/shell_nav.dart';
import '../../presentation/viewmodels/finance/finance_overview_provider.dart';
import '../../presentation/viewmodels/finance/financial_views.dart';
import '../../providers/admin_dashboard_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/fee_provider.dart';
import '../../providers/homework_provider.dart';
import '../../providers/installments_provider.dart';
import '../../providers/result_provider.dart';

/// One aggregated alert row.
class ComputedAlert {
  const ComputedAlert({
    required this.id,
    required this.icon,
    required this.titleUrdu,
    required this.titleEn,
    required this.bodyUrdu,
    required this.bodyEn,
    required this.destinationId,
  });

  /// Stable id (`fee-due`, `absence-today`, `results-published`).
  final String id;

  final IconData icon;

  final String titleUrdu;
  final String titleEn;

  final String bodyUrdu;
  final String bodyEn;

  /// Shell destination id ([requestShellNav]).
  final String destinationId;

  String titleFor({required bool urdu}) => urdu ? titleUrdu : titleEn;
  String bodyFor({required bool urdu}) => urdu ? bodyUrdu : bodyEn;
}

/// Pure builder — unit-testable from fixture data without providers.
///
/// [balances] are the outstanding-fee views; only students with
/// [OutstandingBalanceView.overdueCount] > 0 produce the fee alert, and
/// the total is their combined remaining balance. [todayAbsent] is the
/// tenant-wide count for today. [exams] contribute only when their
/// status is [ExamStatus.published] or [ExamStatus.locked].
List<ComputedAlert> buildComputedAlerts({
  required List<OutstandingBalanceView> balances,
  required int todayAbsent,
  required List<Exam> exams,
  required bool canViewFees,
  required bool canViewAttendance,
  required bool canViewResults,
  int homeworkDueSoon = 0,
  bool canViewHomework = false,
  int overdueInstallments = 0,
  double overdueInstallmentAmount = 0,
}) {
  final alerts = <ComputedAlert>[];

  if (canViewFees) {
    final overdue =
        balances.where((b) => b.overdueCount > 0).toList(growable: false);
    if (overdue.isNotEmpty) {
      final total = overdue.fold<int>(0, (s, b) => s + b.remainingPaisa) / 100;
      final n = overdue.length;
      alerts.add(ComputedAlert(
        id: 'fee-due',
        icon: Icons.payments_outlined,
        titleUrdu: '$n طلبہ کی فیس واجب الادا',
        titleEn: 'Fee due for $n students',
        bodyUrdu: 'کل ${formatPK(total)} بقایا ہے — تفصیل کے لیے فیس کھولیں',
        bodyEn: 'Total ${formatPK(total)} outstanding — open fees for details',
        destinationId: 'student_fees',
      ));
    }
  }

  if (canViewAttendance && todayAbsent > 0) {
    alerts.add(ComputedAlert(
      id: 'absence-today',
      icon: Icons.person_off_outlined,
      titleUrdu: 'آج $todayAbsent طلبہ غیر حاضر',
      titleEn: '$todayAbsent students absent today',
      bodyUrdu: 'آج کی حاضری دیکھیں',
      bodyEn: "See today's attendance",
      destinationId: 'attendance',
    ));
  }

  if (canViewResults) {
    final published = exams
        .where((e) =>
            e.status == ExamStatus.published || e.status == ExamStatus.locked)
        .toList(growable: false);
    if (published.isNotEmpty) {
      final n = published.length;
      alerts.add(ComputedAlert(
        id: 'results-published',
        icon: Icons.emoji_events_outlined,
        titleUrdu: '$n امتحانات کے نتائج شائع شدہ',
        titleEn: 'Results published for $n exams',
        bodyUrdu: 'نتائج دیکھیں',
        bodyEn: 'See results',
        destinationId: 'results',
      ));
    }
  }

  if (canViewHomework && homeworkDueSoon > 0) {
    alerts.add(ComputedAlert(
      id: 'homework-due',
      icon: Icons.assignment_outlined,
      titleUrdu: '$homeworkDueSoon گھر کے کام آج/کل مکمل کرنے ہیں',
      titleEn: '$homeworkDueSoon homework due today/tomorrow',
      bodyUrdu: 'گھر کا کام کھول کر جانچ دیکھیں',
      bodyEn: 'Open homework to check completion',
      destinationId: 'homework',
    ));
  }

  // Phase 15c: overdue fee installments (schedule layer over fees).
  if (canViewFees && overdueInstallments > 0) {
    alerts.add(ComputedAlert(
      id: 'installment-overdue',
      icon: Icons.event_busy_outlined,
      titleUrdu: '$overdueInstallments قسطیں واجب الادا',
      titleEn: '$overdueInstallments installments overdue',
      bodyUrdu:
          'کل ${formatPK(overdueInstallmentAmount)} روپے کی قسطیں باقی ہیں — واجبات کھولیں',
      bodyEn:
          '${formatPK(overdueInstallmentAmount)} in installments overdue — open dues',
      destinationId: 'student_fees',
    ));
  }

  return alerts;
}

/// Live alerts for the notifications screen. Loading or failed sources
/// simply contribute nothing — the section stays empty until data
/// arrives (the inbox below keeps its own loading/error states).
final computedAlertsProvider = Provider<List<ComputedAlert>>((ref) {
  final balances = ref.watch(outstandingBalancesProvider).valueOrNull ??
      const <OutstandingBalanceView>[];
  final todayAbsent =
      ref.watch(dashboardStatsProvider).valueOrNull?.todayAbsent ?? 0;
  final exams = ref.watch(allExamsProvider).valueOrNull ?? const <Exam>[];
  final canViewFees =
      ref.watch(hasPermissionProvider(AppPermissions.viewFees)) ||
          ref.watch(hasPermissionProvider(AppPermissions.collectFees));
  final canViewAttendance =
      ref.watch(hasPermissionProvider(AppPermissions.viewAttendance)) ||
          ref.watch(hasPermissionProvider(AppPermissions.markAttendance));
  final canViewResults =
      ref.watch(hasPermissionProvider(AppPermissions.viewResults)) ||
          ref.watch(hasPermissionProvider(AppPermissions.viewExams));
  final canViewHomework =
      ref.watch(hasPermissionProvider(AppPermissions.viewHomework)) ||
          ref.watch(hasPermissionProvider(AppPermissions.assignHomework)) ||
          ref.watch(hasPermissionProvider(AppPermissions.markHomework));
  final homeworkDueSoon = canViewHomework
      ? ref.watch(homeworkDueSoonCountProvider).valueOrNull ?? 0
      : 0;
  // Phase 15c: overdue installments derived from active plans +
  // fees.amount_paid (same source as dues; failure contributes 0).
  var overdueInstallments = 0;
  var overdueInstallmentAmount = 0.0;
  if (canViewFees) {
    final plans =
        ref.watch(activeInstallmentPlansProvider).valueOrNull ?? const [];
    // PERF-C1: paid baseline for plan students only — previously
    // this watched the entire fee history.
    final idsKey =
        (plans.map((p) => p.studentId).toSet().toList()..sort()).join(',');
    final paidByStudent =
        ref.watch(feePaidTotalsProvider(idsKey)).valueOrNull ??
            const <String, double>{};
    final now = DateTime.now();
    for (final plan in plans) {
      final next = plan.nextDue(paidByStudent[plan.studentId] ?? 0, now);
      if (next != null && next.state == InstallmentState.overdue) {
        overdueInstallments++;
        overdueInstallmentAmount += next.remainingPaisa / 100;
      }
    }
  }
  return buildComputedAlerts(
    balances: balances,
    todayAbsent: todayAbsent,
    exams: exams,
    canViewFees: canViewFees,
    canViewAttendance: canViewAttendance,
    canViewResults: canViewResults,
    homeworkDueSoon: homeworkDueSoon,
    canViewHomework: canViewHomework,
    overdueInstallments: overdueInstallments,
    overdueInstallmentAmount: overdueInstallmentAmount,
  );
});

/// Phase 7 — computed alerts (in-app notifications).
///
/// * The pure builder [buildComputedAlerts] from fixture data: fee-due
///   aggregation (only overdue students, combined remaining), today's
///   absence, published/locked results — and the honest empty cases
///   (no overdue → no alert; nothing published → no alert).
/// * Permission gating: an alert never appears for a role that cannot
///   see its destination.
/// * The provider wires the real sources ([outstandingBalancesProvider],
///   [dashboardStatsProvider], [allExamsProvider]) through overrides.
/// * Tapping an alert card on the notifications screen navigates to
///   the right destination ([shellNavRequestProvider]).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/notifications/computed_alerts.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/presentation/screens/common/notifications_screen.dart';
import 'package:madrasa_360/presentation/shell/shell_nav.dart';
import 'package:madrasa_360/presentation/viewmodels/finance/finance_overview_provider.dart';
import 'package:madrasa_360/presentation/viewmodels/finance/financial_views.dart';
import 'package:madrasa_360/providers/admin_dashboard_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/homework_provider.dart';
import 'package:madrasa_360/providers/result_provider.dart';

String _isoDate(DateTime dt) =>
    '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

Fee _fee({
  required String id,
  required String studentId,
  required String studentName,
  required double amountDue,
  required double amountPaid,
  required String dueDate,
  FeeStatus status = FeeStatus.pending,
}) =>
    Fee(
      id: id,
      tenantId: 't1',
      studentId: studentId,
      studentName: studentName,
      studentClass: 'درجہ اولیٰ',
      month: '2026-11',
      amountDue: amountDue,
      amountPaid: amountPaid,
      dueDate: dueDate,
      status: status,
    );

Exam _exam({required String id, ExamStatus status = ExamStatus.draft}) => Exam(
      id: id,
      tenantId: 't1',
      name: 'امتحان $id',
      examDate: '2026-12-01',
      totalMarks: 100,
      status: status,
    );

void main() {
  group('buildComputedAlerts — pure builder from fixture data', () {
    final past = _isoDate(DateTime.now().subtract(const Duration(days: 5)));
    final future = _isoDate(DateTime.now().add(const Duration(days: 30)));

    test('fee-due aggregates overdue students with their combined total', () {
      final balances = OutstandingBalanceView.aggregate([
        _fee(
            id: 'f1',
            studentId: 's1',
            studentName: 'Ahmed',
            amountDue: 5000,
            amountPaid: 0,
            dueDate: past),
        _fee(
            id: 'f2',
            studentId: 's2',
            studentName: 'Bilal',
            amountDue: 3000,
            amountPaid: 1000,
            dueDate: past),
        // Not overdue: due in future, unpaid but not past due.
        _fee(
            id: 'f3',
            studentId: 's3',
            studentName: 'Hassan',
            amountDue: 4000,
            amountPaid: 0,
            dueDate: future),
        // Fully paid: excluded from the aggregate entirely.
        _fee(
            id: 'f4',
            studentId: 's4',
            studentName: 'Usman',
            amountDue: 2000,
            amountPaid: 2000,
            dueDate: past,
            status: FeeStatus.paid),
      ]);
      final alerts = buildComputedAlerts(
        balances: balances,
        todayAbsent: 0,
        exams: const [],
        canViewFees: true,
        canViewAttendance: true,
        canViewResults: true,
      );
      expect(alerts.length, 1);
      final fee = alerts.single;
      expect(fee.id, 'fee-due');
      expect(fee.destinationId, 'student_fees');
      expect(fee.titleUrdu, contains('2'));
      // 5000 + (3000 − 1000) = 7000 remaining.
      expect(fee.bodyUrdu, contains('7,000'));
    });

    test('no overdue rows → no fee alert (honest empty)', () {
      final balances = OutstandingBalanceView.aggregate([
        _fee(
            id: 'f1',
            studentId: 's1',
            studentName: 'Ahmed',
            amountDue: 4000,
            amountPaid: 0,
            dueDate: future),
      ]);
      final alerts = buildComputedAlerts(
        balances: balances,
        todayAbsent: 0,
        exams: const [],
        canViewFees: true,
        canViewAttendance: true,
        canViewResults: true,
      );
      expect(alerts, isEmpty);
    });

    test('absence alert appears only when todayAbsent > 0', () {
      final withAbsent = buildComputedAlerts(
        balances: const [],
        todayAbsent: 3,
        exams: const [],
        canViewFees: true,
        canViewAttendance: true,
        canViewResults: true,
      );
      expect(withAbsent.map((a) => a.id), contains('absence-today'));
      expect(
          withAbsent.singleWhere((a) => a.id == 'absence-today').destinationId,
          'attendance');

      final none = buildComputedAlerts(
        balances: const [],
        todayAbsent: 0,
        exams: const [],
        canViewFees: true,
        canViewAttendance: true,
        canViewResults: true,
      );
      expect(none, isEmpty);
    });

    test('results alert counts published + locked, never drafts', () {
      final alerts = buildComputedAlerts(
        balances: const [],
        todayAbsent: 0,
        exams: [
          _exam(id: 'e1', status: ExamStatus.published),
          _exam(id: 'e2', status: ExamStatus.locked),
          _exam(id: 'e3', status: ExamStatus.draft),
        ],
        canViewFees: true,
        canViewAttendance: true,
        canViewResults: true,
      );
      expect(alerts.length, 1);
      expect(alerts.single.id, 'results-published');
      expect(alerts.single.titleUrdu, contains('2'));
      expect(alerts.single.destinationId, 'results');

      final none = buildComputedAlerts(
        balances: const [],
        todayAbsent: 0,
        exams: [_exam(id: 'e1', status: ExamStatus.draft)],
        canViewFees: true,
        canViewAttendance: true,
        canViewResults: true,
      );
      expect(none, isEmpty);
    });

    test('permission gating hides alerts the role cannot see', () {
      final balances = OutstandingBalanceView.aggregate([
        _fee(
            id: 'f1',
            studentId: 's1',
            studentName: 'Ahmed',
            amountDue: 5000,
            amountPaid: 0,
            dueDate: past),
      ]);
      final alerts = buildComputedAlerts(
        balances: balances,
        todayAbsent: 3,
        exams: [_exam(id: 'e1', status: ExamStatus.published)],
        canViewFees: false,
        canViewAttendance: false,
        canViewResults: true,
      );
      expect(alerts.map((a) => a.id), ['results-published']);
    });
  });

  group('computedAlertsProvider — wired to the real sources', () {
    test('provider aggregates from overridden sources', () async {
      final past = _isoDate(DateTime.now().subtract(const Duration(days: 5)));
      final balances = OutstandingBalanceView.aggregate([
        _fee(
            id: 'f1',
            studentId: 's1',
            studentName: 'Ahmed',
            amountDue: 5000,
            amountPaid: 0,
            dueDate: past),
      ]);
      final container = ProviderContainer(overrides: [
        outstandingBalancesProvider.overrideWithValue(AsyncData(balances)),
        dashboardStatsProvider.overrideWith((ref) async => const DashboardStats(
              totalStudents: 10,
              totalTeachers: 2,
              totalStaff: 3,
              totalClasses: 2,
              todayPresent: 7,
              todayAbsent: 2,
              todayLeave: 0,
              pendingFees: 0,
              collectedThisMonth: 0,
              monthlyTarget: 0,
              monthLabel: '',
              recentActivities: [],
            )),
        allExamsProvider.overrideWith(
            (ref) async => [_exam(id: 'e1', status: ExamStatus.published)]),
        hasPermissionProvider(AppPermissions.viewFees).overrideWithValue(true),
        hasPermissionProvider(AppPermissions.viewAttendance)
            .overrideWithValue(true),
        hasPermissionProvider(AppPermissions.viewResults)
            .overrideWithValue(true),
        hasPermissionProvider(AppPermissions.viewHomework)
            .overrideWithValue(true),
        homeworkDueSoonCountProvider.overrideWith((ref) async => 2),
      ]);
      addTearDown(container.dispose);

      // Let the async sources resolve first, then read the sync provider.
      await container.read(dashboardStatsProvider.future);
      await container.read(allExamsProvider.future);
      await container.read(homeworkDueSoonCountProvider.future);
      final alerts = container.read(computedAlertsProvider);
      expect(alerts.map((a) => a.id),
          ['fee-due', 'absence-today', 'results-published', 'homework-due']);
    });
  });

  group('notifications screen — tapping an alert navigates', () {
    testWidgets('fee alert tap requests the student_fees destination',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final past = _isoDate(DateTime.now().subtract(const Duration(days: 5)));
      final balances = OutstandingBalanceView.aggregate([
        _fee(
            id: 'f1',
            studentId: 's1',
            studentName: 'Ahmed',
            amountDue: 5000,
            amountPaid: 0,
            dueDate: past),
      ]);
      final container = ProviderContainer(overrides: [
        outstandingBalancesProvider.overrideWithValue(AsyncData(balances)),
        dashboardStatsProvider
            .overrideWith((ref) async => const DashboardStats.zero()),
        allExamsProvider.overrideWith((ref) async => const <Exam>[]),
        hasPermissionProvider(AppPermissions.viewFees).overrideWithValue(true),
        hasPermissionProvider(AppPermissions.viewAttendance)
            .overrideWithValue(true),
        hasPermissionProvider(AppPermissions.viewResults)
            .overrideWithValue(true),
        hasPermissionProvider(AppPermissions.viewHomework)
            .overrideWithValue(false),
        hasPermissionProvider(AppPermissions.assignHomework)
            .overrideWithValue(false),
        hasPermissionProvider(AppPermissions.markHomework)
            .overrideWithValue(false),
        inboxNotificationsProvider
            .overrideWith((ref) => Stream.value(const [])),
        unreadNotificationsCountProvider.overrideWith((ref) => Stream.value(0)),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: NotificationsScreen()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('آج کی تنبیہات'), findsOneWidget);
      expect(find.textContaining('فیس واجب الادا'), findsOneWidget);

      await tester.tap(find.textContaining('فیس واجب الادا'));
      await tester.pump();
      expect(container.read(shellNavRequestProvider), 'student_fees');
    });
  });
}

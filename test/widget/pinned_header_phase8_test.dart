/// Phase 8 — pinned-header audit fixes, at 360x780 with real fonts.
///
/// The profile screenshot that started this phase: the identity hero
/// was PINNED above a tiny scrollable settings strip (446dp of 780,
/// 57%). The audit found the same class on four more screens —
/// staff list (666dp, 85%), student profile (464dp, 59%),
/// notifications with three alerts (594dp, 76%) and parent fee
/// history (274dp, 35%). Each now scrolls as ONE list (the student
/// profile keeps only its TabBar pinned). These tests prove the
/// header actually scrolls away and the content below is reachable.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/notifications/computed_alerts.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/staff.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/admin/staff_list_screen.dart';
import 'package:madrasa_360/presentation/screens/common/notifications_screen.dart';
import 'package:madrasa_360/presentation/screens/common/profile_screen.dart';
import 'package:madrasa_360/presentation/screens/parent/fee_history_screen.dart';
import 'package:madrasa_360/presentation/screens/students/student_profile_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/parent_portal_provider.dart';
import 'package:madrasa_360/providers/staff_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Future<void> _loadRealFonts() async {
  for (final (family, asset) in [
    ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Bold.ttf'),
  ]) {
    final loader = FontLoader(family);
    loader.addFont(rootBundle.load(asset));
    await loader.load();
  }
}

/// Pumps [app] at 360x780 RTL with the real fonts and fails on any
/// thrown exception or layout overflow.
Future<void> _pump360(
  WidgetTester tester, {
  required Widget app,
  double textScale = 1.0,
}) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    previous?.call(details);
  };
  tester.view.physicalSize = const Size(360, 780);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: app),
        ),
      ),
    );
    await tester.pumpAndSettle();
  } finally {
    FlutterError.onError = previous;
  }
  expect(errors, isEmpty,
      reason: errors.map((e) => e.exceptionAsString()).join('\n'));
  expect(tester.takeException(), isNull);
}

const _student = Student(
  id: 's1',
  tenantId: 't1',
  rollNo: '101',
  name: 'محمد احمد',
  fatherName: 'محمد اسلم',
  darjaId: 'd1',
  darjaName: 'درجہ الف',
  classId: 'c1',
  className: 'جماعت الف — ناظرہ',
  section: 'الف',
);

Widget _profileApp() => ProviderScope(
      overrides: [
        currentTenantIdProvider.overrideWithValue('tenant-test'),
        userPermissionsProvider.overrideWithValue(const {'roles.assign'}),
        currentUserProvider.overrideWithValue(const AppUser(
          id: 'u1',
          email: 'demo_accountant@madrassa360.pk',
          name: 'محمد نواز',
          phone: '0300-0000004',
          role: UserRole.teacher,
        )),
        activeRoleKeysProvider.overrideWithValue(const ['accountant']),
        tenantBrandingProvider
            .overrideWith((ref) => Future.value(TenantBranding.fallback())),
      ],
      child: const ProfileScreen(),
    );

void main() {
  setUpAll(() async {
    await _loadRealFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  testWidgets('profile: hero scrolls away, logout reachable', (tester) async {
    await _pump360(tester, app: _profileApp());

    final nameBefore = tester.getTopLeft(find.text('محمد نواز')).dy;
    // The settings are one list with the hero: dragging scrolls both.
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();

    final logout = find.text('لاگ آؤٹ');
    expect(logout, findsOneWidget);
    expect(tester.getTopLeft(logout).dy, lessThan(780),
        reason: 'logout tile must be on screen after scrolling');
    // The hero moved up with the scroll (it is not pinned any more).
    final nameFinder = find.text('محمد نواز');
    if (nameFinder.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(nameFinder).dy, lessThan(nameBefore));
    }
  });

  testWidgets('profile: no overflow at 1.3x text scale', (tester) async {
    await _pump360(tester, app: _profileApp(), textScale: 1.3);
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('staff: search/chips/stats scroll with the list', (tester) async {
    final staff = [
      for (var i = 0; i < 10; i++)
        Staff(
          id: 'st$i',
          tenantId: 't1',
          name: 'استاد نمبر $i',
          fatherName: 'والد',
          designation: 'مدرس',
          phone: '0300-0000000',
          department: 'تعلیمی',
          joiningDate: '2024-01-01',
          salary: 50000,
        ),
    ];
    await _pump360(
      tester,
      app: ProviderScope(
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider
              .overrideWithValue(const {'staff.create', 'staff.view'}),
          allStaffProvider.overrideWith((ref) => Future.value(staff)),
        ],
        child: const StaffListScreen(),
      ),
    );

    final statsBefore = tester.getTopLeft(find.text('کل عملہ')).dy;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();

    // Stats moved up (scrolled away) and staff tiles are reachable.
    final statsFinder = find.text('کل عملہ');
    if (statsFinder.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(statsFinder).dy, lessThan(statsBefore));
    }
    expect(find.textContaining('استاد نمبر'), findsWidgets);
  });

  testWidgets('student profile: hero scrolls, TabBar stays pinned',
      (tester) async {
    await _pump360(
      tester,
      app: ProviderScope(
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider.overrideWithValue(const {
            'students.view',
            'fees.view',
            'attendance.view',
            'results.view',
          }),
          studentByIdProvider('s1')
              .overrideWith((ref) => Future.value(_student)),
        ],
        child: const StudentProfileScreen(studentId: 's1'),
      ),
    );

    final nameBefore = tester.getTopLeft(find.text('محمد احمد')).dy;
    // Drag the overview tab's list: the NestedScrollView scrolls the
    // hero away first, then the tab content.
    await tester.drag(find.byType(TabBarView), const Offset(0, -500));
    await tester.pumpAndSettle();

    final nameFinder = find.text('محمد احمد');
    if (nameFinder.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(nameFinder).dy, lessThan(nameBefore));
    }
    // TabBar is pinned directly under the app bar (56dp in this
    // harness) and still tappable.
    expect(tester.getTopLeft(find.byType(TabBar)).dy, closeTo(56, 1));
    expect(find.byType(TabBar).hitTestable(), findsOneWidget);
  });

  testWidgets('fee history: summary card scrolls with the tiles',
      (tester) async {
    final fees = [
      for (var i = 0; i < 6; i++)
        Fee(
          id: 'f$i',
          tenantId: 't1',
          studentId: 's1',
          studentName: 'محمد احمد',
          studentClass: 'جماعت الف',
          month: '2026-0${i + 1}',
          amountDue: 1000,
          amountPaid: 1000,
          dueDate: '2026-0${i + 1}-10',
          status: FeeStatus.paid,
        ),
    ];
    await _pump360(
      tester,
      app: ProviderScope(
        overrides: [
          parentChildrenProvider
              .overrideWith((ref) => Future.value([_student])),
          parentFeesProvider.overrideWith((ref) => Future.value(fees)),
        ],
        child: const FeeHistoryScreen(),
      ),
    );

    final summaryBefore = tester.getTopLeft(find.text('کل فیس')).dy;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();

    final summaryFinder = find.text('کل فیس');
    if (summaryFinder.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(summaryFinder).dy, lessThan(summaryBefore));
    }
    expect(find.text('2026-06'), findsWidgets);
  });

  testWidgets('notifications: header + alerts scroll with the inbox',
      (tester) async {
    await _pump360(
      tester,
      app: ProviderScope(
        overrides: [
          inboxNotificationsProvider
              .overrideWith((ref) => Stream.value(const [])),
          unreadNotificationsCountProvider
              .overrideWith((ref) => Stream.value(0)),
          computedAlertsProvider.overrideWithValue(const [
            ComputedAlert(
              id: 'fee-due',
              icon: Icons.payments_outlined,
              titleUrdu: 'فیس واجب الادا',
              titleEn: 'Fee due',
              bodyUrdu: '5 طلبہ کی فیس واجب الادا — کل 4,300 روپے',
              bodyEn: '5 students overdue',
              destinationId: 'student_fees',
            ),
            ComputedAlert(
              id: 'absence-today',
              icon: Icons.person_off_outlined,
              titleUrdu: 'آج کی غیر حاضری',
              titleEn: 'Absence',
              bodyUrdu: 'آج 3 طلبہ غیر حاضر',
              bodyEn: '3 absent',
              destinationId: 'attendance',
            ),
            ComputedAlert(
              id: 'results-published',
              icon: Icons.bar_chart_outlined,
              titleUrdu: 'نتائج شائع شدہ',
              titleEn: 'Results',
              bodyUrdu: '2 امتحانات کے نتائج شائع شدہ',
              bodyEn: '2 published',
              destinationId: 'results',
            ),
          ]),
        ],
        child: const NotificationsScreen(),
      ),
    );

    final alertBefore = tester.getTopLeft(find.text('فیس واجب الادا')).dy;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pumpAndSettle();

    final alertFinder = find.text('فیس واجب الادا');
    if (alertFinder.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(alertFinder).dy, lessThan(alertBefore));
    }
    // The inbox empty state is reachable below the alerts.
    expect(find.text('کوئی اطلاع نہیں'), findsOneWidget);
    expect(tester.getTopLeft(find.text('کوئی اطلاع نہیں')).dy, lessThan(780));
  });
}

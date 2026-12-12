// Wave 4 (W4C) navigation + invitations regression tests.
//
// What is real here (no mocks of the code under test):
//   REG-P2-007 — TenantPickerScreen replaces the whole stack on tenant
//     switch (pushAndRemoveUntil): the test pushes the picker from a
//     dummy previous-tenant screen and asserts BOTH the picker and the
//     screen below it are gone after the switch.
//   REG-P2-008 — MyClassesScreen tap + AttendanceScreen in-screen gate
//     both apply the shell's attendance-permission check
//     (attendance.mark OR attendance.view).
//   REG-P2-009 — PrincipalDashboardScreen with the tenant module set
//     still loading shows no module tiles and a skeleton instead of an
//     empty/denied state; a loaded empty set also hides the tiles.
//
// The dashboards read live providers; like the Phase 7b tests these
// override only the auth/announcement/module providers. All dashboard
// data providers bail to honest empty values with no tenant, so no
// Supabase client is ever constructed (the dummy Supabase init below
// only exists for the picker's flag read, which fails closed to false).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/constants/app_strings.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/presentation/screens/auth/tenant_picker_screen.dart';
import 'package:madrasa_360/presentation/screens/dashboards/my_classes_screen.dart';
import 'package:madrasa_360/presentation/screens/dashboards/principal_dashboard.dart';
import 'package:madrasa_360/presentation/screens/teacher/attendance_screen.dart';
import 'package:madrasa_360/presentation/shell/app_shell.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/academic_calendar_provider.dart';
import 'package:madrasa_360/providers/attendance_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

const _testUser = AppUser(
  id: 'u1',
  email: 'test@example.com',
  name: 'ٹیسٹ صارف',
  role: UserRole.teacher,
);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  // ── REG-P2-009 ────────────────────────────────────────────────

  ProviderContainer principalContainer({
    required Set<String> permissions,
    required Override modulesOverride,
  }) {
    final c = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(_testUser),
      userPermissionsProvider.overrideWithValue(permissions),
      activeRoleKeysProvider.overrideWithValue(const []),
      announcementListProvider.overrideWithValue(const []),
      modulesOverride,
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<void> pumpPrincipal(
    WidgetTester tester,
    ProviderContainer c, {
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(home: Scaffold(body: PrincipalDashboardScreen())),
      ),
    );
    // The loading case renders M360LoadingState, whose shimmer repeats
    // forever — pumpAndSettle can never settle while it is on screen,
    // so that test pumps manually instead.
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  const principalPermissions = {
    AppPermissions.viewStudents,
    AppPermissions.viewFees,
    AppPermissions.collectFees,
    AppPermissions.viewDarjas,
  };

  group('REG-P2-009 module gating fails closed', () {
    testWidgets('loading module set shows no module tiles, only a skeleton',
        (tester) async {
      final c = principalContainer(
        permissions: principalPermissions,
        // A future that never completes: the module set stays loading.
        modulesOverride: tenantModulesProvider.overrideWith((ref) {
          final never = Completer<Set<String>>();
          return never.future;
        }),
      );
      await pumpPrincipal(tester, c, settle: false);

      // Module-gated tiles are hidden while loading…
      expect(find.text('آج کی فیس وصولی'), findsNothing);
      expect(find.text('بقایا فیس'), findsNothing);
      expect(find.text('فعال کلاسز'), findsNothing);
      // …but non-module tiles still render…
      expect(find.text('کل طلبہ'), findsOneWidget);
      // …and the empty task list is a skeleton, never "all done".
      expect(find.byType(M360LoadingState), findsWidgets);
      expect(find.text('سب امور مکمل'), findsNothing);
      expect(find.text('رسائی نہیں'), findsNothing);
    });

    testWidgets('loaded empty module set still hides module tiles',
        (tester) async {
      final c = principalContainer(
        permissions: principalPermissions,
        modulesOverride:
            tenantModulesProvider.overrideWith((ref) async => <String>{}),
      );
      await pumpPrincipal(tester, c);

      expect(find.text('آج کی فیس وصولی'), findsNothing);
      expect(find.text('بقایا فیس'), findsNothing);
      expect(find.text('فعال کلاسز'), findsNothing);
      expect(find.text('کل طلبہ'), findsOneWidget);
      // Modules resolved: the honest empty state may now appear.
      expect(find.text('سب امور مکمل'), findsOneWidget);
    });

    testWidgets('loaded modules show their tiles', (tester) async {
      final c = principalContainer(
        permissions: principalPermissions,
        modulesOverride: tenantModulesProvider
            .overrideWith((ref) async => {'fees', 'academics'}),
      );
      await pumpPrincipal(tester, c);

      expect(find.text('آج کی فیس وصولی'), findsOneWidget);
      expect(find.text('بقایا فیس'), findsOneWidget);
      expect(find.text('فعال کلاسز'), findsOneWidget);
    });
  });

  // ── REG-P2-007 ────────────────────────────────────────────────

  group('REG-P2-007 tenant switch replaces the whole stack', () {
    testWidgets('back cannot return to the previous tenant shell',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final fakeAuth = FakeAuthRepository();
      addTearDown(fakeAuth.dispose);
      final container = ProviderContainer(overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        tenantMembershipsProvider.overrideWith((ref) async => const [
              TenantMembership(
                tenantId: 't1',
                role: 'teacher',
                tenantName: 'ٹیسٹ مدرسہ',
              ),
              TenantMembership(
                tenantId: 't2',
                role: 'teacher',
                tenantName: 'دوسرا مدرسہ',
              ),
            ]),
        tenantBrandingProvider
            .overrideWith((ref) async => TenantBranding.fallback()),
        unreadNotificationsCountProvider.overrideWith((ref) => Stream.value(0)),
        currentUserProvider.overrideWithValue(fakeTeacherUser()),
        activeRoleKeysProvider.overrideWithValue(const <String>[]),
        userPermissionsProvider.overrideWithValue(<String>{}),
        announcementListProvider.overrideWithValue(const []),
      ]);
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: _PickerLauncher()),
        ),
      );
      await tester.pumpAndSettle();

      // Open the picker from the dummy previous-tenant screen.
      await tester.tap(find.text('ادارہ تبدیل کریں'));
      await tester.pumpAndSettle();
      expect(find.byType(TenantPickerScreen), findsOneWidget);

      // Switch tenant.
      await tester.tap(find.text('دوسرا مدرسہ'));
      await tester.pumpAndSettle();

      // The picker is gone AND the screen below it is gone:
      // pushAndRemoveUntil leaves exactly one route (the new AppShell).
      // With the old pushReplacement, 'پچھلا ادارہ' would still be here.
      expect(find.byType(TenantPickerScreen), findsNothing);
      expect(find.text('پچھلا ادارہ'), findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
    });
  });

  // ── REG-P2-008 ────────────────────────────────────────────────

  const assignment = TeacherClassAssignment(
    id: 'a1',
    tenantId: 't1',
    teacherUserId: 'user-teacher-1',
    classId: 'c1',
    className: 'پہلی جماعت',
    subject: 'قرآن',
    academicYear: '2026',
  );

  ProviderContainer myClassesContainer({
    required Set<String> permissions,
  }) {
    final c = ProviderContainer(overrides: [
      teacherAssignmentsProvider
          .overrideWith((ref) async => const [assignment]),
      userPermissionsProvider.overrideWithValue(permissions),
      // Providers the pushed AttendanceScreen needs (allowed path only).
      currentTenantIdProvider.overrideWithValue('t1'),
      teacherAssignedClassesProvider.overrideWith(
        (ref) async => const [AssignedClass(id: 'c1', name: 'پہلی جماعت')],
      ),
      academicCalendarProvider.overrideWith(
        (ref) async => const AcademicCalendar(
          tenantId: 't1',
          timings: [
            AttendanceTiming(
              id: 'timing-default',
              tenantId: 't1',
              nameUrdu: 'روزانہ',
              isDefault: true,
            ),
          ],
          holidays: [],
          settings: TenantCalendarSettings(tenantId: 't1'),
        ),
      ),
      classAttendanceProvider.overrideWith(
        (ref, AttendanceParams params) async => <AttendanceRecord>[],
      ),
      pendingSyncCountProvider.overrideWith((ref) => Stream.value(0)),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<void> pumpMyClasses(
    WidgetTester tester,
    ProviderContainer c,
  ) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Scaffold(body: MyClassesScreen())),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('REG-P2-008 MyClasses attendance gate', () {
    testWidgets('tap without attendance permission is denied, stays put',
        (tester) async {
      final c = myClassesContainer(permissions: const {});
      await pumpMyClasses(tester, c);
      expect(find.text('پہلی جماعت'), findsOneWidget);

      await tester.tap(find.text('پہلی جماعت'));
      // Do NOT pumpAndSettle: the denial SnackBar auto-dismisses after
      // 4s and fake time would advance past it.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(AttendanceScreen), findsNothing);
      expect(
        find.text('آپ کو حاضری دیکھنے یا درج کرنے کی اجازت نہیں ہے'),
        findsOneWidget,
      );
    });

    testWidgets('tap with attendance.mark opens the marking screen',
        (tester) async {
      final c = myClassesContainer(
        permissions: {AppPermissions.markAttendance},
      );
      await pumpMyClasses(tester, c);

      await tester.tap(find.text('پہلی جماعت'));
      await tester.pumpAndSettle();

      expect(find.byType(AttendanceScreen), findsOneWidget);
    });
  });

  group('REG-P2-008 AttendanceScreen in-screen gate', () {
    testWidgets('without attendance permission shows no roster, no save',
        (tester) async {
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(<String>{}),
        teacherAssignedClassesProvider.overrideWith(
          (ref) async => const [AssignedClass(id: 'c1', name: 'Class 1')],
        ),
        classAttendanceProvider.overrideWith(
          (ref, AttendanceParams params) async => [
            AttendanceRecord(
              id: 'att-1',
              tenantId: 't1',
              studentId: 's1',
              studentName: 'Ali Raza',
              studentRollNo: '101',
              classId: 'c1',
              teacherId: 'user-teacher-1',
              date: '2026-09-25',
              status: AttendanceStatus.present,
            ),
          ],
        ),
        pendingSyncCountProvider.overrideWith((ref) => Stream.value(0)),
      ]);
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AttendanceScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('رسائی نہیں'), findsOneWidget);
      expect(find.text('Ali Raza'), findsNothing);
      expect(find.text(AppStrings.saveAttendance), findsNothing);
      expect(find.text(AppStrings.markAllPresent), findsNothing);
    });
  });
}

/// Dummy previous-tenant screen: stands in for the AppShell that pushes
/// the tenant picker from its app-bar chip (REG-P2-007).
class _PickerLauncher extends StatelessWidget {
  const _PickerLauncher();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('پچھلا ادارہ'),
            ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const TenantPickerScreen(),
                ),
              ),
              child: const Text('ادارہ تبدیل کریں'),
            ),
          ],
        ),
      ),
    );
  }
}

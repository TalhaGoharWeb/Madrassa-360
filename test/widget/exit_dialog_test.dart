/// Phase 5 — close-app confirmation dialog, at 360dp.
///
/// * system back at the shell root (no in-shell history) shows the
///   «ایپ بند کریں؟» dialog;
/// * «منسوخ کریں» dismisses it and stays in the app;
/// * «ہاں، بند کریں» calls the exit path (SystemNavigator.pop);
/// * system back with in-shell history pops the history first and shows
///   no dialog; the dialog only appears once the root is reached again.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';
import 'package:madrasa_360/core/platform/exit_confirmation.dart';
import 'package:madrasa_360/core/services/storage_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/shell/app_shell.dart';
import 'package:madrasa_360/providers/attendance_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'attendance_screen_test.dart' show FakeAttendanceRepository;
import 'fake_auth_repository.dart';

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

Future<void> _pumpShell(WidgetTester tester) async {
  final fakeAuth = FakeAuthRepository();
  final fakeAttendance = FakeAttendanceRepository();
  addTearDown(fakeAuth.dispose);
  final container = ProviderContainer(
    overrides: [
      authRepositoryProvider.overrideWithValue(fakeAuth),
      currentTenantIdProvider.overrideWithValue('t1'),
      tenantMembershipsProvider.overrideWith(
        (ref) async => [
          const TenantMembership(
            tenantId: 't1',
            role: 'teacher',
            tenantName: 'ٹیسٹ مدرسہ',
          ),
        ],
      ),
      tenantBrandingProvider
          .overrideWith((ref) async => TenantBranding.fallback()),
      unreadNotificationsCountProvider.overrideWith((ref) => Stream.value(0)),
      userPermissionsProvider.overrideWithValue({
        AppPermissions.viewStudents,
        AppPermissions.markAttendance,
        AppPermissions.viewAttendance,
        AppPermissions.collectFees,
        AppPermissions.viewFees,
      }),
      teacherAssignedClassesProvider.overrideWith((ref) async => const []),
      classAttendanceProvider.overrideWith(
        (ref, params) async => const <AttendanceRecord>[],
      ),
      attendanceRepositoryProvider.overrideWithValue(fakeAttendance),
      pendingSyncCountProvider.overrideWith((ref) => Stream.value(0)),
      syncConflictsProvider.overrideWith((ref) => Stream.value(const [])),
      syncDeadLettersProvider.overrideWith((ref) => Stream.value(const [])),
      syncAuthRequiredProvider.overrideWith((ref) => Stream.value(false)),
      syncServerOutdatedProvider.overrideWith((ref) => Stream.value(false)),
      allFeesProvider.overrideWith((ref) async => const <Fee>[]),
      allStudentsProvider.overrideWith((ref) async => const <Student>[]),
      studentRegisterViewProvider.overrideWith(
        (ref, filter) async => const StudentRegisterView(
          students: [],
          classNames: [],
          total: 0,
          hasMore: false,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: const AppShell()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Future<void> _goToTab(WidgetTester tester, String navLabel) async {
  await tester.tap(
    find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text(navLabel),
    ),
  );
  await tester.pumpAndSettle();
}

/// Simulates the system back button (the Android back / back gesture)
/// by dispatching the popRoute platform message, then pumps the dialog
/// in. [tester.pageBack] cannot be used here: it looks for a visible
/// back button, and the shell root has none.
Future<void> _pressSystemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await _loadRealFonts();
    await StorageService.init();
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  group('Exit confirmation dialog (phase 5)', () {
    // Phase 12: exit confirmation is a process-wide latch shared with
    // the Windows window-close path; reset it between tests.
    setUp(ExitConfirmation.resetForTest);

    testWidgets('back at the shell root shows the exit dialog', (tester) async {
      await _pumpShell(tester);
      expect(find.text('ایپ بند کریں؟'), findsNothing);

      await _pressSystemBack(tester);

      expect(find.text('ایپ بند کریں؟'), findsOneWidget);
      expect(find.text('کیا آپ واقعی ایپ بند کرنا چاہتے ہیں؟'), findsOneWidget);
      expect(find.text('ہاں، بند کریں'), findsOneWidget);
      expect(find.text('منسوخ کریں'), findsOneWidget);
    });

    testWidgets('cancel dismisses the dialog and stays in the app',
        (tester) async {
      await _pumpShell(tester);
      await _pressSystemBack(tester);
      expect(find.text('ایپ بند کریں؟'), findsOneWidget);

      await tester.tap(find.text('منسوخ کریں'));
      await tester.pumpAndSettle();

      expect(find.text('ایپ بند کریں؟'), findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
    });

    testWidgets('confirm calls the exit path (SystemNavigator.pop)',
        (tester) async {
      final platformCalls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          platformCalls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await _pumpShell(tester);
      await _pressSystemBack(tester);
      expect(find.text('ایپ بند کریں؟'), findsOneWidget);

      await tester.tap(find.text('ہاں، بند کریں'));
      await tester.pump();

      expect(
        platformCalls.any((c) => c.method == 'SystemNavigator.pop'),
        isTrue,
        reason: 'confirm must exit via SystemNavigator.pop',
      );
    });

    testWidgets('back with history pops history first, no dialog',
        (tester) async {
      await _pumpShell(tester);
      await _goToTab(tester, 'طلبہ');
      expect(find.text('طلبہ'), findsWidgets);

      // History exists: back returns to the dashboard tab, no dialog.
      await _pressSystemBack(tester);
      expect(find.text('ایپ بند کریں؟'), findsNothing);
      expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        0,
        reason: 'back with history must return to the dashboard tab',
      );

      // History is empty now: back shows the dialog.
      await _pressSystemBack(tester);
      expect(find.text('ایپ بند کریں؟'), findsOneWidget);
    });
  });
}

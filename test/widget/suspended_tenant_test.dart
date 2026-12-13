/// Widget tests for the login-time suspension gate (REG-P2-016).
///
/// Implementation files under test:
///   lib/presentation/screens/auth/login_screen.dart
///   lib/presentation/screens/auth/tenant_picker_screen.dart
///   lib/presentation/screens/auth/suspended_screen.dart
///   lib/providers/auth_provider.dart (login gate + selectTenant gate)
///   lib/data/repositories/auth_repository.dart (TenantAccess)
///
/// Fakes: [FakeAuthRepository] overrides [authRepositoryProvider];
/// `tenantMembershipsProvider` is overridden with fixture memberships;
/// `checkTenantAccessHandler` on the fake answers the RPC so no network
/// is touched for the gate itself (the account-active / platform-admin
/// probes still hit the dummy Supabase URL and fail closed to null, which
/// is the offline-tolerance path).

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_strings.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/data/repositories/auth_repository.dart';
import 'package:madrasa_360/presentation/screens/auth/login_screen.dart';
import 'package:madrasa_360/presentation/screens/auth/suspended_screen.dart';
import 'package:madrasa_360/presentation/screens/auth/tenant_picker_screen.dart';
import 'package:madrasa_360/presentation/screens/dashboards/role_home.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

/// Asset bundle for widget tests: the login screen shows the real app logo
/// via Image.asset, which the flutter_test asset bundle cannot resolve.
/// Serve a 1x1 transparent PNG for any image request instead of failing the
/// test (same approach as login_screen_test.dart).
class _TestAssetBundle extends CachingAssetBundle {
  /// A 1x1 transparent PNG, served for any image asset request.
  static final ByteData _pixels = ByteData.view(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  ).buffer);

  @override
  Future<ByteData> load(String key) async => _pixels;

  @override
  Future<String> loadString(String key, {bool cache = true}) =>
      Future.value('');
}

const _suspendedAccess = TenantAccess(
  allowed: false,
  reason: 'suspended',
  suspensionReason: 'فیس عدم ادائیگی',
  adminMessage: 'براہ کرم منتظم سے رابطہ کریں',
  expiresAt: null,
);

TenantAccess _suspendedWithExpiry() => TenantAccess(
      allowed: false,
      reason: 'suspended',
      suspensionReason: 'فیس عدم ادائیگی',
      adminMessage: 'براہ کرم منتظم سے رابطہ کریں',
      expiresAt: DateTime.parse('2026-12-31T00:00:00+00:00'),
    );

const _allowedAccess = TenantAccess(allowed: true, reason: 'ok');

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Dummy init: only needed so SupabaseService.client exists.
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeAuth.sessionUser = fakeTeacherUser();
    fakeAuth.signInHandler = (_, __) async => fakeTeacherUser();
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    fakeAuth.dispose();
    await db.close();
  });

  List<TenantMembership> singleMembership() => const [
        TenantMembership(
          tenantId: 'tenant-1',
          role: 'madrasa_admin',
          tenantName: 'Test Madrasa One',
          tenantNameUrdu: 'ٹیسٹ مدرسہ اول',
        ),
      ];

  List<TenantMembership> twoMemberships() => const [
        TenantMembership(
          tenantId: 'tenant-1',
          role: 'madrasa_admin',
          tenantName: 'Test Madrasa One',
          tenantNameUrdu: 'ٹیسٹ مدرسہ اول',
        ),
        TenantMembership(
          tenantId: 'tenant-2',
          role: 'teacher',
          tenantName: 'Test Madrasa Two',
        ),
      ];

  Future<ProviderContainer> pumpLogin(
    WidgetTester tester, {
    required List<TenantMembership> memberships,
  }) async {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        tenantMembershipsProvider.overrideWith(
          (ref) async => memberships,
        ),
        appDatabaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: DefaultAssetBundle(
          bundle: _TestAssetBundle(),
          child: const MaterialApp(home: LoginScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<ProviderContainer> pumpPicker(
    WidgetTester tester, {
    required List<TenantMembership> memberships,
  }) async {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        tenantMembershipsProvider.overrideWith(
          (ref) async => memberships,
        ),
        appDatabaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: TenantPickerScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Finder emailField() =>
      find.widgetWithText(TextFormField, 'اپنا ای میل درج کریں');
  Finder passwordField() =>
      find.widgetWithText(TextFormField, 'اپنا پاس ورڈ درج کریں');
  Finder loginButton() =>
      find.widgetWithText(ElevatedButton, AppStrings.loginButton);

  group('login-time suspension gate (single membership)', () {
    testWidgets('suspended tenant shows the suspended screen, never the shell',
        (tester) async {
      fakeAuth.checkTenantAccessHandler = (_) async => _suspendedWithExpiry();
      final container =
          await pumpLogin(tester, memberships: singleMembership());

      await tester.enterText(emailField(), 'teacher@test.local');
      await tester.enterText(passwordField(), 'secret123');
      await tester.ensureVisible(loginButton());
      await tester.pumpAndSettle();
      await tester.tap(loginButton());
      await tester.pumpAndSettle();

      // The gate fired: suspended route, active tenant cleared, and the
      // suspended screen renders the RPC's reason / message / expiry.
      expect(container.read(authProvider).route, AuthRoute.suspended);
      expect(container.read(activeTenantIdProvider), isNull);
      expect(find.byType(SuspendedScreen), findsOneWidget);
      expect(find.text('ادارہ معطل ہے'), findsOneWidget);
      expect(find.text('Test Madrasa One'), findsOneWidget);
      expect(find.text('فیس عدم ادائیگی'), findsOneWidget);
      expect(find.text('براہ کرم منتظم سے رابطہ کریں'), findsOneWidget);
      expect(find.text('معطلی کی میعاد: 31/12/2026'), findsOneWidget);
      // Single membership: no "pick another institution" escape hatch.
      expect(find.text('دوسرا ادارہ منتخب کریں'), findsNothing);
      // The shell was never entered.
      expect(find.byType(RoleHomeScreen), findsNothing);
      expect(find.byType(LoginScreen), findsNothing);
    });

    testWidgets('allowed tenant still enters the app after login',
        (tester) async {
      fakeAuth.checkTenantAccessHandler = (_) async => _allowedAccess;
      final container =
          await pumpLogin(tester, memberships: singleMembership());

      await tester.enterText(emailField(), 'teacher@test.local');
      await tester.enterText(passwordField(), 'secret123');
      await tester.ensureVisible(loginButton());
      await tester.pumpAndSettle();
      await tester.tap(loginButton());
      await tester.pumpAndSettle();

      expect(container.read(authProvider).route, AuthRoute.home);
      expect(container.read(activeTenantIdProvider), 'tenant-1');
      expect(find.byType(SuspendedScreen), findsNothing);
      expect(find.byType(RoleHomeScreen), findsOneWidget);
      container.dispose();
    });

    testWidgets('unknown gate answer (RPC failure) keeps the login flow',
        (tester) async {
      // Default fake handler returns null — offline tolerance: the user
      // still gets in; RLS enforces suspension server-side.
      final container =
          await pumpLogin(tester, memberships: singleMembership());

      await tester.enterText(emailField(), 'teacher@test.local');
      await tester.enterText(passwordField(), 'secret123');
      await tester.ensureVisible(loginButton());
      await tester.pumpAndSettle();
      await tester.tap(loginButton());
      await tester.pumpAndSettle();

      expect(container.read(authProvider).route, AuthRoute.home);
      expect(find.byType(SuspendedScreen), findsNothing);
      expect(find.byType(RoleHomeScreen), findsOneWidget);
      container.dispose();
    });
  });

  group('tenant-select suspension gate (multi membership)', () {
    testWidgets(
        'tapping a suspended tenant shows the suspended screen and '
        'does not switch the tenant', (tester) async {
      fakeAuth.checkTenantAccessHandler = (tenantId) async =>
          tenantId == 'tenant-2' ? _suspendedAccess : _allowedAccess;
      final container = await pumpPicker(tester, memberships: twoMemberships());

      await tester.tap(find.text('Test Madrasa Two'));
      await tester.pumpAndSettle();

      expect(container.read(authProvider).route, AuthRoute.suspended);
      expect(container.read(activeTenantIdProvider), isNull);
      expect(find.byType(SuspendedScreen), findsOneWidget);
      expect(find.text('ادارہ معطل ہے'), findsOneWidget);
      expect(find.text('Test Madrasa Two'), findsOneWidget);
      // Two memberships: the "pick another institution" escape hatch shows.
      expect(find.text('دوسرا ادارہ منتخب کریں'), findsOneWidget);
      expect(find.byType(RoleHomeScreen), findsNothing);

      // The escape hatch returns to the picker.
      await tester.tap(find.text('دوسرا ادارہ منتخب کریں'));
      await tester.pumpAndSettle();
      expect(find.byType(TenantPickerScreen), findsOneWidget);
      expect(find.byType(SuspendedScreen), findsNothing);
    });

    testWidgets('tapping an allowed tenant still enters the app',
        (tester) async {
      fakeAuth.checkTenantAccessHandler = (_) async => _allowedAccess;
      final container = await pumpPicker(tester, memberships: twoMemberships());

      await tester.tap(find.text('Test Madrasa One'));
      await tester.pumpAndSettle();

      expect(container.read(authProvider).route, AuthRoute.home);
      expect(container.read(activeTenantIdProvider), 'tenant-1');
      expect(find.byType(SuspendedScreen), findsNothing);
      expect(find.byType(RoleHomeScreen), findsOneWidget);
      container.dispose();
    });
  });
}

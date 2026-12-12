/// Phase 9 — desktop (Windows) audit pumps at 1280x800.
///
/// Existing coverage (phase 12/13) already pumps dashboard rail, finance,
/// fees, students, attendance, reports, licenses, profile, delegation,
/// scope and audit logs at desktop width. This file closes the gaps the
/// phase-9 audit found: the master-admin console dashboard, dark mode
/// at desktop width, and keyboard focus traversal (REG-P4-003).
///
/// Honest limit: these are layout/focus proofs in the test harness. The
/// Windows compile proof is the build-windows.yaml CI run; actually
/// running the installer/GUI needs a Windows PC.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/auth/login_screen.dart';
import 'package:madrasa_360/presentation/screens/common/profile_screen.dart';
import 'package:madrasa_360/presentation/screens/master_admin/master_dashboard_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class _TestAssetBundle extends CachingAssetBundle {
  static final ByteData _pixels = ByteData.view(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  ).buffer);

  @override
  Future<ByteData> load(String key) async => _pixels;

  @override
  Future<String> loadString(String key, {bool cache = true}) =>
      Future.value('');
}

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

void _desktopView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await _loadRealFonts();
    // Dummy init: master dashboard reads Supabase.instance directly;
    // queries against 127.0.0.1 fail fast into its honest error state.
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  testWidgets('master console dashboard fits 1280x800 (error state)',
      (tester) async {
    _desktopView(tester);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: const Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: MasterDashboardScreen()),
        ),
      ),
    );
    // Loading → failed queries → error/empty state. Pump in steps so
    // real async HTTP failures can land without pumpAndSettle hanging
    // on any periodic health timer.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(tester.takeException(), isNull);
    expect(find.byType(MasterDashboardScreen), findsOneWidget);
  });

  testWidgets('profile dark mode fits 1280x800 with dark surfaces',
      (tester) async {
    _desktopView(tester);
    await tester.pumpWidget(
      ProviderScope(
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
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.darkTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(body: ProfileScreen()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Dark scaffold actually applied (not the light background).
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(
        scaffold.backgroundColor ?? AppTheme.darkTheme.scaffoldBackgroundColor,
        AppColors.darkBackground);
    // The phase-9 update tile is reachable at desktop width too.
    await tester.scrollUntilVisible(find.text('اپ ڈیٹ چیک کریں'), 200);
    await tester.pumpAndSettle();
    expect(find.text('اپ ڈیٹ چیک کریں'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('login keyboard focus traverses email → password → onwards',
      (tester) async {
    _desktopView(tester);
    final fakeAuth = FakeAuthRepository();
    addTearDown(fakeAuth.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authRepositoryProvider.overrideWithValue(fakeAuth)],
        child: DefaultAssetBundle(
          bundle: _TestAssetBundle(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            home: const Directionality(
              textDirection: TextDirection.rtl,
              child: LoginScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final emailField =
        find.widgetWithText(TextFormField, 'اپنا ای میل درج کریں');
    final passwordField =
        find.widgetWithText(TextFormField, 'اپنا پاس ورڈ درج کریں');
    expect(emailField, findsOneWidget);
    expect(passwordField, findsOneWidget);

    bool fieldHasFocus(Finder field) {
      final editable = tester.widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      return editable.focusNode.hasFocus;
    }

    // Focus is visible: the field decoration defines a distinct
    // focused border (teal ring), not just the enabled border.
    final decorator = tester.widget<InputDecorator>(
      find.descendant(of: emailField, matching: find.byType(InputDecorator)),
    );
    expect(decorator.decoration.focusedBorder, isNotNull);
    expect(
      decorator.decoration.focusedBorder,
      isNot(decorator.decoration.enabledBorder),
    );

    await tester.tap(emailField);
    await tester.pumpAndSettle();
    expect(fieldHasFocus(emailField), isTrue);

    // Tab moves to the password field (not trapped on email).
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(fieldHasFocus(emailField), isFalse);
    expect(fieldHasFocus(passwordField), isTrue);

    // Tab again moves onwards (visibility toggle / login button) —
    // focus is never trapped inside the form.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(fieldHasFocus(passwordField), isFalse);
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(tester.takeException(), isNull);
  });
}

/// CODE-H1 — shell logout / session loss must land on the login screen.
///
/// Pre-fix: AppShell logout discarded guardedLogout's result and
/// never navigated (fresh login had replaced AuthGate, so nothing
/// watched auth state); MasterAdminShell had no logout at all; the
/// sync re-auth banner's signOutWithoutWipe also stranded the shell.
/// Session dead, shell + cached records still visible.
///
/// What is real here: SessionLossNavigator + the real AuthNotifier
/// state transitions (explicit logout through the master shell's
/// guarded flow, expiry via signOutWithoutWipe, and a bare SIGNED_OUT
/// flip), the real LoginScreen as the destination, and the real
/// MasterAdminShell at 360px in dark mode.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/services/storage_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/widgets/master_admin_guard.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/presentation/screens/auth/login_screen.dart';
import 'package:madrasa_360/presentation/screens/auth/session_loss_navigator.dart';
import 'package:madrasa_360/presentation/screens/master_admin/master_admin_shell.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

import 'fake_auth_repository.dart';

/// AuthNotifier seeded authenticated, with a bare session-loss flip
/// (what SIGNED_OUT / deactivation do to the state).
class _TestAuthNotifier extends AuthNotifier {
  _TestAuthNotifier(super.ref) {
    state = AuthState.authenticated(
      const AppUser(
        id: 'user-1',
        email: 'admin@test.local',
        name: 'منتظم',
        role: UserRole.admin,
      ),
      const {},
      isPlatformAdmin: true,
    );
  }

  void expireSession() => state = AuthState.unauthenticated();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await _loadRealFonts();
    await StorageService.init();
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
    // SecureWipe / cache clears ask path_provider for dirs.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );
  });

  ProviderContainer makeContainer(FakeAuthRepository fakeAuth) {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        authProvider.overrideWith((ref) => _TestAuthNotifier(ref)),
        appDatabaseProvider.overrideWithValue(db),
        tenantMembershipsProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    return container;
  }

  Future<void> pumpApp(
    WidgetTester tester,
    ProviderContainer container,
    Widget home, {
    Size size = const Size(800, 1200),
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme ?? AppTheme.lightTheme,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: home,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
      'session loss clears shell + pushed cached screen to login (CODE-H1)',
      (tester) async {
    final fakeAuth = FakeAuthRepository();
    addTearDown(fakeAuth.dispose);
    final container = makeContainer(fakeAuth);
    await pumpApp(
      tester,
      container,
      SessionLossNavigator(
        child: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const Scaffold(
                      body: Center(child: Text('CACHED-TENANT-RECORD')),
                    ),
                  ),
                ),
                child: const Text('SHELL-HOME'),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('SHELL-HOME'), findsOneWidget);

    // Push a detail screen with cached tenant data on top.
    await tester.tap(find.text('SHELL-HOME'));
    await tester.pumpAndSettle();
    expect(find.text('CACHED-TENANT-RECORD'), findsOneWidget);

    // Session dies (expiry / revocation) while the detail is on top.
    (container.read(authProvider.notifier) as _TestAuthNotifier)
        .expireSession();
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('CACHED-TENANT-RECORD'), findsNothing);
    expect(find.text('SHELL-HOME'), findsNothing);
  });

  testWidgets('signOutWithoutWipe (expiry path) navigates to login',
      (tester) async {
    final fakeAuth = FakeAuthRepository();
    addTearDown(fakeAuth.dispose);
    final container = makeContainer(fakeAuth);
    await pumpApp(
      tester,
      container,
      const SessionLossNavigator(
        child: Scaffold(body: Center(child: Text('SHELL-HOME'))),
      ),
    );
    expect(find.text('SHELL-HOME'), findsOneWidget);

    await container.read(authProvider.notifier).signOutWithoutWipe();
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('SHELL-HOME'), findsNothing);
  });

  testWidgets(
      'master shell at 360px dark: logout confirm cancel stays, '
      'confirmed logout lands on login', (tester) async {
    final fakeAuth = FakeAuthRepository();
    addTearDown(fakeAuth.dispose);
    final container = makeContainer(fakeAuth);
    await pumpApp(
      tester,
      container,
      const MasterAdminShell(),
      size: const Size(360, 800),
      theme: AppTheme.darkTheme,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(MasterAdminShell), findsOneWidget);
    expect(find.byIcon(Icons.logout), findsOneWidget);

    // Tap logout: SYNC-C1 guard — everything synced (empty DB), so
    // the plain confirmation appears. Cancel must stay in the shell.
    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();
    expect(find.text('کیا آپ واقعی لاگ آؤٹ کرنا چاہتے ہیں؟'), findsOneWidget);
    await tester.tap(find.text('منسوخ کریں'));
    await tester.pumpAndSettle();
    expect(find.byType(MasterAdminShell), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);

    // Confirm: real guardedLogout → AuthNotifier.logout (wipe) →
    // auth state flips → SessionLossNavigator clears to login.
    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();
    await tester.tap(find.text('لاگ آؤٹ').last);
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(MasterAdminShell), findsNothing);
    expect(container.read(authProvider).isAuthenticated, isFalse);
  });

  testWidgets('master guard deny panel: Urdu + sign-out lands on login',
      (tester) async {
    final fakeAuth = FakeAuthRepository();
    addTearDown(fakeAuth.dispose);
    final container = makeContainer(fakeAuth);
    await pumpApp(
      tester,
      container,
      const MasterAdminGuard(child: Text('SECRET-ADMIN-CHILD')),
    );
    await tester.pumpAndSettle();

    expect(find.text('رسائی نہیں ہے'), findsOneWidget);
    expect(find.text('SECRET-ADMIN-CHILD'), findsNothing);

    await tester.tap(find.text('لاگ آؤٹ'));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(container.read(authProvider).isAuthenticated, isFalse);
  });
}

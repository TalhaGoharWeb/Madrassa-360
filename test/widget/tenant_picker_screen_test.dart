/// Widget tests for the tenant picker screen.
///
/// Implementation files under test:
///   lib/presentation/screens/auth/tenant_picker_screen.dart
///   lib/core/services/tenant_context.dart   (TenantContext, TenantMembership,
///                                            tenantMembershipsProvider,
///                                            activeTenantIdProvider)
///   lib/providers/auth_provider.dart        (selectTenant → route home)
///   lib/presentation/screens/dashboards/role_home.dart (post-selection destination)
///
/// Fakes: [FakeAuthRepository] overrides [authRepositoryProvider];
/// `tenantMembershipsProvider` is overridden with two fixture memberships;
/// `appDatabaseProvider` gets an in-memory Drift database because the
/// post-selection [RoleHomeScreen] build watches [pendingSyncCountProvider].

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/presentation/screens/auth/tenant_picker_screen.dart';
import 'package:madrasa_360/presentation/screens/dashboards/role_home.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Real fonts — see dashboard_phase7a_test.dart: without them Urdu
    // text is measured with the test fallback font (~2x wider than
    // Nafees), which wraps stat-card labels and overflows the cards
    // under the phase-4 Nastaleeq value height.
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final (family, asset) in [
      ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
      ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
      ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Bold.ttf'),
    ]) {
      final loader = FontLoader(family);
      loader.addFont(rootBundle.load(asset));
      await loader.load();
    }
    // Dummy init: only needed so SupabaseService.client exists.
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  late AppDatabase db;

  List<TenantMembership> memberships() => const [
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

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    fakeAuth.dispose();
    await db.close();
  });

  Future<ProviderContainer> pumpPicker(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        tenantMembershipsProvider.overrideWith(
          (ref) async => memberships(),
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

  group('TenantPickerScreen', () {
    testWidgets('renders one tile per membership', (tester) async {
      await pumpPicker(tester);

      expect(find.text('ادارہ منتخب کریں'), findsOneWidget);
      expect(find.text('Test Madrasa One'), findsOneWidget);
      expect(find.text('Test Madrasa Two'), findsOneWidget);
      // Role chips use _roleLabel: 'منتظم (Madrasa admin)' and 'استاد (Teacher)'.
      expect(find.text('منتظم (Madrasa admin)'), findsOneWidget);
      expect(find.text('استاد (Teacher)'), findsOneWidget);
      // Tiles are canonical M360TappableCards (one per membership).
      expect(find.byType(M360TappableCard), findsNWidgets(2));
    });

    testWidgets(
        'tapping a tile selects the tenant, persists it, and enters the app',
        (tester) async {
      final container = await pumpPicker(tester);

      await tester.tap(find.text('Test Madrasa Two'));
      await tester.pumpAndSettle();

      // TenantContext switched + persisted under 'active_tenant_id'.
      expect(container.read(activeTenantIdProvider), 'tenant-2');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(TenantContext.prefsKey), 'tenant-2');

      // Auth route moved home and the role-aware home was pushed.
      expect(container.read(authProvider).route, AuthRoute.home);
      expect(find.byType(RoleHomeScreen), findsOneWidget);
      expect(find.byType(TenantPickerScreen), findsNothing);
      // PERF-H2: entering the shell starts the sync periodic timer;
      // dispose in-body so no timer outlives the test.
      container.dispose();
    });

    testWidgets('empty memberships show the empty state', (tester) async {
      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuth),
          tenantMembershipsProvider.overrideWith(
            (ref) async => <TenantMembership>[],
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

      expect(find.text('کوئی ادارہ دستیاب نہیں'), findsOneWidget);
    });
  });
}

/// Widget tests for the reports hub and its permission gating.
///
/// Implementation files under test:
///   lib/presentation/screens/reports/reports_hub_screen.dart
///   lib/core/reports/report_catalog.dart / report_params.dart
///   lib/core/services/tenant_context.dart        (currentTenantIdProvider)
///   lib/presentation/screens/dashboards/hostel_dashboard.dart
///        (a LIVE permission gate for the reports entry:
///         `can(AppPermissions.viewReports)` guards the 'رپورٹ' quick action)
///   lib/core/constants/app_permissions.dart
///
/// IMPORTANT — read before extending: [ReportsHubScreen] itself renders the
/// full static [ReportCatalog] for the active tab with NO per-report
/// permission filter (`ReportDefinition` has no permission field). The
/// permission gate lives one level up, on a dashboard's actions
/// ('رپورٹ' quick action). The gating tests below therefore target
/// [HostelDashboardScreen], a live dashboard carrying that gate.
///
/// Wave 5D (REG-P2-019): the gate group used to mount the dead
/// [AdminDashboardScreen] (unreachable in lib/); it was re-pointed here.
/// The dead screen's gate also required moduleOk('reports'); the live
/// dashboards gate the reports entry on the permission alone.
///
/// Fakes: [FakeAuthRepository] (auth); `appDatabaseProvider` gets an
/// in-memory Drift DB for the filter sheet's lookups; dashboard data
/// providers are overridden with zero/fallback values.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/reports/report_catalog.dart';
import 'package:madrasa_360/core/reports/report_params.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/presentation/screens/dashboards/hostel_dashboard.dart';
import 'package:madrasa_360/presentation/screens/reports/reports_hub_screen.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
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
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    fakeAuth.dispose();
    await db.close();
  });

  Future<ProviderContainer> pumpHub(
    WidgetTester tester, {
    String? tenantId,
  }) async {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue(tenantId),
        appDatabaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ReportsHubScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  group('ReportsHubScreen', () {
    testWidgets('no tenant → login prompt (empty state)', (tester) async {
      await pumpHub(tester, tenantId: null);

      expect(find.text('براہ کرم پہلے لاگ اِن کریں۔'), findsOneWidget);
      expect(find.byType(TabBar), findsOneWidget); // tabs still render
    });

    testWidgets('student tab lists the student report catalog', (tester) async {
      await pumpHub(tester, tenantId: 't1');

      final studentReports = ReportCatalog.byCategory(ReportCategory.student);
      expect(studentReports, isNotEmpty);
      // First catalog entry renders with its Urdu title.
      expect(find.text(studentReports.first.titleUr), findsOneWidget);
      // Admin-category reports are not on this tab.
      final adminReports = ReportCatalog.byCategory(ReportCategory.admin);
      if (adminReports.isNotEmpty) {
        expect(find.text(adminReports.first.titleUr), findsNothing);
      }
    });

    testWidgets('admin tab lists the admin report catalog', (tester) async {
      await pumpHub(tester, tenantId: 't1');

      await tester.tap(find.text('انتظامیہ'));
      await tester.pumpAndSettle();

      final adminReports = ReportCatalog.byCategory(ReportCategory.admin);
      expect(adminReports, isNotEmpty);
      expect(find.text(adminReports.first.titleUr), findsOneWidget);
    });

    testWidgets('filter sheet validates required student before preview',
        (tester) async {
      await pumpHub(tester, tenantId: 't1');

      // 'داخلہ فارم' needs a student (ReportCatalog).
      await tester.tap(find.text('داخلہ فارم'));
      await tester.pumpAndSettle();

      // No student selected → preview is rejected with the validation message.
      await tester.tap(find.text('پیش نظارہ'));
      await tester.pumpAndSettle();

      expect(find.text('براہ کرم طالب علم منتخب کریں۔'), findsOneWidget);
    });
  });

  group('Reports quick-action permission gate (HostelDashboardScreen)', () {
    Future<ProviderContainer> pumpDashboard(
      WidgetTester tester, {
      required Set<String> permissions,
    }) async {
      // Same override set as test/widget/dashboard_phase7b_test.dart
      // (_container): the dashboard reads the current user, role keys,
      // permissions, tenant modules and announcements — all overridden,
      // so no Supabase client is ever constructed.
      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuth),
          currentUserProvider.overrideWithValue(const AppUser(
            id: 'u1',
            email: 'test@example.com',
            name: 'ٹیسٹ صارف',
            role: UserRole.teacher,
          )),
          userPermissionsProvider.overrideWithValue(permissions),
          activeRoleKeysProvider.overrideWithValue(const ['warden']),
          announcementListProvider.overrideWithValue(const []),
          tenantModulesProvider
              .overrideWith((ref) async => {'hostel', 'reports'}),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          // Scaffold wrapper: the dashboard's quick-action tiles need a
          // Material ancestor (same pattern as dashboard_phase7b_test).
          child:
              const MaterialApp(home: Scaffold(body: HostelDashboardScreen())),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('reports action visible with view_reports permission',
        (tester) async {
      // viewHostel + the hostel module switch the quick-actions section
      // itself on; viewReports then adds the 'رپورٹ' action to it.
      await pumpDashboard(
        tester,
        permissions: {
          AppPermissions.viewHostel,
          AppPermissions.viewReports,
        },
      );

      expect(find.text('رپورٹ'), findsOneWidget);
    });

    testWidgets('reports action hidden without view_reports permission',
        (tester) async {
      await pumpDashboard(
        tester,
        permissions: {
          AppPermissions.viewHostel,
          AppPermissions.viewStudents,
        },
      );

      expect(find.text('رپورٹ'), findsNothing);
    });
  });
}

// Regression: dashboard «مدرسے کے شعبے» grey block (owner reports
// 13 Dec 2026, twice — second time on video after the ExpansionTile
// fix). The filmed block is a flat #C3C3C3 rectangle filling the
// viewport: Flutter's release-mode ErrorWidget grey / a card layer
// that failed to raster. Defences locked in here:
//  1. DashboardSection painting is plain (Card + conditional child):
//     no AnimatedSize, no Ink, no ExpansionTile.
//  2. The departments section renders its permission tiles in every
//     module state (pending / error / empty) — never a skeleton.
//  3. A throwing subtree renders the bounded Urdu HonestErrorCard,
//     never an unbounded grey box.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/design/m360_states.dart';
import 'package:madrasa_360/core/errors/honest_error_widget.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/common/profile_screen.dart';
import 'package:madrasa_360/presentation/screens/dashboards/principal_dashboard.dart';
import 'package:madrasa_360/presentation/widgets/dashboard/dashboard_section.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

ProviderContainer _container(
  Future<Set<String>> Function(Ref) modules,
) {
  final c = ProviderContainer(overrides: [
    currentUserProvider.overrideWithValue(const AppUser(
        id: 'u1', email: 't@e.com', name: 'الیاس', role: UserRole.teacher)),
    userPermissionsProvider.overrideWithValue({
      AppPermissions.viewStudents,
      AppPermissions.viewTeachers,
      AppPermissions.viewDarjas,
      AppPermissions.viewExams,
      AppPermissions.viewResults,
      AppPermissions.viewFees,
      AppPermissions.collectFees,
      AppPermissions.viewFinance,
      AppPermissions.viewReports,
      AppPermissions.viewStaff,
      AppPermissions.viewUsers,
      AppPermissions.createExams,
      AppPermissions.viewLibrary,
      AppPermissions.viewAttendance,
      AppPermissions.markAttendance,
      AppPermissions.viewAnnouncements,
      AppPermissions.createStudents,
    }),
    activeRoleKeysProvider.overrideWithValue(const ['mohtamim']),
    announcementListProvider.overrideWithValue(const []),
    tenantModulesProvider.overrideWith(modules),
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<void> _pumpDashboard(
  WidgetTester tester,
  ProviderContainer c,
) async {
  tester.view.physicalSize = const Size(720, 1480);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      theme: AppTheme.lightTheme,
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child!,
      ),
      home: const Scaffold(body: PrincipalDashboardScreen()),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _expandDepartments(WidgetTester tester) async {
  final header = find.text('مدرسے کے شعبے');
  expect(header, findsOneWidget,
      reason: 'departments header must render in every module state');
  await tester.scrollUntilVisible(header, 300,
      scrollable: find.byType(Scrollable).first);
  await tester.pump();
  await tester.tap(header);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUpAll(() async {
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
  });

  group('departments section in every module state', () {
    testWidgets('modules pending: tiles render, no skeleton in section',
        (tester) async {
      await _pumpDashboard(
        tester,
        _container((ref) => Completer<Set<String>>().future),
      );
      await _expandDepartments(tester);
      expect(find.text('طلبہ'), findsWidgets);
      expect(find.text('اساتذہ'), findsWidgets);
      expect(
        find.descendant(
          of: find.byType(DashboardSection),
          matching: find.byType(M360LoadingState),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('modules error: tiles render', (tester) async {
      await _pumpDashboard(
        tester,
        _container((ref) async => throw Exception('network')),
      );
      await _expandDepartments(tester);
      expect(find.text('طلبہ'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('modules empty: permission tiles render', (tester) async {
      await _pumpDashboard(
        tester,
        _container((ref) async => <String>{}),
      );
      await _expandDepartments(tester);
      expect(find.text('طلبہ'), findsWidgets);
      expect(find.text('مالی حساب'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('section painting stays plain: no AnimatedSize/Ink/Expansion',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: DashboardSection(
              title: 'مدرسے کے شعبے',
              icon: Icons.dashboard_outlined,
              initiallyExpanded: false,
              tiles: [
                SectionTile(
                    icon: Icons.people_outline, label: 'طلبہ', onTap: () {}),
                SectionTile(
                    icon: Icons.payments_outlined, label: 'فیس', onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(AnimatedSize), findsNothing);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.byType(Ink), findsNothing);
    await tester.tap(find.text('مدرسے کے شعبے'));
    await tester.pump();
    expect(find.text('طلبہ'), findsOneWidget);
    expect(find.text('فیس'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('throwing subtree shows bounded Urdu error card, not grey',
      (tester) async {
    final originalBuilder = ErrorWidget.builder;
    installHonestErrorWidget();
    try {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(children: [_Thrower()]),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(HonestErrorCard), findsOneWidget);
      expect(find.text('یہ حصہ لوڈ نہیں ہو سکا'), findsOneWidget);
      final size = tester.getSize(find.byType(HonestErrorCard));
      expect(size.height, lessThanOrEqualTo(176),
          reason: 'error card must stay bounded, never fill the viewport');
      // The framework reports the throw; consume it.
      expect(tester.takeException(), isNotNull);
    } finally {
      ErrorWidget.builder = originalBuilder;
    }
  });

  // Owner screenshot 13 Dec 2026 (profile): version rendered «1-0-0»,
  // «پاس ورڈتبدیل کریں» jammed, tiles excessively tall.
  testWidgets('profile tiles compact, version bidi-isolated', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentTenantIdProvider.overrideWithValue('tenant-test'),
          userPermissionsProvider.overrideWithValue(const {'roles.assign'}),
          currentUserProvider.overrideWithValue(const AppUser(
            id: 'u1',
            email: 't@e.com',
            name: 'الیاس',
            role: UserRole.teacher,
          )),
          activeRoleKeysProvider.overrideWithValue(const ['mohtamim']),
          tenantBrandingProvider
              .overrideWith((ref) => Future.value(TenantBranding.fallback())),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(body: ProfileScreen()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final versionTile = find.text('اپ ڈیٹ چیک کریں');
    await tester.scrollUntilVisible(versionTile, 200);
    await tester.pumpAndSettle();
    // Version subtitle carries LRI…PDI isolates around the digits.
    final subtitle =
        tester.widgetList<Text>(find.textContaining('موجودہ ورژن:')).single;
    expect(subtitle.data, contains('\u2066'));
    expect(subtitle.data, contains('\u2069'));
    // Tile row is compact: label+subtitle inkwell well under the old
    // ~92dp (height-2.0 styles + 14dp padding).
    final inkwell = find.ancestor(
      of: find.text('پاس ورڈ تبدیل کریں'),
      matching: find.byType(InkWell),
    );
    await tester.scrollUntilVisible(find.text('پاس ورڈ تبدیل کریں'), 200);
    await tester.pumpAndSettle();
    expect(tester.getSize(inkwell.first).height, lessThan(84));
    expect(tester.takeException(), isNull);
  });
}

class _Thrower extends StatelessWidget {
  const _Thrower();

  @override
  Widget build(BuildContext context) {
    throw StateError('boom');
  }
}

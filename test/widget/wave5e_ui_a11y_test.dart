/// Wave 5E (REG-P3/P4 UI + a11y + i18n) regression tests.
///
/// * Nastaleeq legibility floor (REG-P3-003): every AppTypography style
///   is >= 15sp with line height >= 2.0.
/// * Grey scale (REG-P3-005): AppColors carries grey50..grey900 + the
///   scrim token, with text-safe contrast on white.
/// * In-shell back history (REG-P3-016): the app-bar chevron pops the
///   history stack (with the previous destination in its tooltip)
///   instead of always jumping to the dashboard, and hides when there
///   is no history.
/// * Ctrl+K hint (REG-P4-002): shown on desktop, hidden on touch
///   platforms.
/// * Command-palette data hits (REG-P3-014): tapping a student hit sets
///   a ListDeepLink for the student list (roll number) and navigates
///   to that destination.
/// * Student-list deep link (REG-P3-014): the list opens pre-filtered
///   to the tapped record.
///
/// The shell tests reuse the Phase-12 pump pattern (offscreen RTL
/// MaterialApp, overridden providers, no backend).

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/common/announcements_screen.dart';
import 'package:madrasa_360/presentation/shell/app_shell.dart';
import 'package:madrasa_360/presentation/shell/app_nav_rail.dart';
import 'package:madrasa_360/presentation/shell/command_palette.dart';
import 'package:madrasa_360/presentation/shell/nav_destinations.dart';
import 'package:madrasa_360/presentation/shell/shell_nav.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/dashboard_data_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:madrasa_360/providers/staff_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

import 'fake_auth_repository.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  setUp(() => fakeAuth = FakeAuthRepository());
  tearDown(() {
    fakeAuth.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  List<Override> baseOverrides() => [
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
      ];

  Future<void> pumpShell(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...baseOverrides(),
          currentUserProvider.overrideWithValue(fakeTeacherUser()),
          activeRoleKeysProvider.overrideWithValue(const <String>[]),
          userPermissionsProvider.overrideWithValue(<String>{}),
          announcementListProvider.overrideWithValue(const []),
        ],
        child: MediaQuery(
          data: MediaQueryData(size: size),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: AppShell(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('REG-P3-003 — Nastaleeq legibility floor', () {
    test('every AppTypography style is >= 15sp; height contract', () {
      final styles = <String, TextStyle>{
        'headingLarge': AppTypography.headingLarge,
        'headingMedium': AppTypography.headingMedium,
        'headingSmall': AppTypography.headingSmall,
        'titleLarge': AppTypography.titleLarge,
        'titleMedium': AppTypography.titleMedium,
        'titleSmall': AppTypography.titleSmall,
        'labelNastaliq': AppTypography.labelNastaliq,
        'greetingKasheeda': AppTypography.greetingKasheeda,
        'heroKasheeda': AppTypography.heroKasheeda,
        'bodyLarge': AppTypography.bodyLarge,
        'bodyMedium': AppTypography.bodyMedium,
        'bodySmall': AppTypography.bodySmall,
        'labelLarge': AppTypography.labelLarge,
        'labelMedium': AppTypography.labelMedium,
        'labelSmall': AppTypography.labelSmall,
        'buttonText': AppTypography.buttonText,
        'buttonNastaliq': AppTypography.buttonNastaliq,
        'appBarTitle': AppTypography.appBarTitle,
        'navLabel': AppTypography.navLabel,
      };
      // Phase 11: single-line component labels (buttons, nav) use
      // height 1.7 proportional so ink centres in its container;
      // body/multi-line styles keep height >= 2.0.
      const centred = {'buttonText', 'buttonNastaliq', 'navLabel'};
      for (final entry in styles.entries) {
        expect(entry.value.fontSize, greaterThanOrEqualTo(15),
            reason: '${entry.key} below the 15sp Nastaleeq floor');
        if (centred.contains(entry.key)) {
          expect(entry.value.height, 1.7,
              reason: '${entry.key} centred-label height');
        } else {
          expect(entry.value.height, greaterThanOrEqualTo(2.0),
              reason: '${entry.key} line height below 2.0');
        }
      }
    });
  });

  group('REG-P3-005 — grey scale tokens', () {
    test('grey scale matches Material values; scrim is the logo veil', () {
      expect(AppColors.grey50, const Color(0xFFFAFAFA));
      expect(AppColors.grey100, const Color(0xFFF5F5F5));
      expect(AppColors.grey200, const Color(0xFFEEEEEE));
      expect(AppColors.grey300, const Color(0xFFE0E0E0));
      expect(AppColors.grey400, AppColors.divider);
      expect(AppColors.grey500, const Color(0xFF9E9E9E));
      expect(AppColors.grey600, const Color(0xFF757575));
      expect(AppColors.grey700, AppColors.textSecondary);
      expect(AppColors.grey800, const Color(0xFF424242));
      expect(AppColors.grey900, AppColors.textPrimary);
      expect(AppColors.scrim, const Color(0x52000000));
    });

    test('grey600 text passes AA on white (replaces Colors.black54)', () {
      expect(
        AppColors.contrastRatio(AppColors.grey600, AppColors.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(AppColors.grey700, AppColors.surface),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  group('REG-P3-016 — in-shell back history', () {
    testWidgets('chevron hidden on dashboard, pops history afterwards',
        (tester) async {
      await pumpShell(tester, const Size(1920, 1080));
      expect(tester.takeException(), isNull);
      expect(find.byType(AppShell), findsOneWidget);

      // Dashboard first: no history, so no chevron at all.
      expect(find.byTooltip('واپس: ڈیش بورڈ'), findsNothing);
      expect(find.byIcon(Icons.arrow_back), findsNothing);

      // Go to Announcements via the rail (the dashboard also has an
      // 'اعلانات' quick action, so scope the finder to the rail).
      await tester.tap(find.descendant(
        of: find.byType(AppNavRail),
        matching: find.text('اعلانات'),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(AnnouncementsScreen), findsOneWidget);

      // The chevron now names where it returns to.
      expect(find.byTooltip('واپس: ڈیش بورڈ'), findsOneWidget);

      // Back returns to the dashboard — and the chevron hides again
      // because the history is empty.
      await tester.tap(find.byTooltip('واپس: ڈیش بورڈ'));
      await tester.pumpAndSettle();
      expect(find.byType(AnnouncementsScreen), findsNothing);
      expect(find.byTooltip('واپس: ڈیش بورڈ'), findsNothing);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
    });
  });

  group('REG-P4-002 — Ctrl+K hint on touch', () {
    // NOTE: the platform override must be reset inside the test body
    // (try/finally): flutter_test verifies foundation debug variables
    // before tearDown callbacks run.
    testWidgets('hint shows on desktop, hides on Android', (tester) async {
      // flutter test defaults defaultTargetPlatform to Android, so a
      // desktop run must be declared explicitly.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await pumpShell(tester, const Size(1920, 1080));
        expect(find.text('Ctrl+K'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('hint hidden when the platform is touch-first', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await pumpShell(tester, const Size(1920, 1080));
        expect(find.text('Ctrl+K'), findsNothing);
        // The search pill itself stays: only the shortcut hint hides.
        expect(find.text('تلاش'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('REG-P3-014 — command-palette data hits open the record', () {
    const bilal = Student(
      id: 's2',
      tenantId: 't1',
      rollNo: '102',
      name: 'Bilal Ahmed',
      fatherName: 'Usman Ghani',
      darjaId: 'd1',
      darjaName: 'درجہ اولیٰ',
      classId: 'c1',
      className: 'درجہ اولیٰ',
      isActive: true,
    );

    testWidgets('student hit sets a deep link and selects student-list',
        (tester) async {
      final container = ProviderContainer(overrides: [
        allStudentsProvider.overrideWith((ref) async => [bilal]),
        allStaffProvider.overrideWith((ref) async => const []),
        safeDarjaListProvider.overrideWith((ref) async => const []),
        allFeesProvider.overrideWith((ref) async => const <Fee>[]),
      ]);
      addTearDown(container.dispose);
      String? selectedId;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: CommandPalette(
                visibleDestinations: const [
                  NavDestination(
                    id: 'student-list',
                    labelUr: 'طلبہ کی فہرست',
                    icon: Icons.school_outlined,
                    builder: _placeholder,
                  ),
                ],
                onSelectDestination: (id) => selectedId = id,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'bilal');
      await tester.pumpAndSettle();
      expect(find.text('Bilal Ahmed'), findsOneWidget);

      await tester.tap(find.text('Bilal Ahmed'));
      await tester.pump();

      // The palette navigates to the list AND leaves a deep link so
      // the list opens pre-filtered to roll number 102.
      expect(selectedId, 'student-list');
      final link = container.read(listDeepLinkProvider);
      expect(link, isNotNull);
      expect(link!.destinationId, 'student-list');
      expect(link.query, '102');
    });
  });
}

Widget _placeholder(BuildContext context) => const SizedBox.shrink();

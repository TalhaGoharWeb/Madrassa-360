/// Phase 7 — dark mode.
///
/// * Contrast: every dark text/background pair is AA (≥ 4.5:1) via the
///   same [AppColors.contrastRatio] the palette was measured with.
/// * Widget tests at 360px: the students list (a real screen) and the
///   shared stat grid (dashboard / fees cards) render in the dark
///   theme — dark scaffold background, dark card surfaces, dark
///   onSurface text — with no overflow and no light-theme colours
///   leaking in.
/// * Persistence: the theme-mode setting round-trips through storage
///   and unknown values fail safe to system.
/// * Static guard: no hardcoded light-surface colour may remain in
///   `lib/` outside the documented allow-list (theme definitions,
///   muted-status tokens resolved brightness-aware by the badge/chip
///   foreground, the fixed-dark toast pill, and white-on-fixed-fill
///   sites such as teal headers and logo tiles).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/design/m360_cards.dart';
import 'package:madrasa_360/core/design/m360_stat_grid.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/admin/student_list_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/theme_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

const _students = [
  Student(
    id: 's1',
    tenantId: 't1',
    rollNo: '101',
    name: 'Ahmed Raza',
    fatherName: 'Muhammad Raza',
    darjaId: 'd1',
    darjaName: 'درجہ اولیٰ',
    classId: 'c1',
    className: 'درجہ اولیٰ',
    isActive: true,
  ),
];

StudentRegisterView _viewFor(
  List<Student> students,
  StudentRegisterFilter filter,
) {
  return StudentRegisterView(
    students: students,
    classNames: const ['درجہ اولیٰ'],
    total: students.length,
    hasMore: false,
  );
}

/// Pumps [child] at 360x800 RTL in the dark theme; fails on any thrown
/// exception or layout overflow.
Future<void> _pumpDark(WidgetTester tester, Widget child) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    previous?.call(details);
  };
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: child,
        ),
      ),
    );
    await tester.pumpAndSettle();
  } finally {
    FlutterError.onError = previous;
  }
  expect(tester.takeException(), isNull);
  expect(
    errors.where((e) => e.toString().contains('overflowed')),
    isEmpty,
  );
}

void main() {
  setUpAll(_loadRealFonts);

  group('dark palette contrast (AA ≥ 4.5:1)', () {
    test('body text on dark surface and background', () {
      expect(
        AppColors.contrastRatio(
            AppColors.darkTextPrimary, AppColors.darkSurface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(
            AppColors.darkTextPrimary, AppColors.darkBackground),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('secondary text on dark surface and background', () {
      expect(
        AppColors.contrastRatio(
            AppColors.darkTextSecondary, AppColors.darkSurface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(
            AppColors.darkTextSecondary, AppColors.darkBackground),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('primary-light text/icons on dark surface', () {
      expect(
        AppColors.contrastRatio(AppColors.primaryLight, AppColors.darkSurface),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('white on brand fills stays readable (both modes)', () {
      expect(
        AppColors.contrastRatio(Colors.white, AppColors.primary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(Colors.white, AppColors.accentDark),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(Colors.white, AppColors.error),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('primary as TEXT on dark fails — it must stay a fill', () {
      // Guards the rule in app_theme.dart: primary #0F6B63 text on a
      // dark surface is ~2.3:1 and must never be used that way.
      expect(
        AppColors.contrastRatio(AppColors.primary, AppColors.darkSurface),
        lessThan(4.5),
      );
    });
  });

  group('dark mode widget tests at 360px', () {
    testWidgets('students list: dark scaffold, dark text, no overflow',
        (tester) async {
      final container = ProviderContainer(overrides: [
        studentRegisterViewProvider
            .overrideWith((ref, filter) async => _viewFor(_students, filter)),
        allFeesProvider.overrideWith((ref) async => const <Fee>[]),
        userPermissionsProvider.overrideWithValue(const <String>{}),
      ]);
      addTearDown(container.dispose);
      await _pumpDark(
        tester,
        UncontrolledProviderScope(
          container: container,
          child: const Scaffold(body: StudentListScreen()),
        ),
      );

      expect(find.text('Ahmed Raza'), findsOneWidget);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, isNull);
      final material = tester.widget<Material>(
        find
            .ancestor(
              of: find.text('Ahmed Raza'),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, AppColors.darkSurface);
    });

    testWidgets('stat grid (dashboard/fees cards): dark surfaces, no overflow',
        (tester) async {
      await _pumpDark(
        tester,
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: M360StatGrid(
              children: const [
                M360StatCard(
                  value: '4,300 روپے',
                  label: 'زیر التواء فیس',
                  icon: Icons.payments_outlined,
                ),
                M360StatCard(
                  value: '28',
                  label: 'کل طلبہ',
                  icon: Icons.people_outlined,
                ),
                M360StatCard(
                  value: '12',
                  label: 'آج حاضر',
                  icon: Icons.check_circle_outlined,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('4,300 روپے'), findsOneWidget);
      expect(find.text('کل طلبہ'), findsOneWidget);
      // The grid cards sit on the dark scaffold background…
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, isNull);
      // …and the cards themselves are dark surfaces, not white.
      final card = tester.widget<Card>(find.byType(Card).first);
      expect(card.color, AppColors.darkSurface);
      // Value text renders in the dark onSurface colour.
      final valueText = tester.widget<Text>(find.text('28'));
      expect(
        (valueText.style?.color),
        AppColors.darkTextPrimary,
      );
    });
  });

  group('theme-mode persistence', () {
    testWidgets('dark round-trips through storage', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => setThemeMode(ref, AppThemeMode.dark),
                child: const Text('dark'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('dark'));
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kThemeModeKey), 'dark');
      expect(
        AppThemeMode.fromStorage(prefs.getString(kThemeModeKey)),
        AppThemeMode.dark,
      );
    });

    test('unknown stored values fail safe to system', () {
      expect(AppThemeMode.fromStorage(null), AppThemeMode.system);
      expect(AppThemeMode.fromStorage(''), AppThemeMode.system);
      expect(AppThemeMode.fromStorage('midnight'), AppThemeMode.system);
    });
  });

  group('static guard — no hardcoded light colours left', () {
    test('lib/ carries no light-surface refs outside the allow-list', () {
      // Files that DEFINE the themes.
      const themeFiles = {
        'lib/core/theme/app_theme.dart',
        'lib/core/constants/app_colors.dart',
      };
      // Muted-status tokens: resolved brightness-aware by the badge /
      // chip foreground derivation (m360_badges / m360_status), never
      // rendered raw.
      final mutedToken = RegExp(
          r'return AppColors\.textSecondary;|_ChipSpec\(.*, AppColors\.textSecondary\)|M360Badge\.custom\(label: text, color: AppColors\.textSecondary\)'
          // Phase 11: disabled-button label — brightness ternary in
          // m360_buttons (_disabledForeground), light branch only.
          r'|: AppColors\.textSecondary;');
      // The toast pill is intentionally fixed-dark in both modes (white
      // label on it stays readable); onSurface would turn it light.
      final toastPill = RegExp(
          r'color: isError \? AppColors\.error : AppColors\.textPrimary,');
      // White backgrounds that are CONTENT, not chrome: logo preview
      // canvases, avatar badges on teal headers, nav logo tiles, the
      // splash error fallback box, and the timeline dot marker.
      final whiteBackgroundAllow = <String, RegExp>{
        'lib/presentation/screens/auth/splash_screen.dart':
            RegExp(r'errorBuilder'),
        'lib/presentation/screens/common/profile_screen.dart':
            RegExp(r'EdgeInsets\.all\(5\)'),
        'lib/presentation/screens/master_admin/console_profile_screen.dart':
            RegExp(r'EdgeInsets\.all\(5\)'),
        'lib/presentation/screens/master_admin/master_admin_nav.dart':
            RegExp(r'width: 48'),
        'lib/presentation/shell/app_nav_rail.dart': RegExp(r'width: 46'),
        'lib/presentation/screens/settings/madrassa_logo_screen.dart':
            RegExp(r'width: 1[48][08]'),
        'lib/presentation/widgets/dashboard/day_timeline.dart':
            RegExp(r'shape: BoxShape\.circle'),
      };
      // Foreground uses: white text/icons on fixed fills (teal headers,
      // accent buttons, status colours). Allowed — the fill does not
      // change in dark mode, so the white stays correct.
      final foregroundHint = RegExp(
          r'TextStyle|Icon\(|IconButton|CircularProgressIndicator|foregroundColor|textColor|spinnerColor|copyWith|style:');
      // Background-property assignments of a bare surface colour.
      final backgroundAssign = RegExp(
          r'^\s*(color|backgroundColor|fillColor|tileColor|dropdownColor|headingRowColor)\s*:\s*AppColors\.surface\b');

      final violations = <String>[];
      final files = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();
      for (final file in files) {
        final rel = file.path.replaceAll(r'\', '/');
        if (themeFiles.contains(rel)) continue;
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (!line.contains('AppColors.')) continue;
          // Alpha tints of white on fixed fills are allowed — including
          // the multi-line form (`color: AppColors.surface` on one line,
          // `.withValues(...)` on the next, e.g. an avatar ring).
          final nextLine = i + 1 < lines.length ? lines[i + 1] : '';
          if (line.contains('.withValues') ||
              (line.trimRight().endsWith('AppColors.surface') &&
                  nextLine.trimLeft().startsWith('.withValues'))) {
            continue;
          }
          if (line.contains('AppColors.background')) {
            violations.add('$rel:${i + 1}: $line');
            continue;
          }
          if (RegExp(r'AppColors\.divider\b(?!\.withValues)').hasMatch(line)) {
            violations.add('$rel:${i + 1}: $line');
            continue;
          }
          if (line.contains('AppColors.textPrimary') ||
              line.contains('AppColors.textSecondary')) {
            if (mutedToken.hasMatch(line) || toastPill.hasMatch(line)) {
              continue;
            }
            violations.add('$rel:${i + 1}: $line');
            continue;
          }
          if (line.contains('AppColors.surface')) {
            // Background assignment?
            if (backgroundAssign.hasMatch(line)) {
              final window =
                  lines.sublist(i - 4 < 0 ? 0 : i - 4, i + 1).join('\n');
              final allowedWindow =
                  whiteBackgroundAllow[rel]?.hasMatch(window) ?? false;
              if (!allowedWindow && !foregroundHint.hasMatch(window)) {
                violations.add('$rel:${i + 1}: $line');
              }
            }
          }
        }
      }
      expect(violations, isEmpty,
          reason: 'Hardcoded light colours outside the allow-list:\n'
              '${violations.join('\n')}');
    });
  });
}

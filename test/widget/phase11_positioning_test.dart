/// Phase 11 — text positioning regressions (user screenshots
/// 2026-12-12: payments + student fees, dark mode).
///
/// Pins:
/// * PageHeader at 360px: actions stack below the text column, the
///   title stays one line, the description gets full width so
///   «بقایاجات» never breaks across lines, and the action label
///   never collapses.
/// * PageHeader wide: actions stay beside the text.
/// * Chip/button labels use the centred single-line style and the
///   button icon aligns with the label box centre.
/// * Status chip does not stretch full-width inside a Wrap.
/// * Fee tile: student name shows; missing name falls back to
///   «نام درج نہیں»; meta line has no dangling dash.
/// * Static guard: no raw light-failing status colour as an
///   icon/text foreground outside the allow-list.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/utils/paged_query.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/presentation/screens/admin/fee_management_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';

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

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(360, 800),
  ThemeMode mode = ThemeMode.dark,
  List<Override> overrides = const [],
}) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    previous?.call(details);
  };
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: mode,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(body: child),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  } finally {
    FlutterError.onError = previous;
  }
  expect(tester.takeException(), isNull);
  expect(errors.where((e) => e.toString().contains('overflowed')), isEmpty);
}

Widget _feesHeader() => Padding(
      padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
      child: PageHeader(
        title: 'طلبہ کی فیس',
        breadcrumb: 'مالی',
        description: 'ماہانہ فیس کے واؤچر، وصولی اور بقایاجات کا رجسٹر',
        actions: [
          M360PrimaryButton(
            label: 'نیا واؤچر',
            icon: Icons.add,
            onPressed: () {},
          ),
        ],
      ),
    );

void main() {
  setUpAll(() async {
    await _loadRealFonts();
    // Fee screen harness (mirrors phase12): fake auth touches
    // Supabase.instance in its constructor.
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  group('PageHeader positioning', () {
    testWidgets('360px: actions stack below full-width text', (tester) async {
      // Stretch like PageContainer does in the real screen.
      await _pump(
        tester,
        Align(
          alignment: Alignment.topCenter,
          child: SizedBox(width: 360, child: _feesHeader()),
        ),
      );

      final title = find.text('طلبہ کی فیس');
      final description =
          find.text('ماہانہ فیس کے واؤچر، وصولی اور بقایاجات کا رجسٹر');
      final button = find.byType(M360PrimaryButton);

      // Title one line (22sp at height 2.0 = 44dp box).
      expect(tester.getSize(title).height, lessThanOrEqualTo(45));
      // Description gets the full column width (360 - 2*16 gutter),
      // so it wraps at word boundaries in at most 2 lines instead of
      // the old half-width squeeze that split «بقایاجات» across
      // lines. (Text size is the longest line's ink width; the
      // header itself spans the full gutter width.)
      expect(tester.getSize(find.byType(PageHeader)).width, 328);
      expect(tester.getSize(description).height, lessThanOrEqualTo(61));
      // Action below the description, label fully rendered.
      expect(tester.getTopLeft(button).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(description).dy));
      final label = find.descendant(of: button, matching: find.byType(Text));
      expect(tester.getSize(label).width, greaterThan(20));
      // Eyebrow inside the gutter, not clipped at the edge.
      final eyebrow = find.text('مالی');
      expect(tester.getTopRight(eyebrow).dx, lessThanOrEqualTo(344));
    });

    testWidgets('wide: actions stay beside the text', (tester) async {
      await _pump(tester, _feesHeader(), size: const Size(900, 800));
      final title = find.text('طلبہ کی فیس');
      final button = find.byType(M360PrimaryButton);
      // Same row band: button top above title bottom.
      expect(tester.getTopLeft(button).dy,
          lessThan(tester.getBottomLeft(title).dy));
    });
  });

  group('centred single-line labels', () {
    testWidgets('chip label uses centred style, chip is compact',
        (tester) async {
      await _pump(
        tester,
        Center(
          child: FilterChip(
            label: const Text('منظور شدہ'),
            selected: true,
            onSelected: (_) {},
          ),
        ),
      );
      final chip = find.byType(FilterChip);
      // Was 50dp tall with the h2.0 label box; centred style is
      // 16sp * 1.7 = 27.2dp label box.
      expect(tester.getSize(chip).height, lessThanOrEqualTo(48));
      final label = tester.widget<Text>(
        find.descendant(of: chip, matching: find.byType(Text)),
      );
      // Theme supplies the style; assert via the rendered paragraph:
      // label box height reflects height 1.7, not 2.0 (32dp).
      expect(label.data, 'منظور شدہ');
      final labelBox = find.descendant(of: chip, matching: find.byType(Text));
      expect(tester.getSize(labelBox).height, lessThan(30));
    });

    testWidgets('button icon aligns with label box centre', (tester) async {
      await _pump(
        tester,
        Center(
          child: M360PrimaryButton(
            label: 'نیا واؤچر',
            icon: Icons.add,
            onPressed: () {},
          ),
        ),
      );
      final button = find.byType(M360PrimaryButton);
      final icon = find.descendant(of: button, matching: find.byType(Icon));
      final label = find.descendant(of: button, matching: find.byType(Text));
      final iconCentre = tester.getCenter(icon).dy;
      final labelCentre = tester.getCenter(label).dy;
      expect((iconCentre - labelCentre).abs(), lessThanOrEqualTo(1));
      // Label box is the centred style height, not the 32dp body box.
      expect(tester.getSize(label).height, lessThan(30));
    });

    test('labelCentered is 1.7 proportional, body stays 2.0', () {
      expect(AppTypography.labelCentered.height, 1.7);
      expect(AppTypography.labelCentered.leadingDistribution,
          TextLeadingDistribution.proportional);
      expect(AppTypography.labelCenteredSmall.height, 1.7);
      expect(AppTypography.bodyMedium.height, 2.0);
      expect(AppTypography.labelNastaliq.height, 2.0);
    });
  });

  group('status chip sizing', () {
    testWidgets('does not stretch full-width inside a Wrap', (tester) async {
      await _pump(
        tester,
        const Padding(
          padding: EdgeInsets.all(16),
          child: Wrap(
            spacing: 8,
            children: [
              M360StatusChip.fee(fee: M360FeeStatus.paid),
              M360StatusChip.fee(fee: M360FeeStatus.overdue),
            ],
          ),
        ),
      );
      for (final chip in find.byType(M360StatusChip).evaluate()) {
        expect(tester.getSize(find.byWidget(chip.widget)).width, lessThan(160));
      }
    });
  });

  group('fee tile identity', () {
    Fee fee({required String name, required String cls}) => Fee(
          id: 'f-$name-$cls',
          tenantId: 't1',
          studentId: 's1',
          studentName: name,
          studentClass: cls,
          month: '2026-09',
          amountDue: 500,
          amountPaid: 500,
          dueDate: '2026-09-10',
          status: FeeStatus.paid,
        );

    testWidgets('name shows; missing name/class fall back honestly',
        (tester) async {
      await _pump(
        tester,
        const FeeManagementScreen(),
        size: const Size(360, 1400),
        overrides: [
          authRepositoryProvider.overrideWithValue(FakeAuthRepository()),
          currentTenantIdProvider.overrideWithValue('t1'),
          feeRegisterProvider.overrideWith(
            (ref, query) async => BoundedList(
              [
                fee(name: 'احمد علی', cls: 'جماعت اول'),
                fee(name: '', cls: ''),
              ],
              hasMore: false,
            ),
          ),
          feeAggregateProvider.overrideWith((ref) async => null),
        ],
      );
      expect(find.text('احمد علی'), findsOneWidget);
      expect(find.text('نام درج نہیں'), findsOneWidget);
      // Meta lines: class • month, and month alone — never a
      // leading dash/bullet.
      expect(find.text('جماعت اول • ستمبر 2026'), findsOneWidget);
      expect(find.text('ستمبر 2026'), findsOneWidget);
      expect(find.textContaining('- ستمبر'), findsNothing);
    });
  });

  group('static guard — no raw light-failing foreground shapes', () {
    test('icon/text colours resolve via context.fg', () {
      const fail =
          r'(warning|pending|leave|accent|gold|success|present|paid|info|late)';
      final shapes = [
        RegExp('Icon\\([^)]*color: AppColors\\.$fail[,)]'),
        RegExp('copyWith\\(color: AppColors\\.$fail[,)]'),
      ];
      const allow = {
        'lib/core/theme/app_theme.dart',
        'lib/core/constants/app_colors.dart',
        'lib/presentation/screens/auth/splash_screen.dart',
      };
      final violations = <String>[];
      for (final entity
          in Directory('lib').listSync(recursive: true).whereType<File>()) {
        final path = entity.path.replaceAll('\\', '/');
        if (!path.endsWith('.dart') || allow.contains(path)) continue;
        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (line.contains('.fg(')) continue;
          for (final shape in shapes) {
            if (shape.hasMatch(line)) {
              violations.add('$path:${i + 1}: ${line.trim()}');
            }
          }
        }
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });
  });
}

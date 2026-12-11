/// Phase-3 uniform stat grid + Urdu currency/dates — phone-check batch 4.
///
/// Pumps the shared [M360StatGrid] at 360x800 (and 700 wide) with the
/// REAL app fonts loaded (flutter_test defaults to the Ahem test font —
/// see stat_card_360_test.dart) and proves:
/// * fees' 3 cards have equal height and the lone third card is centred
///   in its row (no half-empty 2+1 row);
/// * the exams' 4 cards (two with subtitles) have equal height — the
///   subtitle no longer makes its card taller than its row-mate;
/// * the grid uses 3 columns at 700dp wide;
/// * Urdu currency/dates: amounts render as '4,300 روپے' (never 'Rs
///   4,300'), dues months as 'ستمبر 2026' (never '2026-09');
/// * the ID-card catalog description no longer says 'کرایہ سائز'.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/design/m360_cards.dart';
import 'package:madrasa_360/core/design/m360_stat_grid.dart';
import 'package:madrasa_360/core/reports/report_catalog.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/utils/money_format.dart';
import 'package:madrasa_360/presentation/viewmodels/finance/financial_views.dart';
import 'package:madrasa_360/presentation/widgets/dashboard/dashboard_stat_card.dart';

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

/// Pumps [grid] at [width]x800 RTL with the app theme and fails on any
/// thrown exception or layout overflow.
Future<void> _pumpGrid(
  WidgetTester tester, {
  required double width,
  required Widget grid,
}) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    previous?.call(details);
  };
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: grid,
            ),
          ),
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

Widget _feeCard(String value, String label, IconData icon, Color color) =>
    M360StatCard(value: value, label: label, icon: icon, valueColor: color);

void main() {
  setUpAll(_loadRealFonts);

  group('M360StatGrid at 360dp', () {
    testWidgets('fees 3 cards: equal height, lone third card centred',
        (tester) async {
      await _pumpGrid(
        tester,
        width: 360,
        grid: M360StatGrid(
          children: [
            _feeCard(formatPK(18300), 'وصول شدہ (روپے)',
                Icons.check_circle_outline, AppColors.success),
            _feeCard(formatPK(4300), 'بقایا (روپے)', Icons.pending_outlined,
                AppColors.warning),
            _feeCard('0', 'واجب الادا ریکارڈ', Icons.warning_amber_outlined,
                AppColors.error),
          ],
        ),
      );
      final cards = find.byType(M360StatCard);
      expect(cards, findsNWidgets(3));
      final sizes = [
        tester.getSize(cards.at(0)),
        tester.getSize(cards.at(1)),
        tester.getSize(cards.at(2)),
      ];
      // Every card the same cell size — no card taller or narrower.
      expect(sizes[0].height, sizes[1].height);
      expect(sizes[0].height, sizes[2].height);
      expect(sizes[0].width, sizes[1].width);
      expect(sizes[0].width, sizes[2].width);
      // Third card on its own row, centred — not a half-empty row.
      expect(tester.getTopLeft(cards.at(2)).dy,
          greaterThan(tester.getBottomLeft(cards.at(0)).dy));
      expect(tester.getCenter(cards.at(2)).dx, closeTo(180, 1.0));
    });

    testWidgets('exams 4 cards with subtitles: all equal height',
        (tester) async {
      await _pumpGrid(
        tester,
        width: 360,
        grid: const M360StatGrid(
          children: [
            DashboardStatCard(
              icon: Icons.assignment_outlined,
              label: 'جاری امتحانات',
              value: '0',
              color: AppColors.primary,
            ),
            DashboardStatCard(
              icon: Icons.edit_note_outlined,
              label: 'نمبر درج ہونا باقی',
              value: '0',
              color: AppColors.success,
              subtitle: 'سب درج ہیں',
            ),
            DashboardStatCard(
              icon: Icons.check_circle_outline,
              label: 'نتائج تیار',
              value: '2',
              color: AppColors.success,
            ),
            DashboardStatCard(
              icon: Icons.publish_outlined,
              label: 'نتائج شائع شدہ',
              value: '—',
              color: AppColors.textSecondary,
              subtitle: 'ریکارڈ موجود نہیں',
            ),
          ],
        ),
      );
      final cards = find.byType(DashboardStatCard);
      expect(cards, findsNWidgets(4));
      final heights = [
        for (var i = 0; i < 4; i++) tester.getSize(cards.at(i)).height,
      ];
      // Before the fix the two subtitle cards rendered taller than
      // their row-mates; the grid gives all four the same cell size.
      for (final h in heights.skip(1)) {
        expect(h, heights.first);
      }
    });

    testWidgets('2 cards share one row at equal height', (tester) async {
      await _pumpGrid(
        tester,
        width: 360,
        grid: M360StatGrid(
          children: [
            _feeCard(formatPK(1000), 'آمدن (روپے)', Icons.trending_up,
                AppColors.success),
            _feeCard(formatPK(500), 'اخراجات (روپے)', Icons.trending_down,
                AppColors.error),
          ],
        ),
      );
      final cards = find.byType(M360StatCard);
      expect(cards, findsNWidgets(2));
      expect(tester.getSize(cards.at(0)), tester.getSize(cards.at(1)));
      expect(
          tester.getTopLeft(cards.at(0)).dy, tester.getTopLeft(cards.at(1)).dy);
    });

    testWidgets('empty grid renders nothing and does not crash',
        (tester) async {
      await _pumpGrid(
        tester,
        width: 360,
        grid: const M360StatGrid(children: []),
      );
      expect(find.byType(M360StatCard), findsNothing);
    });
  });

  group('M360StatGrid wide', () {
    testWidgets('3 columns at 700dp', (tester) async {
      await _pumpGrid(
        tester,
        width: 700,
        grid: M360StatGrid(
          children: [
            _feeCard('1', 'پہلا', Icons.looks_one_outlined, AppColors.primary),
            _feeCard('2', 'دوسرا', Icons.looks_two_outlined, AppColors.primary),
            _feeCard('3', 'تیسرا', Icons.looks_3_outlined, AppColors.primary),
            _feeCard('4', 'چوتھا', Icons.looks_4_outlined, AppColors.primary),
          ],
        ),
      );
      final cards = find.byType(M360StatCard);
      expect(cards, findsNWidgets(4));
      // First three share one row; the fourth sits below, centred.
      final top0 = tester.getTopLeft(cards.at(0)).dy;
      expect(tester.getTopLeft(cards.at(1)).dy, top0);
      expect(tester.getTopLeft(cards.at(2)).dy, top0);
      expect(tester.getTopLeft(cards.at(3)).dy, greaterThan(top0));
      expect(tester.getCenter(cards.at(3)).dx, closeTo(350, 1.0));
      // Same cell size at the wide breakpoint too.
      expect(tester.getSize(cards.at(0)), tester.getSize(cards.at(3)));
    });
  });

  group('Urdu currency + dates (phase 3)', () {
    test('amounts use روپے, never the Latin Rs marker', () {
      expect(formatPK(4300), '4,300 روپے');
      expect(formatPK(18300), '18,300 روپے');
      expect(formatPK(0), '0 روپے');
      expect(formatPK(4300).contains('Rs'), isFalse);
    });

    test('dues months use the Urdu month name', () {
      expect(monthLabelUrdu('2026-09'), 'ستمبر 2026');
      expect(monthLabelUrdu('2026-01'), 'جنوری 2026');
      // Unparseable input passes through unchanged, never crashes.
      expect(monthLabelUrdu('ستمبر 2026'), 'ستمبر 2026');
      expect(monthLabelUrdu('bogus'), 'bogus');
      expect(monthLabelUrdu('2026-13'), '2026-13');
    });

    test('ID-card description no longer says کرایہ سائز', () {
      final idCard = ReportCatalog.all.firstWhere(
        (r) => r.id == 'student_id_card',
      );
      expect(idCard.descriptionUr, contains('کارڈ سائز'));
      expect(idCard.descriptionUr, isNot(contains('کرایہ')));
    });
  });
}

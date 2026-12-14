/// M360StatCard at 360dp — phone-check regression (REG: stat labels).
///
/// Pumps the shared stat card at the exact widths the Master Admin
/// dashboard derives at 360dp — 158dp (M360StatGrid cell) and 144dp
/// (inside a section card) — with the REAL app fonts loaded. `flutter
/// test` defaults to the Ahem test font, whose 1em glyphs are far wider
/// than Nafees/Naskh, so assertions on real text must measure the real
/// fonts (loaded here with [FontLoader], as the app declares them).
///
/// Proves the phone-check findings are fixed:
/// * "Total madrasas" and "Suspended" fully visible (no ellipsis, no
///   mid-word break — pinned by line height as well as
///   [RenderParagraph.didExceedMaxLines]);
/// * value "28" on one line (it wrapped to "2/8" before the fix);
/// * a long value shrinks instead of wrapping;
/// * wide cards keep the horizontal icon + text layout.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/design/m360_cards.dart';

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

/// Pumps one [M360StatCard] at [width] on a 360dp-wide RTL screen and
/// fails on any thrown exception or layout overflow.
Future<void> _pumpCard(
  WidgetTester tester, {
  required double width,
  required String value,
  required String label,
  IconData icon = Icons.school_outlined,
}) async {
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
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SizedBox(
              width: width,
              child: M360StatCard(
                value: value,
                label: label,
                icon: icon,
              ),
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
    reason: 'M360StatCard overflowed at ${width}dp',
  );
}

RenderParagraph _paragraph(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(find.text(text));

/// Label line height is 16sp × 2.0 = 32dp; value line height is
/// 28sp × 2.0 = 56dp (phase 4: Nastaleeq needs height ≥ 1.9 — the old
/// 1.4 was sized for Naskh). [lines] pins the exact visual line count,
/// which also rules out mid-word breaks (a broken word costs an extra
/// line).
void _expectLabelLines(WidgetTester tester, String label, int lines) {
  final paragraph = _paragraph(tester, label);
  expect(paragraph.didExceedMaxLines, isFalse, reason: '"$label" is truncated');
  final height = paragraph.size.height;
  expect(height, greaterThanOrEqualTo((lines - 1) * 32 + 16),
      reason: '"$label" should use $lines line(s), height was $height');
  expect(height, lessThan(lines * 32 + 16),
      reason: '"$label" should use $lines line(s), height was $height');
}

void _expectValueOneLine(WidgetTester tester, String value) {
  final paragraph = _paragraph(tester, value);
  expect(paragraph.didExceedMaxLines, isFalse,
      reason: 'value "$value" is truncated');
  // One line is 56dp (28sp × 2.0); two lines would be 112dp — 84dp
  // is the midpoint, robust to float rounding.
  expect(paragraph.size.height, lessThan(84),
      reason: 'value "$value" wrapped to more than one line');
}

void main() {
  setUpAll(_loadRealFonts);

  group('M360StatCard at 360dp', () {
    testWidgets('"Total madrasas" fully visible at 158dp (2-per-row)',
        (tester) async {
      await _pumpCard(tester, width: 158, value: '2', label: 'Total madrasas');
      // Two clean lines beside the icon (was one full-width line
      // when the value sat beside the icon and ellipsized instead).
      _expectLabelLines(tester, 'Total madrasas', 2);
      _expectValueOneLine(tester, '2');
    });

    testWidgets('"Suspended" fully visible at 158dp (2-per-row)',
        (tester) async {
      await _pumpCard(tester, width: 158, value: '0', label: 'Suspended');
      _expectLabelLines(tester, 'Suspended', 1);
      _expectValueOneLine(tester, '0');
    });

    testWidgets('value "28" on one line at 144dp (section card)',
        (tester) async {
      await _pumpCard(tester, width: 144, value: '28', label: 'Students');
      _expectLabelLines(tester, 'Students', 1);
      _expectValueOneLine(tester, '28');
    });

    testWidgets('"Total madrasas" wraps cleanly to 2 lines at 144dp',
        (tester) async {
      await _pumpCard(tester, width: 144, value: '2', label: 'Total madrasas');
      _expectLabelLines(tester, 'Total madrasas', 2);
      _expectValueOneLine(tester, '2');
    });

    testWidgets('long value shrinks instead of wrapping at 144dp',
        (tester) async {
      await _pumpCard(tester, width: 144, value: '1,250', label: 'Students');
      _expectValueOneLine(tester, '1,250');
    });

    testWidgets('wide card keeps the horizontal icon + text layout',
        (tester) async {
      await _pumpCard(tester, width: 400, value: '2', label: 'Total madrasas');
      _expectLabelLines(tester, 'Total madrasas', 1);
      // The label sits INSIDE the horizontal Row (in the text column
      // beside the icon) — the wide layout is unchanged.
      expect(
        find.ancestor(
          of: find.text('Total madrasas'),
          matching: find.byType(Row),
        ),
        findsWidgets,
      );
    });

    testWidgets('narrow card: icon + label row above full-width value',
        (tester) async {
      await _pumpCard(tester, width: 158, value: '2', label: 'Total madrasas');
      expect(
        find.ancestor(
          of: find.text('Total madrasas'),
          matching: find.byType(Row),
        ),
        findsWidgets,
      );
      expect(
        find.ancestor(of: find.text('2'), matching: find.byType(Row)),
        findsNothing,
      );
      final labelRect = tester.getRect(find.text('Total madrasas'));
      final valueRect = tester.getRect(find.text('2'));
      expect(valueRect.top, greaterThanOrEqualTo(labelRect.bottom));
    });

    testWidgets('money value «4,050 روپے» not truncated at 158dp',
        (tester) async {
      await _pumpCard(tester,
          width: 158, value: '4,050 روپے', label: 'بقایا فیس');
      _expectValueOneLine(tester, '4,050 روپے');
    });

    // Sweep W3 A1: real grid cell 158dp, section-card cell 144dp.
    // A lakh value beside the icon had ~70dp/~56dp and ellipsized at
    // the shrink floor; on its own full-width row it renders whole.
    for (final width in [158.0, 144.0]) {
      testWidgets('lakh value «1,25,000 روپے» whole at ${width}dp',
          (tester) async {
        await _pumpCard(tester,
            width: width, value: '1,25,000 روپے', label: 'وصول شدہ');
        _expectValueOneLine(tester, '1,25,000 روپے');
        _expectLabelLines(tester, 'وصول شدہ', 1);
      });
    }
  });
}

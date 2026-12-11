/// Phase-4 font switch at 360dp — every text in Nafees Nastaleeq.
///
/// Pumps the components whose styles switched families in phase 4
/// (body/label/button text, stat card, text field, responsive table,
/// dialog, dropdown) at 360x800 with the REAL Nafees font loaded and
/// proves:
/// * no layout overflow after the switch (Nastaleeq is taller than the
///   Naskh it replaced, so every pumped screen must still fit);
/// * every rendered string resolves to NafeesNastaleeq — never the
///   platform system font.
/// The real screens (students list, dashboard, fees) are covered by
/// the phase-2/3 360px tests, whose font audit now allows only Nafees.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/design/m360_cards.dart';
import 'package:madrasa_360/core/design/m360_inputs.dart';
import 'package:madrasa_360/core/design/m360_table.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';

Future<void> _loadRealFonts() async {
  // Both bundled families: Nafees is the primary family on every
  // style, Naskh is the glyph fallback for Latin letters (Nafees has
  // none — fontTools-verified). Loading both makes the test measure
  // real rendering, including the fallback.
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

/// Pumps [app] at 360x800 RTL and fails on any thrown exception or
/// layout overflow.
Future<List<FlutterErrorDetails>> _pump360(
  WidgetTester tester, {
  required Widget app,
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
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
  } finally {
    FlutterError.onError = previous;
  }
  expect(tester.takeException(), isNull);
  expect(
    errors.where((e) => e.toString().contains('overflowed')),
    isEmpty,
    reason: 'layout overflowed at 360dp',
  );
  return errors;
}

/// Asserts every [Text] in the pumped tree resolves to Nafees
/// Nastaleeq: the Text's own style, else the ambient DefaultTextStyle
/// (which the MaterialApp theme sets), else the theme default.
void _auditFonts(WidgetTester tester) {
  final failures = <String>[];
  for (final element in find.byType(Text).evaluate()) {
    final widget = element.widget as Text;
    final strings = <String>[];
    if (widget.data != null) strings.add(widget.data!);
    final span = widget.textSpan;
    if (span is TextSpan) {
      void collect(TextSpan s) {
        if (s.text != null) strings.add(s.text!);
        for (final c in s.children ?? const <InlineSpan>[]) {
          if (c is TextSpan) collect(c);
        }
      }

      collect(span);
    }
    final ambient = DefaultTextStyle.of(element);
    final family = widget.style?.fontFamily ?? ambient.style.fontFamily;
    for (final text in strings) {
      if (text.trim().isEmpty) continue;
      if (family != 'NafeesNastaleeq') {
        failures.add('"$text" renders in $family');
      }
    }
  }
  expect(failures, isEmpty, reason: failures.join('\n'));
}

Widget _app(Widget child) {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: child,
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(_loadRealFonts);

  testWidgets('switched body/label/button styles fit at 360dp in Nafees',
      (tester) async {
    const sample =
        'طلبہ کی روزانہ حاضری درج کریں اور ماہانہ فیس کا ریکارڈ دیکھیں';
    await _pump360(
      tester,
      app: _app(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(sample, style: AppTypography.bodyLarge),
            Text(sample, style: AppTypography.bodyMedium),
            Text(sample, style: AppTypography.bodySmall),
            Text(sample, style: AppTypography.labelLarge),
            Text(sample, style: AppTypography.labelMedium),
            Text(sample, style: AppTypography.labelSmall),
            Text(sample, style: AppTypography.buttonText),
            Text(sample, style: AppTypography.titleMedium),
            Text(sample, style: AppTypography.labelNastaliq),
            const SizedBox(height: 12),
            const M360StatCard(
              value: '18,300 روپے',
              label: 'وصول شدہ (روپے) ماہانہ فیس وصولی',
              icon: Icons.check_circle_outline,
              trendText: '+5% اس ماہ',
            ),
            const SizedBox(height: 12),
            const M360StatCard(
              value: '0',
              label: 'واجب الادا ریکارڈ',
              icon: Icons.warning_amber_outlined,
            ),
          ],
        ),
      ),
    );
    _auditFonts(tester);
  });

  testWidgets('text field label + hint + table + dialog fit in Nafees',
      (tester) async {
    await _pump360(
      tester,
      app: _app(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const M360TextField(
              label: 'طالب علم کا نام',
              hint: 'پورا نام لکھیں — پہلا نام اور ولدیت',
            ),
            const SizedBox(height: 12),
            M360ResponsiveTable<Map<String, String>>(
              columns: [
                M360TableColumn(
                  title: 'نام',
                  value: (row) => row['name']!,
                ),
                M360TableColumn(
                  title: 'رول نمبر',
                  value: (row) => row['roll']!,
                ),
              ],
              rows: const [
                {'name': 'محمد احمد', 'roll': 'D-2026-001'},
                {'name': 'علی رضا', 'roll': 'D-2026-003'},
              ],
            ),
            const SizedBox(height: 12),
            DropdownButton<String>(
              value: 'سب',
              isExpanded: true,
              hint: const Text('جماعت منتخب کریں'),
              items: const [
                DropdownMenuItem(value: 'سب', child: Text('سب جماعتیں')),
                DropdownMenuItem(
                    value: 'الف', child: Text('جماعت الف — ناظرہ')),
              ],
              onChanged: (_) {},
            ),
            const SizedBox(height: 12),
            const AlertDialog(
              title: Text('کیا آپ یقین رکھتے ہیں؟'),
              content:
                  Text('یہ عمل واپس نہیں ہوگا۔ براہ کرم جاری رکھنے سے پہلے '
                      'تصدیق کریں۔'),
              actions: [Text('منسوخ کریں'), Text('تصدیق کریں')],
            ),
          ],
        ),
      ),
    );
    _auditFonts(tester);
  });
}

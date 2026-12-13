// Button labels at 360px (owner screenshots 13 Dec, Phase 14a fold-in).
//
// «WhatsApp پیغام (1)» ellipsised in the attendance sticky bar's
// half-width button; «والدین کو WhatsApp یاد دہانی (N)» ellipsised
// even full-width in fees dues. Labels shortened to «WhatsApp (N)»
// and «WhatsApp یاد دہانی (N)». These pumps use the REAL app fonts
// (Ahem's 1em glyphs are far wider than Nafees — stat_card_360
// pattern) at the exact widths the screens derive at 360dp:
// half-width sticky button ≈159dp, full-width dues button ≈328dp.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/design/m360_buttons.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';

Future<void> _loadRealFonts() async {
  for (final (family, asset) in [
    ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
  ]) {
    final loader = FontLoader(family);
    loader.addFont(rootBundle.load(asset));
    await loader.load();
  }
}

Future<void> _pumpButton(
  WidgetTester tester, {
  required String label,
  required double width,
  bool compact = false,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: M360SecondaryButton(
                label: label,
                icon: Icons.chat,
                fullWidth: true,
                compact: compact,
                onPressed: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(_loadRealFonts);

  testWidgets('attendance WhatsApp label fits half-width at 360px',
      (tester) async {
    await _pumpButton(tester, label: 'WhatsApp (1)', width: 159, compact: true);
    final paragraph =
        tester.renderObject<RenderParagraph>(find.text('WhatsApp (1)'));
    expect(paragraph.didExceedMaxLines, isFalse,
        reason: '«WhatsApp (1)» must not ellipsise in the sticky bar');
  });

  testWidgets('fees dues WhatsApp label fits full-width at 360px',
      (tester) async {
    await _pumpButton(tester, label: 'WhatsApp یاد دہانی (5)', width: 328);
    final paragraph = tester
        .renderObject<RenderParagraph>(find.text('WhatsApp یاد دہانی (5)'));
    expect(paragraph.didExceedMaxLines, isFalse,
        reason: 'dues reminder label must not ellipsise at 360px');
  });
}

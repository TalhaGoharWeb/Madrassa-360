/// CreateMadrasaWizard stepper at 360dp — phone-check regression.
///
/// Pumps the new-madrasa wizard at 360x740 with the real app fonts
/// loaded (see stat_card_360_test.dart for why the test font cannot
/// measure Urdu/Latin text). The five bilingual step labels
/// ("ادارہ / Institution" …) did not fit their ~60dp columns: the first
/// wrapped mid-word ("Ins / titution") and two more truncated. The fix
/// uses Urdu-only short labels.
///
/// Proves: every step label renders in full — no ellipsis, no mid-word
/// break — and no layout overflow at 360dp.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/presentation/screens/master_admin/create_madrasa_wizard.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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

const _stepLabels = ['ادارہ', 'طے شدہ', 'پلان', 'ماڈیولز', 'ایڈمن'];

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await _loadRealFonts();
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  group('CreateMadrasaWizard stepper at 360dp', () {
    testWidgets('no step label is truncated or mid-word-broken',
        (tester) async {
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
              child: const CreateMadrasaWizard(),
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
        reason: 'wizard overflowed at 360dp',
      );

      // The old bilingual labels are gone entirely.
      expect(find.textContaining('Institution'), findsNothing);
      expect(find.textContaining('Defaults'), findsNothing);
      expect(find.textContaining('Modules'), findsNothing);

      for (final label in _stepLabels) {
        expect(find.text(label), findsOneWidget, reason: 'missing "$label"');
        final paragraph =
            tester.renderObject<RenderParagraph>(find.text(label));
        expect(paragraph.didExceedMaxLines, isFalse,
            reason: 'step label "$label" is truncated');
        // Step labels sit in ~60dp columns at 15sp: one visual line
        // (15sp line height, no explicit height on labelSmall).
        expect(paragraph.size.height, lessThan(32),
            reason: 'step label "$label" wrapped to a second line');
      }
    });
  });
}

/// Wave H3 — auth/Latin fields, truncation floor, empty CTA, PDF fallback.
///
/// N-H3: login/forgot/set/change-password Latin fields edited RTL.
/// The shared [M360TextField] now infers LTR from email/phone/url/
/// number/password keyboards (amounts + CNIC included) and carries
/// the suffix-widget slot the auth screens were missing.
/// Truncation: [M360ScaleDownText] never shrinks below the floor.
/// PDF: mixed Urdu+Latin raster and native Latin text both carry
/// the bundled Noto Naskh Arabic fallback (no platform font/tofu).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/reports/pdf_kit.dart';
import 'package:madrasa_360/core/reports/report_branding.dart';
import 'package:madrasa_360/core/reports/urdu_pdf.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/auth/change_password_screen.dart';
import 'package:madrasa_360/presentation/screens/auth/forgot_password_screen.dart';
import 'package:madrasa_360/presentation/screens/auth/set_new_password_screen.dart';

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

Widget _host(Widget child, {double textScale = 1}) {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 800),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(body: child),
      ),
    ),
  );
}

EditableText _editable(WidgetTester tester, int index) =>
    tester.widgetList<EditableText>(find.byType(EditableText)).elementAt(index);

void main() {
  setUpAll(_loadRealFonts);

  group('M360TextField Latin inference (N-H3)', () {
    testWidgets('email/amount/CNIC/password edit LTR, Urdu stays RTL',
        (tester) async {
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_host(
        const SingleChildScrollView(
          child: Column(children: [
            M360TextField(
              label: 'ای میل',
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
            ),
            M360TextField(
              label: 'رقم',
              keyboardType: TextInputType.numberWithOptions(decimal: true),
            ),
            M360TextField(
              label: 'شناختی کارڈ نمبر',
              keyboardType: TextInputType.number,
            ),
            M360TextField(
              label: 'پاس ورڈ',
              obscureText: true,
              keyboardType: TextInputType.visiblePassword,
              autofillHints: [AutofillHints.newPassword],
              textInputAction: TextInputAction.done,
            ),
            M360TextField(label: 'طالب علم کا نام'),
          ]),
        ),
      ));
      await tester.pumpAndSettle();

      for (var i = 0; i < 4; i++) {
        expect(_editable(tester, i).textDirection, TextDirection.ltr,
            reason: 'field $i must edit LTR');
        expect(_editable(tester, i).textAlign, TextAlign.left);
      }
      // Urdu name field keeps RTL shaping/cursor.
      expect(_editable(tester, 4).textDirection, TextDirection.rtl);
      expect(_editable(tester, 4).textAlign, TextAlign.right);

      final fields =
          tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields[0].autofillHints, [AutofillHints.email]);
      expect(fields[0].textInputAction, TextInputAction.next);
      expect(fields[3].autofillHints, [AutofillHints.newPassword]);
      expect(fields[3].textInputAction, TextInputAction.done);
      expect(fields[3].obscureText, isTrue);
    });
  });

  group('auth screens use shared LTR fields (N-H3)', () {
    for (final (name, screen) in [
      ('forgot', const ForgotPasswordScreen()),
      ('set-new', const SetNewPasswordScreen()),
      ('change', const ChangePasswordScreen()),
    ]) {
      testWidgets('$name: every field LTR with autofill + action',
          (tester) async {
        tester.view.physicalSize = const Size(360, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(ProviderScope(child: _host(screen)));
        await tester.pumpAndSettle();

        final editables =
            tester.widgetList<EditableText>(find.byType(EditableText));
        expect(editables, isNotEmpty);
        for (final e in editables) {
          expect(e.textDirection, TextDirection.ltr);
          expect(e.textAlign, TextAlign.left);
        }
        final fields =
            tester.widgetList<TextField>(find.byType(TextField)).toList();
        for (final f in fields) {
          expect(f.autofillHints, isNotNull);
          expect(f.autofillHints, isNotEmpty);
          expect(f.textInputAction, isNotNull);
        }
        if (fields.length > 1) {
          expect(fields.first.textInputAction, TextInputAction.next);
          expect(fields.last.textInputAction, TextInputAction.done);
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('truncation floor at 360dp scale 2.0', () {
    testWidgets('long title ellipsizes at floor, never microscopic',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      const title = 'مدرسہ کے تمام طلبہ کی حاضری اور فیس کی تفصیلی رپورٹ';
      await tester.pumpWidget(_host(
        const SizedBox(
          width: 320,
          child: M360ScaleDownText(
            title,
            style: TextStyle(fontSize: 19, fontFamily: 'NafeesNastaleeq'),
          ),
        ),
        textScale: 2,
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final text = tester.widget<Text>(find.text(title));
      // Effective size (nominal x scale 2) respects the 15sp floor
      // and the 0.75 max-shrink bound: 19*2*0.75 = 28.5 effective.
      final effective = (text.style!.fontSize ?? 0) * 2;
      expect(effective, greaterThanOrEqualTo(15));
      expect(text.overflow, TextOverflow.ellipsis);
    });

    testWidgets('button label wraps, no overflow at scale 2.0', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_host(
        SizedBox(
          width: 328,
          child: M360PrimaryButton(
            label: 'والدین کو WhatsApp یاد دہانی بھیجیں',
            icon: Icons.chat,
            fullWidth: true,
            onPressed: () {},
          ),
        ),
        textScale: 2,
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final text =
          tester.widget<Text>(find.text('والدین کو WhatsApp یاد دہانی بھیجیں'));
      expect(text.maxLines, 2);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
    });
  });

  group('empty-state CTA', () {
    testWidgets('action renders only when label + handler given',
        (tester) async {
      var tapped = 0;
      await tester.pumpWidget(_host(M360EmptyState(
        icon: Icons.assignment_outlined,
        title: 'اس دن کوئی کام نہیں دیا گیا',
        description: 'پہلا کام دے کر آغاز کریں۔',
        actionLabel: 'نیا کام دیں',
        onAction: () => tapped++,
      )));
      await tester.pumpAndSettle();
      expect(find.text('نیا کام دیں'), findsOneWidget);
      await tester.tap(find.text('نیا کام دیں'));
      expect(tapped, 1);

      await tester.pumpWidget(_host(const M360EmptyState(
        icon: Icons.assignment_outlined,
        title: 'اس دن کوئی کام نہیں دیا گیا',
        description: 'اجازت نہیں ہے۔',
      )));
      await tester.pumpAndSettle();
      expect(find.byType(M360SecondaryButton), findsNothing);
    });
  });

  group('bidi isolates', () {
    test('Latin user data isolated, pure Urdu untouched', () {
      expect(isolateLatin('D-2026-001'), '\u2066D-2026-001\u2069');
      expect(isolateLatin('احمد علی'), 'احمد علی');
      expect(isolateLatin(''), '');
    });
  });

  group('PDF Latin fallback (Wave H3)', () {
    test('raster style carries bundled Naskh fallback', () {
      expect(UrduPdf.fontFamilyFallback, ['NotoNaskhArabic']);
    });

    testWidgets('generated PDF embeds Naskh for fallback glyphs',
        (tester) async {
      await tester.runAsync(() async {
        final bytes = await PdfKit.build(
          branding: const ReportBranding(
            name: 'Test Madrassa',
            nameUrdu: 'ٹیسٹ مدرسہ',
            primary: Color(0xFF0E7C5B),
            secondary: Color(0xFF14532D),
            accent: Color(0xFFF59E0B),
          ),
          urdu: UrduPdf(),
          titleUr: 'فیس رپورٹ',
          // Em dash: Helvetica has none, so the
          // embedded Naskh fallback must supply (and embed) them.
          titleEn: 'Fee Report — 500',
          body: (scope) async => [
            scope.e('Receipt — 500 (Ahmad)'),
            await scope.u('طالب علم Ahmad — رول D-2026-001'),
          ],
        );
        final raw = latin1.decode(bytes);
        expect(raw, contains('NotoNaskh'),
            reason: 'fallback font must be embedded in the PDF');
      });
    });
  });

  test('typography floor constant sanity', () {
    expect(AppTypography.bodySmall.fontSize, 15);
  });
}

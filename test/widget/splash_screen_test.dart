/// Phase 6 — ONE seamless splash screen, at 360dp.
///
/// * the Flutter splash is flat brand green with the logo at the same
///   size (192dp) and the same screen-centred position as the native
///   launch drawable, so the native -> Flutter handoff is invisible;
///   the name and the loading indicator fade in below the logo on the
///   same splash (no overflow at 360dp);
/// * the native launch drawables are well-formed layer-lists on the
///   brand green with the TRANSPARENT logo drawable centred — never
///   `@mipmap/ic_launcher` (its PNG is RGB with a white background
///   baked in and showed as a white square on the phone) — and every
///   referenced resource exists, with the logo PNG verified to carry
///   an alpha channel.
///
/// The native drawable cannot be rendered in a widget test — this file
/// verifies its XML and references; the release build (AAPT) validates
/// the resources again at compile time. The logo corners' transparency
/// (alpha 0) was additionally verified with PIL on the copied file
/// (see the phase-6 report).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/auth/splash_screen.dart';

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

Future<void> _pumpSplash(WidgetTester tester) async {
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
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: const SplashScreen(),
        ),
      ),
    );
    // The indicator spins forever: settle never returns, so pump a
    // few frames instead.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
  } finally {
    FlutterError.onError = previous;
  }
  expect(tester.takeException(), isNull);
  expect(
    errors.where((e) => e.toString().contains('overflowed')),
    isEmpty,
    reason: 'splash overflowed at 360dp',
  );
  return;
}

void main() {
  setUpAll(_loadRealFonts);

  group('Flutter splash (phase 6)', () {
    testWidgets('flat brand green, logo 192dp screen-centred, no overflow',
        (tester) async {
      await _pumpSplash(tester);

      // Flat brand green — the same colour the native splash paints,
      // so the handoff is invisible. No gradient any more.
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, AppColors.primary,
          reason: 'splash background must be flat AppColors.primary');
      final gradientBoxes = tester
          .widgetList<Container>(find.byType(Container))
          .where((c) => c.decoration is BoxDecoration)
          .map((c) => c.decoration as BoxDecoration)
          .where((d) => d.gradient != null);
      expect(gradientBoxes, isEmpty,
          reason: 'splash must not use a gradient (native is flat)');

      // Logo at the native size, centred on the 800dp-high screen —
      // pixel-identical to the native launch drawable.
      expect(find.byType(Image), findsOneWidget, reason: 'logo missing');
      expect(tester.getSize(find.byType(Image)), const Size(192, 192),
          reason: 'logo must be 192dp like the native splash');
      expect(tester.getCenter(find.byType(Image)).dy, closeTo(400, 1.0),
          reason: 'logo must be screen-centred like the native splash');
    });

    testWidgets('name and indicator fade in below the logo', (tester) async {
      await _pumpSplash(tester);

      expect(find.text('مدرسہ 360'), findsOneWidget, reason: 'name missing');
      expect(find.byType(CircularProgressIndicator), findsOneWidget,
          reason: 'loading indicator missing');

      // Name + spinner sit below the logo (logo bottom = centre + 96).
      final logoBottom = tester.getBottomLeft(find.byType(Image)).dy;
      final nameTop = tester.getTopLeft(find.text('مدرسہ 360')).dy;
      expect(nameTop, greaterThan(logoBottom),
          reason: 'name must sit below the logo, not over it');

      // The fade-in finishes: after the 400ms animation the content
      // is fully opaque.
      await tester.pump(const Duration(milliseconds: 500));
      final opacities =
          tester.widgetList<Opacity>(find.byType(Opacity)).toList();
      expect(opacities, isNotEmpty, reason: 'fade-in Opacity missing');
      expect(opacities.map((o) => o.opacity), everyElement(1.0),
          reason: 'name + indicator must fade in to fully opaque');
    });
  });

  group('Native launch splash (phase 6)', () {
    const res = 'android/app/src/main/res';

    test('drawables use the transparent logo, never ic_launcher', () {
      for (final path in [
        '$res/drawable/launch_background.xml',
        '$res/drawable-v21/launch_background.xml',
      ]) {
        final xml = File(path).readAsStringSync();
        expect(xml, contains('<layer-list'),
            reason: '$path is not a layer-list');
        expect(xml, contains('@color/brand_primary'),
            reason: '$path has no brand-green background');
        expect(xml, contains('@drawable/splash_logo'),
            reason: '$path must use the transparent splash logo');
        expect(xml, isNot(contains('@mipmap/ic_launcher')),
            reason: '$path still uses ic_launcher — its white background shows '
                'as a white square on the green splash');
        expect(xml, contains('192dp'), reason: '$path icon is not sized');
        expect(xml, isNot(contains('@android:color/white')),
            reason: '$path still shows the blank white splash');
        expect(xml, isNot(contains('?android:colorBackground')),
            reason: '$path still shows the blank system splash');
      }
    });

    test('splash logo is the transparent app logo (alpha channel)', () {
      final splash = File('$res/drawable/splash_logo.png');
      expect(splash.existsSync(), isTrue,
          reason: 'res/drawable/splash_logo.png missing');
      final source = File('assets/images/app_logo.png');
      expect(source.existsSync(), isTrue,
          reason: 'Flutter splash logo asset missing');
      expect(splash.readAsBytesSync(), source.readAsBytesSync(),
          reason: 'splash_logo.png must be an exact copy of app_logo.png');

      // PNG colour type byte (offset 25 in the IHDR): 6 = RGBA,
      // 4 = greyscale + alpha. Anything else has no alpha channel
      // and cannot be transparent.
      final bytes = splash.readAsBytesSync();
      expect(bytes.length, greaterThan(30));
      expect(
          bytes.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
          reason: 'splash_logo.png is not a PNG');
      expect(bytes[25], anyOf(4, 6),
          reason:
              'splash_logo.png has no alpha channel (colour type ${bytes[25]})');
    });

    test('brand colour matches the Flutter theme primary', () {
      final colors = File('$res/values/colors.xml').readAsStringSync();
      expect(colors, contains('#FF0F6B63'),
          reason: 'brand_primary must be AppColors.primary (0xFF0F6B63)');
      final theme =
          File('lib/core/constants/app_colors.dart').readAsStringSync();
      expect(theme, contains('0xFF0F6B63'),
          reason: 'AppColors.primary moved — update colors.xml to match');
    });

    test('launcher icon still exists in every density bucket', () {
      // ic_launcher is still the OS app icon — it is only the splash
      // that must not use it any more.
      for (final bucket in [
        'mipmap-mdpi',
        'mipmap-hdpi',
        'mipmap-xhdpi',
        'mipmap-xxhdpi',
        'mipmap-xxxhdpi',
      ]) {
        expect(File('$res/$bucket/ic_launcher.png').existsSync(), isTrue,
            reason: '$bucket/ic_launcher.png missing');
      }
    });
  });
}

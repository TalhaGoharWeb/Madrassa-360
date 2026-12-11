/// Phase 5 — splash screen, at 360dp.
///
/// * the Flutter splash renders the app logo, the «مدرسہ 360» name in
///   Nastaleeq and a loading indicator with no overflow;
/// * the native launch drawables are well-formed layer-lists on the
///   brand green with the launcher icon centred, and every referenced
///   resource exists.
///
/// The native drawable cannot be rendered in a widget test — this file
/// verifies its XML and references; the release build (AAPT) validates
/// the resources again at compile time.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

void main() {
  setUpAll(_loadRealFonts);

  group('Flutter splash (phase 5)', () {
    testWidgets('renders logo, name and indicator at 360dp, no overflow',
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
      expect(find.byType(Image), findsOneWidget, reason: 'logo missing');
      expect(find.text('مدرسہ 360'), findsOneWidget, reason: 'name missing');
      expect(find.byType(CircularProgressIndicator), findsOneWidget,
          reason: 'loading indicator missing');
    });
  });

  group('Native launch splash (phase 5)', () {
    const res = 'android/app/src/main/res';

    test('drawables are branded layer-lists with the launcher icon', () {
      for (final path in [
        '$res/drawable/launch_background.xml',
        '$res/drawable-v21/launch_background.xml',
      ]) {
        final xml = File(path).readAsStringSync();
        expect(xml, contains('<layer-list'),
            reason: '$path is not a layer-list');
        expect(xml, contains('@color/brand_primary'),
            reason: '$path has no brand-green background');
        expect(xml, contains('@mipmap/ic_launcher'),
            reason: '$path has no centred launcher icon');
        expect(xml, contains('192dp'), reason: '$path icon is not sized');
        expect(xml, isNot(contains('@android:color/white')),
            reason: '$path still shows the blank white splash');
        expect(xml, isNot(contains('?android:colorBackground')),
            reason: '$path still shows the blank system splash');
      }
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

    test('launcher icon exists in every density bucket', () {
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
      expect(File('assets/images/app_logo.png').existsSync(), isTrue,
          reason: 'Flutter splash logo asset missing');
    });
  });
}

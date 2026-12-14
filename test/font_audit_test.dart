// Static font audit — binding rule (user, 2026-12-11; supersedes
// REG-P4-004): EVERY text in the app renders in Nafees Nastaleeq as
// its PRIMARY family. Fails the build if any style, theme slot, or
// source file escapes Nafees.
//
// One measured exception, and it is a GLYPH fallback, not a second
// family: Nafees Nastaleeq has NO Latin letters (A–Z, a–z), no em/en
// dash (—/–) and no & — verified with fontTools on the bundled TTF
// (phase 4; cmap 140 glyphs: Urdu + digits + basic punctuation only).
// So every style carries `fontFamilyFallback: [naskhFamily]`; Noto
// Naskh Arabic (OFL, bundled) supplies exactly the glyphs Nafees
// lacks. Naskh is NEVER a primary family — this test enforces that by
// source scan: `naskhFamily` may appear only in a fallback list (or
// its own const definition), and 'NotoNaskhArabic' may appear only in
// app_typography.dart, the branding clamp (legacy stored names), and
// the pubspec declaration.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

void main() {
  group('AppTypography: Nafees primary on every style', () {
    final styles = <String, TextStyle>{
      'headingLarge': AppTypography.headingLarge,
      'headingMedium': AppTypography.headingMedium,
      'headingSmall': AppTypography.headingSmall,
      'titleLarge': AppTypography.titleLarge,
      'titleMedium': AppTypography.titleMedium,
      'titleSmall': AppTypography.titleSmall,
      'bodyLarge': AppTypography.bodyLarge,
      'bodyMedium': AppTypography.bodyMedium,
      'bodySmall': AppTypography.bodySmall,
      'labelLarge': AppTypography.labelLarge,
      'labelMedium': AppTypography.labelMedium,
      'labelSmall': AppTypography.labelSmall,
      'labelNastaliq': AppTypography.labelNastaliq,
      'buttonText': AppTypography.buttonText,
      'buttonNastaliq': AppTypography.buttonNastaliq,
      'appBarTitle': AppTypography.appBarTitle,
      'navLabel': AppTypography.navLabel,
      'greetingKasheeda': AppTypography.greetingKasheeda,
      'heroKasheeda': AppTypography.heroKasheeda,
      'custom': AppTypography.custom(),
      'customBody': AppTypography.customBody(),
    };

    // Phase 11: single-line component labels (buttons, nav) use
    // height 1.7 proportional so ink centres in its container;
    // every other style keeps height ≥ 2.0.
    const centred = {'buttonText', 'buttonNastaliq', 'navLabel'};
    for (final entry in styles.entries) {
      test('${entry.key} resolves to NafeesNastaleeq, height contract', () {
        final s = entry.value;
        expect(s.fontFamily, 'NafeesNastaleeq');
        if (centred.contains(entry.key)) {
          expect(s.height, 1.7);
        } else {
          expect(s.height, greaterThanOrEqualTo(2.0));
        }
        expect(
          s.fontFamilyFallback,
          [AppTypography.naskhFamily],
          reason: 'Naskh is the glyph fallback for Latin letters only',
        );
      });
    }
  });

  group('AppTheme: every text slot is Nafees Nastaleeq', () {
    late ThemeData theme;

    setUpAll(() => theme = AppTheme.lightTheme);

    test('textTheme slots (incl. defaults the theme does not override)', () {
      final t = theme.textTheme;
      final slots = <String, TextStyle?>{
        'displayLarge': t.displayLarge,
        'displayMedium': t.displayMedium,
        'displaySmall': t.displaySmall,
        'headlineLarge': t.headlineLarge,
        'headlineMedium': t.headlineMedium,
        'headlineSmall': t.headlineSmall,
        'titleLarge': t.titleLarge,
        'titleMedium': t.titleMedium,
        'titleSmall': t.titleSmall,
        'bodyLarge': t.bodyLarge,
        'bodyMedium': t.bodyMedium,
        'bodySmall': t.bodySmall,
        'labelLarge': t.labelLarge,
        'labelMedium': t.labelMedium,
        'labelSmall': t.labelSmall,
      };
      for (final entry in slots.entries) {
        expect(entry.value, isNotNull, reason: '${entry.key} must resolve');
        expect(entry.value!.fontFamily, 'NafeesNastaleeq', reason: entry.key);
      }
    });

    test('component text styles (buttons, chips, inputs, nav, snackbar)', () {
      expect(theme.appBarTheme.titleTextStyle!.fontFamily, 'NafeesNastaleeq');
      expect(theme.bottomNavigationBarTheme.selectedLabelStyle!.fontFamily,
          'NafeesNastaleeq');
      expect(theme.bottomNavigationBarTheme.unselectedLabelStyle!.fontFamily,
          'NafeesNastaleeq');
      final navSelected = theme.navigationBarTheme.labelTextStyle!
          .resolve({WidgetState.selected})!;
      expect(navSelected.fontFamily, 'NafeesNastaleeq');
      final navUnselected =
          theme.navigationBarTheme.labelTextStyle!.resolve({})!;
      expect(navUnselected.fontFamily, 'NafeesNastaleeq');
      expect(
          (theme.elevatedButtonTheme.style!.textStyle!.resolve({}) as TextStyle)
              .fontFamily,
          'NafeesNastaleeq');
      expect(
          (theme.textButtonTheme.style!.textStyle!.resolve({}) as TextStyle)
              .fontFamily,
          'NafeesNastaleeq');
      expect(
          (theme.outlinedButtonTheme.style!.textStyle!.resolve({}) as TextStyle)
              .fontFamily,
          'NafeesNastaleeq');
      expect(theme.chipTheme.labelStyle!.fontFamily, 'NafeesNastaleeq');
      expect(
          theme.inputDecorationTheme.labelStyle!.fontFamily, 'NafeesNastaleeq');
      expect(
          theme.inputDecorationTheme.hintStyle!.fontFamily, 'NafeesNastaleeq');
      expect(theme.listTileTheme.titleTextStyle!.fontFamily, 'NafeesNastaleeq');
      expect(
          theme.listTileTheme.subtitleTextStyle!.fontFamily, 'NafeesNastaleeq');
      expect(
          theme.snackBarTheme.contentTextStyle!.fontFamily, 'NafeesNastaleeq');
    });

    test('branding clamp only ever yields Nafees', () {
      expect(TenantBranding.normalizeFontFamily('NotoNaskhArabic'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('JameelNooriNastaleeq'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('JameelNooriKasheeda'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('SomeOtherFont'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('NafeesNastaleeq'),
          'NafeesNastaleeq');
    });
  });

  group('Source scan: Naskh is a glyph fallback only', () {
    test('no monospace anywhere in lib/', () {
      final offenders = <String>[];
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (!e.path.endsWith('.dart')) continue;
        final src = File(e.path).readAsStringSync();
        if (src.contains("'monospace'")) offenders.add(e.path);
      }
      expect(offenders, isEmpty,
          reason: 'every text escape must go through AppTypography');
    });

    test('naskhFamily appears only in fallback lists (or its own const)', () {
      final offenders = <String>[];
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (!e.path.endsWith('.dart')) continue;
        final lines = File(e.path).readAsStringSync().split('\n');
        for (final line in lines) {
          if (!line.contains('naskhFamily')) continue;
          if (line.contains('fontFamilyFallback') ||
              line.contains('static const String naskhFamily')) {
            continue;
          }
          offenders.add('${e.path}: $line');
        }
      }
      expect(offenders, isEmpty,
          reason: 'Naskh must never be a primary fontFamily');
    });

    test(
        "'NotoNaskhArabic' appears only in the typography const, the "
        'branding clamp, and pubspec', () {
      final matches = <String, int>{};
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (!e.path.endsWith('.dart')) continue;
        final src = File(e.path).readAsStringSync();
        final count = 'NotoNaskhArabic'.allMatches(src).length;
        if (count > 0) matches[e.path] = count;
      }
      expect(
          matches,
          {
            'lib/core/constants/app_typography.dart': 1,
            // Wave H: PDF Latin fallback only (raster fallback list +
            // embedded font files) — never a primary family.
            'lib/core/reports/pdf_kit.dart': 2,
            'lib/core/reports/urdu_pdf.dart': 1,
            'lib/providers/tenant_branding_provider.dart': 2,
          },
          reason: 'const + legacy label + PDF fallback, nothing else');
      final branding = File('lib/providers/tenant_branding_provider.dart')
          .readAsStringSync();
      expect(branding.contains("case 'NotoNaskhArabic':"), isTrue);
    });

    test('pubspec declares Nafees (primary) and Naskh (fallback only)', () {
      final src = File('pubspec.yaml').readAsStringSync();
      expect(src.contains('family: NafeesNastaleeq'), isTrue);
      expect(src.contains('family: NotoNaskhArabic'), isTrue);
    });
  });
}

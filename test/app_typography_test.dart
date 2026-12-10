// Typography system tests — resolved policy (REG-P3-019 + REG-P4-004,
// 2026-12-11).
//
// Locks the resolved type contract: Nafees Nastaleeq for display/nav/
// labels/hero (height ≥ 2.0, ≥ 15sp), Noto Naskh Arabic for body/label/
// secondary-button text (sizes unchanged, 15–17sp). The v4 "Nastaleeq
// everywhere" contract this file used to lock is gone; the Jameel
// families are removed from the bundle entirely.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';

void main() {
  group('AppTypography display styles (Nafees Nastaleeq)', () {
    final display = {
      'headingLarge': AppTypography.headingLarge,
      'headingMedium': AppTypography.headingMedium,
      'headingSmall': AppTypography.headingSmall,
      'titleLarge': AppTypography.titleLarge,
      'titleMedium': AppTypography.titleMedium,
      'titleSmall': AppTypography.titleSmall,
      'appBarTitle': AppTypography.appBarTitle,
      'buttonNastaliq': AppTypography.buttonNastaliq,
    };

    for (final entry in display.entries) {
      test('${entry.key} uses NafeesNastaleeq with height ≥ 2.0', () {
        final s = entry.value;
        expect(s.fontFamily, AppTypography.nastaliqFamily);
        expect(s.fontFamily, 'NafeesNastaleeq');
        expect(s.height, greaterThanOrEqualTo(2.0));
      });
    }

    test('display styles never go below 15sp (Nastaliq minimum)', () {
      for (final s in display.values) {
        expect(s.fontSize, greaterThanOrEqualTo(15));
      }
    });
  });

  group('AppTypography hero styles (Nafees regular)', () {
    // Kasheeda is gone (REG-P3-019): the Jameel Kasheeda subset was
    // removed with the font swap, so hero styles render in the regular
    // Nafees family at the same sizes and line heights.
    test('greetingKasheeda uses the Nastaleeq family', () {
      final s = AppTypography.greetingKasheeda;
      expect(s.fontFamily, AppTypography.nastaliqFamily);
      expect(s.fontFamily, 'NafeesNastaleeq');
      expect(s.height, greaterThanOrEqualTo(2.0));
    });

    test('heroKasheeda uses the Nastaleeq family', () {
      final s = AppTypography.heroKasheeda;
      expect(s.fontFamily, AppTypography.nastaliqFamily);
      expect(s.height, greaterThanOrEqualTo(2.0));
    });
  });

  group('AppTypography body/label/button styles (Naskh)', () {
    final body = {
      'bodyLarge': AppTypography.bodyLarge,
      'bodyMedium': AppTypography.bodyMedium,
      'bodySmall': AppTypography.bodySmall,
      'labelLarge': AppTypography.labelLarge,
      'labelMedium': AppTypography.labelMedium,
      'labelSmall': AppTypography.labelSmall,
      'buttonText': AppTypography.buttonText,
    };

    for (final entry in body.entries) {
      test('${entry.key} uses NotoNaskhArabic', () {
        final s = entry.value;
        expect(s.fontFamily, AppTypography.naskhFamily);
        expect(s.fontFamily, 'NotoNaskhArabic');
      });
    }

    test('body sizes are unchanged by the font swap (15–17sp)', () {
      expect(AppTypography.bodyLarge.fontSize, 17);
      expect(AppTypography.bodyMedium.fontSize, 16);
      expect(AppTypography.bodySmall.fontSize, 15);
      expect(AppTypography.labelLarge.fontSize, 16);
      expect(AppTypography.labelMedium.fontSize, 15);
      expect(AppTypography.labelSmall.fontSize, 15);
      expect(AppTypography.buttonText.fontSize, 18);
    });

    test('Naskh body styles fall back to Nastaleeq, never system font', () {
      for (final s in body.values) {
        expect(s.fontFamilyFallback, contains(AppTypography.nastaliqFamily));
      }
    });

    test('display styles still fall back to Naskh, never system font', () {
      final all = [
        AppTypography.headingLarge,
        AppTypography.headingMedium,
        AppTypography.headingSmall,
        AppTypography.titleLarge,
        AppTypography.titleMedium,
        AppTypography.titleSmall,
        AppTypography.appBarTitle,
        AppTypography.buttonNastaliq,
        AppTypography.labelNastaliq,
        AppTypography.navLabel,
      ];
      for (final s in all) {
        expect(s.fontFamily, AppTypography.nastaliqFamily);
        expect(s.fontFamilyFallback, contains(AppTypography.naskhFamily));
      }
    });
  });

  group('AppTypography short Urdu labels (Nafees Nastaleeq)', () {
    test('navLabel uses NafeesNastaleeq with height >= 2.0', () {
      final s = AppTypography.navLabel;
      expect(s.fontFamily, AppTypography.nastaliqFamily);
      expect(s.fontFamily, 'NafeesNastaleeq');
      expect(s.height, greaterThanOrEqualTo(2.0));
    });

    test('labelNastaliq uses NafeesNastaleeq, >= 15sp, height >= 2.0', () {
      final s = AppTypography.labelNastaliq;
      expect(s.fontFamily, AppTypography.nastaliqFamily);
      expect(s.fontFamily, 'NafeesNastaleeq');
      expect(s.fontSize, greaterThanOrEqualTo(15));
      expect(s.height, greaterThanOrEqualTo(2.0));
    });
  });
}

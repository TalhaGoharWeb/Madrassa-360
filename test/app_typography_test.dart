// Typography system tests — binding rule (user, 2026-12-11; supersedes
// REG-P4-004).
//
// Locks the type contract: EVERY text element in the app renders in
// Nafees Nastaleeq as its PRIMARY family (≥ 15sp) — display, body,
// labels, buttons, hero. Body/multi-line styles keep height ≥ 2.0;
// single-line component labels (buttons, nav, chips — phase 11) use
// height 1.7 with proportional leading so the ink centres in its
// container instead of sitting high in a 2.0 line box. Noto Naskh Arabic survives
// ONLY as the glyph fallback (Nafees has no Latin letters —
// fontTools-verified, phase 4); it is never a primary family. The old
// split (Nastaleeq display/nav/labels, Noto Naskh Arabic body/small)
// is retired.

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

  group('AppTypography body/label/button styles (Nafees Nastaleeq)', () {
    final body = {
      'bodyLarge': AppTypography.bodyLarge,
      'bodyMedium': AppTypography.bodyMedium,
      'bodySmall': AppTypography.bodySmall,
      'labelLarge': AppTypography.labelLarge,
      'labelMedium': AppTypography.labelMedium,
      'labelSmall': AppTypography.labelSmall,
    };

    for (final entry in body.entries) {
      test('${entry.key} uses NafeesNastaleeq with height ≥ 2.0', () {
        final s = entry.value;
        expect(s.fontFamily, AppTypography.nastaliqFamily);
        expect(s.fontFamily, 'NafeesNastaleeq');
        expect(s.height, greaterThanOrEqualTo(2.0));
      });
    }

    test('body sizes are unchanged by the font switch (15–17sp)', () {
      expect(AppTypography.bodyLarge.fontSize, 17);
      expect(AppTypography.bodyMedium.fontSize, 16);
      expect(AppTypography.bodySmall.fontSize, 15);
      expect(AppTypography.labelLarge.fontSize, 16);
      expect(AppTypography.labelMedium.fontSize, 15);
      expect(AppTypography.labelSmall.fontSize, 15);
      expect(AppTypography.buttonText.fontSize, 18);
    });

    test('every style carries the Naskh glyph fallback, never as primary', () {
      // Nafees has no Latin letters (fontTools-verified), so every
      // style falls back to Naskh for exactly those glyphs — and Naskh
      // is never the primary family. The font-audit test
      // (test/font_audit_test.dart) enforces the same rule by source
      // scan.
      final all = [
        ...body.values,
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
        AppTypography.greetingKasheeda,
        AppTypography.heroKasheeda,
      ];
      for (final s in all) {
        expect(s.fontFamily, AppTypography.nastaliqFamily);
        expect(s.fontFamilyFallback, [AppTypography.naskhFamily]);
      }
    });
  });

  group('AppTypography short Urdu labels (Nafees Nastaleeq)', () {
    test('navLabel uses NafeesNastaleeq, centred single-line metrics', () {
      final s = AppTypography.navLabel;
      expect(s.fontFamily, AppTypography.nastaliqFamily);
      expect(s.fontFamily, 'NafeesNastaleeq');
      expect(s.height, 1.7);
    });

    test('button styles use centred single-line metrics (phase 11)', () {
      for (final s in [
        AppTypography.buttonNastaliq,
        AppTypography.buttonText,
        AppTypography.labelCentered,
        AppTypography.labelCenteredSmall,
      ]) {
        expect(s.fontFamily, AppTypography.nastaliqFamily);
        expect(s.height, 1.7);
        expect(s.fontSize, greaterThanOrEqualTo(15));
      }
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

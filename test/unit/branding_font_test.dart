/// Unit tests for [TenantBranding.normalizeFontFamily] — the font clamp
/// (P2-4a, phase 4): only Nafees Nastaleeq passes through. Jameel names,
/// stored Naskh names, and anything unknown fall back to Nafees
/// Nastaleeq, so Urdu text never renders in the platform system font
/// ("font didn't load").

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

void main() {
  group('TenantBranding.normalizeFontFamily', () {
    test('the bundled family passes through', () {
      expect(TenantBranding.normalizeFontFamily('NafeesNastaleeq'),
          'NafeesNastaleeq');
    });

    test('stored Naskh names map to Nafees (phase 4)', () {
      // Rows written while the old policy split body text to Naskh
      // store 'NotoNaskhArabic'; Naskh is no longer bundled, so they
      // must map to Nafees like every other legacy name.
      expect(TenantBranding.normalizeFontFamily('NotoNaskhArabic'),
          'NafeesNastaleeq');
    });

    test('Jameel names map to Nafees', () {
      expect(TenantBranding.normalizeFontFamily('JameelNooriNastaleeq'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('JameelNooriKasheeda'),
          'NafeesNastaleeq');
    });

    test('unknown, null and empty map to Nafees', () {
      expect(TenantBranding.normalizeFontFamily('Comic Sans MS'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('Jameel Noori Nastaleeq'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily(null), 'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily(''), 'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('   '), 'NafeesNastaleeq');
    });
  });
}

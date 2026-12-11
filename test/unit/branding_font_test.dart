/// Unit tests for [TenantBranding.normalizeFontFamily] — the font clamp
/// (P2-4a): only the two bundled families pass through. Jameel names
/// and anything unknown fall back to Nafees Nastaleeq, so Urdu text
/// never renders in the platform system font ("font didn't load").

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

void main() {
  group('TenantBranding.normalizeFontFamily', () {
    test('bundled families pass through', () {
      expect(TenantBranding.normalizeFontFamily('NafeesNastaleeq'),
          'NafeesNastaleeq');
      expect(TenantBranding.normalizeFontFamily('NotoNaskhArabic'),
          'NotoNaskhArabic');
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

// Grade-bands unit tests (REG-P2-023).
//
// Implementation files under test:
//   lib/data/models/grade_bands.dart        (GradeBand / GradeBands)
//   lib/providers/grade_bands_provider.dart (gradeBandsProvider)
//
// The single shared scale: tenant_settings.grade_bands (migration 058)
// on the server, GradeBands in Dart. The provider falls back to
// GradeBands.defaults whenever the tenant has no stored bands or the
// read fails — grading never crashes and never invents a scale.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/models/grade_bands.dart';
import 'package:madrasa_360/providers/grade_bands_provider.dart';

void main() {
  group('GradeBands.defaults (Urdu scale)', () {
    test('boundaries match the scale the app showed before 058', () {
      const g = GradeBands.defaults;
      expect(g.gradeFor(100), 'الف+');
      expect(g.gradeFor(90), 'الف+');
      expect(g.gradeFor(89.99), 'الف');
      expect(g.gradeFor(80), 'الف');
      expect(g.gradeFor(70), 'ب');
      expect(g.gradeFor(60), 'ج');
      expect(g.gradeFor(50), 'د');
      expect(g.gradeFor(49.99), 'فیل');
      expect(g.gradeFor(0), 'فیل');
      expect(g.gradeFor(null), '—');
    });

    test('toJson round-trips through fromJson', () {
      final back = GradeBands.fromJson(GradeBands.defaults.toJson());
      expect(back.gradeFor(95), 'الف+');
      expect(back.gradeFor(30), 'فیل');
      expect(back.bands.length, GradeBands.defaults.bands.length);
    });
  });

  group('GradeBands.fromJson / tryParse', () {
    test('parses a custom tenant scale', () {
      final g = GradeBands.fromJson([
        {'min': 85, 'label': 'ممتاز'},
        {'min': 60, 'label': 'اوسط'},
        {'min': 0, 'label': 'کمزور'},
      ]);
      expect(g.gradeFor(90), 'ممتاز');
      expect(g.gradeFor(70), 'اوسط');
      expect(g.gradeFor(10), 'کمزور');
    });

    test('tryParse returns null for null input (NULL column = default)', () {
      expect(GradeBands.tryParse(null), isNull);
    });

    test('tryParse returns null for malformed shapes, never throws', () {
      expect(GradeBands.tryParse('not a list'), isNull);
      expect(GradeBands.tryParse([]), isNull); // empty: no fallback band
      expect(
          GradeBands.tryParse([
            {'min': 90}
          ]),
          isNull); // missing label
      expect(
          GradeBands.tryParse([
            {'label': 'A'}
          ]),
          isNull); // missing min
      expect(
          GradeBands.tryParse([
            {'min': '90', 'label': 'A'}
          ]),
          isNull);
      expect(
          GradeBands.tryParse([
            {'min': 101, 'label': 'A'}
          ]),
          isNull);
      expect(
          GradeBands.tryParse([
            {'min': -1, 'label': 'A'}
          ]),
          isNull);
      expect(
          GradeBands.tryParse([
            {'min': 90, 'label': ''}
          ]),
          isNull);
      expect(
          GradeBands.tryParse([
            {'min': 90, 'label': 'A'},
            'junk'
          ]),
          isNull);
    });

    test('fromJson throws FormatException on malformed shapes', () {
      expect(() => GradeBands.fromJson([]), throwsFormatException);
      expect(() => GradeBands.fromJson('nope'), throwsFormatException);
    });

    test('non-decreasing mins are rejected (first-match-wins needs order)', () {
      expect(
        () => GradeBands([
          const GradeBand(min: 50, label: 'D'),
          const GradeBand(min: 90, label: 'A+'),
          const GradeBand(min: 0, label: 'F'),
        ]),
        throwsFormatException,
      );
      expect(
        () => GradeBands([
          const GradeBand(min: 90, label: 'A+'),
          const GradeBand(min: 90, label: 'A'),
          const GradeBand(min: 0, label: 'F'),
        ]),
        throwsFormatException,
      );
    });

    test('more than 12 bands are rejected', () {
      expect(
        () => GradeBands(
          List.generate(13, (i) => GradeBand(min: 100 - i * 5, label: 'L$i')),
        ),
        throwsFormatException,
      );
    });
  });

  group('gradeBandsProvider', () {
    test('no active tenant yields the default scale without touching Supabase',
        () async {
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);
      final bands = await container.read(gradeBandsProvider.future);
      expect(bands.gradeFor(95), 'الف+');
      expect(bands.gradeFor(30), 'فیل');
      expect(bands.bands.length, GradeBands.defaults.bands.length);
    });
  });
}

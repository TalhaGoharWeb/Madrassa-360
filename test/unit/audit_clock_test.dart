/// AuditClock seam unit tests (REG-P4-033).
///
/// Implementation file under test:
///   lib/core/utils/audit_urdu.dart
///     (AuditClock, toKarachiTime, karachiDayStartUtc, karachiNow)
///
/// What is real here: the injectable offset + now-provider — overriding
/// the offset moves every conversion, overriding now moves karachiNow,
/// and reset() restores the production UTC+5 / real-now behaviour.
/// Existing conversion behaviour is pinned by audit_urdu_test.dart;
/// this file pins only the seam.
///
/// Pure Dart, no widgets.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/audit_urdu.dart';

void main() {
  tearDown(AuditClock.reset);

  group('AuditClock seam (REG-P4-033)', () {
    test('production defaults: UTC+5 offset, real now', () {
      expect(AuditClock.karachiOffset, const Duration(hours: 5));
      final before = DateTime.now().toUtc();
      final now = AuditClock.now();
      final after = DateTime.now().toUtc();
      expect(
        now.isAfter(before.subtract(const Duration(seconds: 5))) &&
            now.isBefore(after.add(const Duration(seconds: 5))),
        isTrue,
      );
    });

    test('overriding the offset moves toKarachiTime', () {
      final instant = DateTime.utc(2026, 9, 26, 10, 0);
      expect(toKarachiTime(instant), DateTime.utc(2026, 9, 26, 15, 0));

      AuditClock.karachiOffset = const Duration(hours: 6);
      expect(toKarachiTime(instant), DateTime.utc(2026, 9, 26, 16, 0));
    });

    test('overriding the offset moves karachiDayStartUtc', () {
      expect(karachiDayStartUtc(DateTime(2026, 9, 26)),
          DateTime.utc(2026, 9, 25, 19, 0));
      AuditClock.karachiOffset = const Duration(hours: 6);
      expect(karachiDayStartUtc(DateTime(2026, 9, 26)),
          DateTime.utc(2026, 9, 25, 18, 0));
    });

    test('overriding now moves karachiNow', () {
      AuditClock.now = () => DateTime.utc(2026, 9, 26, 10, 0);
      expect(karachiNow(), DateTime.utc(2026, 9, 26, 15, 0));
    });

    test('reset restores production behaviour', () {
      AuditClock.now = () => DateTime.utc(2020, 1, 1);
      AuditClock.karachiOffset = const Duration(hours: 0);
      AuditClock.reset();
      expect(AuditClock.karachiOffset, const Duration(hours: 5));
      expect(AuditClock.now().year, DateTime.now().year);
      expect(toKarachiTime(DateTime.utc(2026, 9, 26, 10, 0)),
          DateTime.utc(2026, 9, 26, 15, 0));
    });
  });
}

/// Auth-error mapping unit tests (REG-P3-059).
///
/// Implementation file under test:
///   lib/data/repositories/auth_repository.dart
///     (top-level mapAuthErrorToUrdu; AuthRepository._mapAuthError
///     delegates to it)
///
/// What is real here: every branch of the mapper — the
/// invalid-credentials collapse (account-enumeration resistance),
/// email-not-confirmed, rate limit, expired session, and the generic
/// fallback. The mapping is pure, so it is pinned without a client.
///
/// Pure Dart, no widgets.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/repositories/auth_repository.dart';

void main() {
  group('mapAuthErrorToUrdu (REG-P3-059)', () {
    test('invalid-credentials variants collapse to ONE generic message', () {
      const expected = 'غلط ای میل یا پاس ورڈ';
      expect(mapAuthErrorToUrdu('Invalid login credentials'), expected);
      expect(mapAuthErrorToUrdu('invalid email or password'), expected);
      // The caller must not learn whether the e-mail exists.
      expect(mapAuthErrorToUrdu('User not found'), expected);
      expect(mapAuthErrorToUrdu('No user found with that email'), expected);
      // Case-insensitive: Supabase capitalisation must not leak through.
      expect(mapAuthErrorToUrdu('INVALID LOGIN CREDENTIALS'), expected);
    });

    test('email-not-confirmed is its own message', () {
      expect(mapAuthErrorToUrdu('Email not confirmed'),
          'ای میل کی تصدیق نہیں ہوئی');
      expect(mapAuthErrorToUrdu('email not confirmed — check inbox'),
          'ای میل کی تصدیق نہیں ہوئی');
    });

    test('rate limit / too many requests', () {
      expect(mapAuthErrorToUrdu('Too many requests'),
          'بہت زیادہ کوششیں — کچھ دیر بعد دوبارہ کوشش کریں');
      expect(mapAuthErrorToUrdu('rate limit exceeded'),
          'بہت زیادہ کوششیں — کچھ دیر بعد دوبارہ کوشش کریں');
    });

    test('expired session / invalid refresh token', () {
      expect(mapAuthErrorToUrdu('Token expired'),
          'سیشن ختم ہو گیا — دوبارہ لاگ ان کریں');
      expect(mapAuthErrorToUrdu('invalid refresh token'),
          'سیشن ختم ہو گیا — دوبارہ لاگ ان کریں');
    });

    test('unknown errors fall back to the generic message (never raw)', () {
      expect(mapAuthErrorToUrdu('something exploded'), 'لاگ ان میں خرابی');
      expect(mapAuthErrorToUrdu(''), 'لاگ ان میں خرابی');
      // Raw Supabase text must never reach the user verbatim.
      expect(mapAuthErrorToUrdu('JWT expired'), isNot(contains('JWT')));
    });
  });
}

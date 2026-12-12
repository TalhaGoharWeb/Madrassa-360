import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/whatsapp.dart';

/// Phase 13b: free wa.me parent messages — number normalisation and
/// Urdu message builders. The app cannot confirm delivery; these
/// tests pin the link/message shape only.
void main() {
  group('normalizeWhatsAppNumber', () {
    test('local Pakistani 03… becomes 923…', () {
      expect(normalizeWhatsAppNumber('03001234567'), '923001234567');
      expect(normalizeWhatsAppNumber('0345-1234567'), '923451234567');
      expect(normalizeWhatsAppNumber('0300 123 4567'), '923001234567');
    });

    test('+92 and 0092 forms become 92…', () {
      expect(normalizeWhatsAppNumber('+92 300 1234567'), '923001234567');
      expect(normalizeWhatsAppNumber('+923001234567'), '923001234567');
      expect(normalizeWhatsAppNumber('00923001234567'), '923001234567');
      expect(normalizeWhatsAppNumber('923001234567'), '923001234567');
    });

    test('parentheses and Urdu digits are handled', () {
      expect(normalizeWhatsAppNumber('(0300) 1234567'), '923001234567');
      expect(normalizeWhatsAppNumber('۰۳۰۰۱۲۳۴۵۶۷'), '923001234567');
    });

    test('other international numbers are kept', () {
      expect(normalizeWhatsAppNumber('+44 20 7946 0958'), '442079460958');
      expect(normalizeWhatsAppNumber('00442079460958'), '442079460958');
    });

    test('empty / invalid returns null', () {
      expect(normalizeWhatsAppNumber(null), isNull);
      expect(normalizeWhatsAppNumber(''), isNull);
      expect(normalizeWhatsAppNumber('   '), isNull);
      expect(normalizeWhatsAppNumber('12345'), isNull);
      expect(normalizeWhatsAppNumber('0300123'), isNull); // too short local
      expect(normalizeWhatsAppNumber('abcdefghijk'), isNull);
      expect(normalizeWhatsAppNumber('0300-abc-4567'), isNull);
      expect(normalizeWhatsAppNumber('921234567890'), isNull); // 92 + non-3
      expect(normalizeWhatsAppNumber('92300123456'), isNull); // 11 digits
    });
  });

  group('message builders', () {
    test('absence message names student, date, madrasa', () {
      final m = absenceMessage(
        studentName: 'احمد رضا',
        dateLabel: 'ہفتہ، 12 دسمبر 2026',
        madrasaName: 'جامعہ اسلامیہ',
      );
      expect(m, startsWith('السلام علیکم'));
      expect(m, contains('احمد رضا'));
      expect(m, contains('12 دسمبر 2026'));
      expect(m, contains('جامعہ اسلامیہ'));
    });

    test('fee reminder carries formatPK amount and month', () {
      final m = feeReminderMessage(
        studentName: 'بلال احمد',
        remaining: 4300,
        monthLabel: 'ستمبر 2026',
      );
      expect(m, contains('بلال احمد'));
      expect(m, contains('4,300 روپے'));
      expect(m, contains('ستمبر 2026'));
    });

    test('announcement and greeting builders', () {
      final a = announcementMessage(title: 'چھٹی', body: 'کل چھٹی ہوگی');
      expect(a, contains('چھٹی'));
      expect(a, contains('کل چھٹی ہوگی'));
      final g = greetingMessage(studentName: 'زید');
      expect(g, contains('زید'));
    });

    test('wa.me URI round-trips the Urdu message', () {
      final message = absenceMessage(
        studentName: 'احمد رضا',
        dateLabel: 'ہفتہ، 12 دسمبر 2026',
      );
      final uri = whatsAppUri('923001234567', message);
      expect(uri.scheme, 'https');
      expect(uri.host, 'wa.me');
      expect(uri.path, '/923001234567');
      expect(uri.queryParameters['text'], message);
    });
  });
}

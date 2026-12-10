/// URL validator + filename sanitizer unit tests (REG-P3-061).
///
/// Implementation file under test:
///   lib/core/utils/validators.dart
///     (Validators.url, Validators.sanitizeFilename)
///
/// What is real here: the exact accept/reject rules for user-supplied
/// links (tenant logos, certificate links) and filenames (report
/// exports, uploads) before they are stored or opened.
///
/// Pure Dart, no widgets.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/validators.dart';

void main() {
  group('Validators.url (REG-P3-061)', () {
    test('accepts http and https URLs with a host', () {
      expect(Validators.url('https://example.com/logo.png'), isNull);
      expect(Validators.url('http://madrassa360.com'), isNull);
      expect(
          Validators.url('https://drive.google.com/file/d/abc/view'), isNull);
    });

    test('rejects empty and null', () {
      expect(Validators.url(null), isNotNull);
      expect(Validators.url(''), isNotNull);
    });

    test('rejects non-http(s) schemes', () {
      expect(Validators.url('ftp://example.com/file'), isNotNull);
      expect(Validators.url('javascript:alert(1)'), isNotNull);
      expect(Validators.url('file:///etc/passwd'), isNotNull);
      expect(Validators.url('mailto:a@b.com'), isNotNull);
    });

    test('rejects scheme-less and host-less input', () {
      expect(Validators.url('example.com'), isNotNull);
      expect(Validators.url('https://'), isNotNull);
      expect(Validators.url('https:///path'), isNotNull);
    });

    test('rejects embedded whitespace', () {
      expect(Validators.url('https://exa mple.com'), isNotNull);
      expect(Validators.url('https://example.com/a b'), isNotNull);
    });

    test('trims surrounding whitespace before validating', () {
      expect(Validators.url('  https://example.com  '), isNull);
    });
  });

  group('Validators.sanitizeFilename (REG-P3-061)', () {
    test('leaves clean names untouched', () {
      expect(Validators.sanitizeFilename('report.pdf'), 'report.pdf');
      expect(Validators.sanitizeFilename('fees-2026-01.xlsx'),
          'fees-2026-01.xlsx');
    });

    test('strips path separators (no directory traversal)', () {
      expect(Validators.sanitizeFilename('my/report.pdf'), 'my_report.pdf');
      expect(
          Validators.sanitizeFilename('..\\..\\etc\\passwd'), '_.._etc_passwd');
      expect(Validators.sanitizeFilename('../../etc/passwd'), '_.._etc_passwd');
    });

    test('strips Windows-illegal characters and control chars', () {
      expect(Validators.sanitizeFilename('a<b>c:d"e|f?g*h.pdf'),
          'a_b_c_d_e_f_g_h.pdf');
      expect(Validators.sanitizeFilename('a\x01b'), 'a_b');
    });

    test('trims leading dots/spaces — no hidden or extension-only names', () {
      expect(Validators.sanitizeFilename('...report.pdf'), 'report.pdf');
      expect(Validators.sanitizeFilename('  report.pdf  '), 'report.pdf');
    });

    test('caps length at 100 characters', () {
      final long = 'a' * 150;
      final out = Validators.sanitizeFilename(long);
      expect(out.length, 100);
      expect(out, 'a' * 100);
    });

    test('neutralises Windows reserved device names', () {
      expect(Validators.sanitizeFilename('CON'), '_CON');
      expect(Validators.sanitizeFilename('nul.txt'), '_nul.txt');
      expect(Validators.sanitizeFilename('COM1'), '_COM1');
    });

    test('never returns empty — falls back to "file"', () {
      expect(Validators.sanitizeFilename(''), 'file');
      expect(Validators.sanitizeFilename('   '), 'file');
      expect(Validators.sanitizeFilename('...'), 'file');
      expect(Validators.sanitizeFilename('///'), '___');
    });
  });
}

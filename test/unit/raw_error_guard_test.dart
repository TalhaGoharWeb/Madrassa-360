/// CODE-H2 static guard — raw errors must never reach the UI.
///
/// There was NO such guard before Wave B (deep audit 2026-12-13,
/// Area 2: "No static guard test"), which is exactly how conflict
/// review, the reports hub, the backup screen and 9 master-admin
/// screens shipped `SnackBar(Text('…: $e'))` / `_error = e.toString()`
/// — raw Postgrest/SQL/English text rendered to users. This test
/// scans the presentation layer (plus the conflict-review screen,
/// the master-admin guard, and the license repository whose
/// exception message is rendered verbatim) for the raw patterns and
/// fails CI if any return.
///
/// The matcher itself is unit-tested below against the exact pre-fix
/// lines, so a future regex edit cannot silently blind the guard.
///
/// Legitimate patterns deliberately NOT flagged:
///  * `e.message` on AppException / LicenseOperationException —
///    those messages are safe Urdu by construction (CODE-H2);
///  * string-matching classifiers (`msg.contains('permission')`)
///    that map to Urdu copy (CODE-M4 territory);
///  * internal throws that are caught and mapped before rendering
///    (e.g. import_screen's StateError → studentSaveErrorReason).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Raw-error-to-UI patterns. Each is line-scoped on purpose: the
/// pre-fix sites were all single-line interpolations/assignments.
final _rawPatterns = <String, RegExp>{
  // _error = e.toString();  _missingTable = e.toString();
  'error-field assigned raw toString':
      RegExp(r'_\w+\s*=\s*(e|error|err)\.toString\(\)'),
  // SnackBar(content: Text('حل ناکام: $e')) / _notice = 'خرابی: $e';
  'raw catch variable interpolated after colon':
      RegExp(r":\s*\$(e|error|err)['\x22]"),
  'raw catch variable interpolated in braces':
      RegExp(r':\s*\$\{(e|error|err)\}'),
  // _status = 'ریسٹور ناکام: ${e.message}';
  'raw exception message interpolated': RegExp(r'\$\{(e|error|err)\.message\}'),
  // Text('$e') / Text(e.toString())
  'raw error rendered as Text': RegExp(
      r"Text\(\s*['\x22]\$(e|error|err)['\x22]|Text\(\s*(e|error|err)\.toString\(\)"),
  // throw LicenseOperationException('لائسنس منسوخ نہیں ہو سکا: $e');
  'exception message embeds raw cause':
      RegExp(r"throw\s+\w*Exception\(\s*'[^']*\$(e|error|err)\b"),
  // _error = '… $e'; (any interpolation into an error field)
  'error field assigned interpolated raw': RegExp(
      r"_(error|notice|status|message)\w*\s*=\s*'[^']*\$(e|error|err)\b"),
};

List<String> _violationsIn(String source, String path) {
  final out = <String>[];
  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    // Comments explaining the old bug are not violations.
    if (line.trimLeft().startsWith('//')) continue;
    for (final entry in _rawPatterns.entries) {
      // A throw line is not UI rendering: internal throws caught and
      // mapped before display are fine (import_screen's StateError →
      // studentSaveErrorReason). Only the exception-embed pattern
      // applies to throws, because that message IS rendered verbatim.
      if (line.contains('throw ') &&
          entry.key != 'exception message embeds raw cause') {
        continue;
      }
      if (entry.value.hasMatch(line)) {
        out.add('$path:${i + 1} [${entry.key}] ${line.trim()}');
      }
    }
  }
  return out;
}

void main() {
  group('CODE-H2 guard matcher sensitivity (pre-fix lines must match)', () {
    const preFixLines = [
      "          SnackBar(content: Text('حل ناکام: \$e')),",
      "          SnackBar(content: Text('دوبارہ نہیں بھیجا جا سکا: \$e')),",
      "          _notice = 'خرابی: \$e';",
      '      _error = e.toString();',
      '        _missingTable = e.toString();',
      '      setState(() => _error = e.toString());',
      r"          setState(() => _status = 'ریسٹور ناکام: ${e.message}');",
      "      throw LicenseOperationException('لائسنس منسوخ نہیں ہو سکا: \$e');",
    ];
    for (final line in preFixLines) {
      test('flags: ${line.trim()}', () {
        expect(_violationsIn(line, 'sample.dart'), isNotEmpty);
      });
    }

    test('does not flag mapped/safe patterns', () {
      const safe = [
        "      _error = ErrorBoundary.handleErrorSimple(e, st, tag: 'x');",
        '      _error = e.message; // LicenseOperationException, safe Urdu',
        "        SnackBar(content: Text('حل نہیں ہو سکا — \$message')),",
        '      final msg = e.toString().toLowerCase();',
        "      if (msg.contains('permission')) showUrdu();",
        "      AppLogger().warning('x failed', error: e);",
        // Internal throw, caught + mapped before rendering.
        "            throw StateError('darja create failed: \$error');",
      ];
      for (final line in safe) {
        expect(_violationsIn(line, 'sample.dart'), isEmpty, reason: line);
      }
    });
  });

  test('CODE-H2: no raw error reaches the UI in presentation code', () {
    final roots = <FileSystemEntity>[
      Directory('lib/presentation'),
      Directory('lib/core/widgets'),
      File('lib/core/sync/conflict_review_screen.dart'),
      // Its exception message is rendered verbatim by the licenses
      // screen, so it is held to the same standard.
      File('lib/data/repositories/license_repository.dart'),
    ];
    final violations = <String>[];
    var scanned = 0;
    for (final root in roots) {
      final files = root is File
          ? [root]
          : (root as Directory)
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart'));
      for (final file in files) {
        scanned++;
        violations.addAll(_violationsIn(file.readAsStringSync(), file.path));
      }
    }
    // Guard against the scan silently covering nothing (wrong CWD).
    expect(scanned, greaterThan(100),
        reason: 'presentation scan must cover the screen tree');
    expect(violations, isEmpty,
        reason: 'Route these through ErrorBoundary/AppException userMessage '
            '(Urdu) and log the raw error via AppLogger:\n'
            '${violations.join('\n')}');
  });
}

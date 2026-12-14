/// CODE-H2 / Wave H (Code N1) static guard — raw errors must never
/// reach the UI. This is the ONE merged raw-error guard.
///
/// History: Wave B added a line-scoped, variable-name-bound guard
/// scanning only presentation code (deep audit 2026-12-14, Area 5
/// N1: "two guards divergent/blind — line-scoped, variable-name-
/// bound, partial scan; indirection/multi-line/core-UI/untyped
/// e.message pass"). A second, weaker colour guard in
/// phase11_positioning_test.dart duplicated a subset of the
/// phase-10 foreground guard; that duplicate is removed and the
/// phase-10 scanner is the single colour guard. This file is the
/// single raw-error guard, strengthened to:
///  * scan ALL of lib/ (not just presentation),
///  * work on statement chunks, so multi-line sinks are caught,
///  * discover catch-variable names from `catch (x)` / `on T
///    catch (x)` instead of only e/error/err,
///  * follow indirection: `final msg = e.toString(); Text(msg)`
///    and `final failure = e; _error = failure.message`,
///  * flag untyped `e.message` rendered to UI, while allowing
///    `e.message` on exception types whose message is safe Urdu
///    by construction (AppException and friends below).
///
/// Legitimate patterns deliberately NOT flagged:
///  * classifiers (`msg.contains('permission')`, `_mapAuthError`)
///    that map to Urdu copy,
///  * `technicalDetails:` / AppLogger diagnostics (never rendered),
///  * internal diagnostic codes (`reasons: ['open_failed:...']`,
///    channel `failed('email_error: $e')`) mapped to Urdu before
///    display (backupReasonUrdu),
///  * internal `throw StateError(...)` caught and mapped before
///    rendering; `throw SomeException('... $e')` IS flagged because
///    that message is rendered verbatim (license repository).
/// A chunk carrying `// raw-error-guard: ok <reason>` is exempt.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Exception types whose `.message` is safe Urdu by construction.
const _safeMessageTypes = {
  'AppException',
  'AuthenticationException',
  'LicenseOperationException',
  'DemoDataException',
  'TenantLogoDenied',
  'DuplicateStudentException',
  'ImportParseException',
  '_FeeParseError',
};

/// Finds raw-error-to-UI violations in [source]. [isUi] files are
/// held to the stricter rule (any interpolated catch variable in a
/// returned/assigned string is flagged); non-UI files are flagged
/// for UI sinks and verbatim-rendered exception messages.
List<String> findRawErrorViolations(String path, String source,
    {required bool isUi}) {
  // Blank full-line comments, preserving offsets/line numbers.
  final cleaned = source.split('\n').map((line) {
    return line.trimLeft().startsWith('//') ? '' : line;
  }).join('\n');

  // Catch declarations: position, variable name, declared type.
  final catches = <({int pos, String name, String? type})>[];
  for (final m in RegExp(r'(?:on\s+([\w.]+)\s+)?catch\s*\(\s*(\w+)')
      .allMatches(cleaned)) {
    catches.add((pos: m.start, name: m.group(2)!, type: m.group(1)));
  }
  // Conventional names are treated as catch variables even when the
  // binding is an async error builder (`error: (e, _) => ...`).
  final catchNames = {'e', 'error', 'err', for (final c in catches) c.name};

  bool isSafeMessage(String name, int pos) {
    // Nearest preceding catch declaration of this name decides.
    String? type;
    var found = false;
    for (final c in catches) {
      if (c.name == name && c.pos < pos) {
        type = c.type;
        found = true;
      }
    }
    if (!found || type == null) return false;
    return _safeMessageTypes.contains(type.split('.').last);
  }

  int lineOf(int pos) => '\n'.allMatches(cleaned.substring(0, pos)).length + 1;

  // Statement chunks (split on ';'), with offsets. Multi-line sinks
  // and assignments live inside one chunk.
  final chunks = <({int pos, String text})>[];
  var start = 0;
  for (var i = 0; i < cleaned.length; i++) {
    if (cleaned[i] == ';') {
      chunks.add((pos: start, text: cleaned.substring(start, i + 1)));
      start = i + 1;
    }
  }
  if (start < cleaned.length) {
    chunks.add((pos: start, text: cleaned.substring(start)));
  }

  bool exempt(String chunk) =>
      chunk.contains('raw-error-guard: ok') ||
      chunk.contains('technicalDetails:') ||
      chunk.contains('AppLogger') ||
      chunk.contains('debugPrint') ||
      // Persisted to the local DB error column for diagnostics,
      // never rendered (sync quarantine / pending-uploads).
      RegExp(r'custom(Update|Insert|Select)\(').hasMatch(chunk);

  // Strip mapper/classifier call spans: their output is safe Urdu
  // (or a lowercase classifier string), even though the raw error
  // is an argument: `_mapAuthError(e.message)`,
  // `e.toString().toLowerCase()`.
  String stripMapped(String chunk) => chunk
      .replaceAll(RegExp(r'(_map\w*|handleError\w*)\([^)]*\)'), 'MAPPED')
      .replaceAll(RegExp(r'\w+\.toString\(\)\.toLowerCase\(\)'), 'CLASSIFIER');

  // Raw reference to a catch variable inside [chunk] at [pos]:
  // interpolation, .message or .toString() (unsafe type only for
  // .message; interpolation/toString are always raw).
  String? rawRefIn(String rawChunk, int pos) {
    final chunk = stripMapped(rawChunk);
    for (final name in catchNames) {
      final n = RegExp.escape(name);
      // Bare interpolation only: `$e` / `${e}`. `${e.value}` is a
      // loop variable's field, not the raw error object.
      if (RegExp('\\\$(?:$n(?![\\w.])|\\{$n\\})').hasMatch(chunk) ||
          RegExp('\\b$n\\.toString\\(\\)').hasMatch(chunk)) {
        return name;
      }
      final msg = RegExp('\\b$n\\.message\\b').firstMatch(chunk);
      if (msg != null && !isSafeMessage(name, pos + msg.start)) {
        return name;
      }
    }
    return null;
  }

  // Indirection: variables tainted by a raw catch reference, or by
  // aliasing the catch variable itself.
  final tainted = <String>{};
  for (final chunk in chunks) {
    final assign = RegExp(
            r'(?:final|var|late final|String|Object|dynamic)\s+(\w+)\s*=\s*([^=].*)$',
            dotAll: true)
        .firstMatch(chunk.text.trim());
    if (assign == null) continue;
    final lhs = assign.group(1)!;
    if (lhs.startsWith('_')) continue; // error fields are sinks below
    final rhs = assign.group(2)!;
    if (exempt(chunk.text)) continue;
    // Classifier/mapper calls produce safe Urdu, not raw text.
    if (RegExp(r'(_map\w*|handleError\w*|userMessage|toLowerCase|contains\()')
        .hasMatch(rhs)) {
      continue;
    }
    final alias = RegExp(r'^(\w+)\s*;?$').firstMatch(rhs.trim());
    if ((alias != null && catchNames.contains(alias.group(1))) ||
        rawRefIn(rhs, chunk.pos) != null) {
      tainted.add(lhs);
    }
  }

  final sinkPattern = RegExp(
      r'(Text\(|SnackBar\(|showM360SnackBar\(|showUxSnack\(|showError\w*\(|_\w+\s*=|message:\s)');
  final violations = <String>[];

  for (final chunk in chunks) {
    final text = chunk.text;
    if (exempt(text)) continue;
    final isThrowException =
        RegExp(r'throw\s+\w*Exception\s*\(').hasMatch(text);
    final isInternalThrow =
        RegExp(r'throw\s+\w*(Error|StateError)\s*\(').hasMatch(text);
    if (isInternalThrow && !isThrowException) continue;

    final raw = rawRefIn(text, chunk.pos);
    final taintedUse = tainted.where((name) {
      final n = RegExp.escape(name);
      return RegExp('\\\$(?:$n(?![\\w.])|\\{$n\\})').hasMatch(text) ||
          RegExp('\\b$n\\.(message|toString\\(\\))').hasMatch(text) ||
          // Bare tainted variable passed to a sink.
          (sinkPattern.hasMatch(text) &&
              RegExp('[(,]\\s*$n\\s*[,)]').hasMatch(text));
    }).firstOrNull;

    if (raw == null && taintedUse == null) continue;

    final isSink = sinkPattern.hasMatch(text) || isThrowException;
    final isUiString = isUi &&
        (text.contains('return ') ||
            RegExp(r'(final|var)\s+\w+\s*=').hasMatch(text));
    if (!isSink && !isUiString) continue;
    // Internal diagnostic codes, mapped to Urdu before display.
    if (!isUi &&
        RegExp(r'(reasons:|failures\.add|ChannelDispatchResult\.failed)')
            .hasMatch(text)) {
      continue;
    }
    final snippet = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    violations.add('$path:${lineOf(chunk.pos)} '
        '[raw ${raw ?? taintedUse}] '
        '${snippet.length > 140 ? snippet.substring(0, 140) : snippet}');
  }
  return violations;
}

bool _isUiPath(String path) =>
    path.startsWith('lib/presentation/') ||
    path.startsWith('lib/core/widgets/') ||
    path.startsWith('lib/core/design/') ||
    path == 'lib/core/sync/conflict_review_screen.dart' ||
    path.startsWith('lib/core/update/');

void main() {
  group('guard matcher sensitivity (planted violations must match)', () {
    const planted = <String, String>{
      'pre-fix snackbar': "SnackBar(content: Text('حل ناکام: \$e'));",
      'pre-fix error field': '_error = e.toString();',
      'pre-fix message interpolation':
          r"setState(() => _status = 'ریسٹور ناکام: ${e.message}');",
      'exception embeds raw cause':
          "throw LicenseOperationException('لائسنس منسوخ نہیں ہو سکا: \$e');",
      'untyped e.message rendered':
          'try {} catch (e) { showM360SnackBar(context, e.message); }',
      'renamed catch variable':
          "try {} catch (failure) { _error = 'خرابی: \$failure'; }",
      'multi-line sink': '''
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'ناکام: \$e',
            ),
          ),
        );''',
      'indirection via local': '''
        try {} catch (e) {
          final msg = e.toString();
          _error = msg;
        }''',
      'indirection via alias': '''
        try {} catch (e) {
          final failure = e;
          showM360SnackBar(context, failure.message);
        }''',
      'indirection via interpolation': '''
        try {} catch (e) {
          final detail = 'تفصیل: \$e';
          Text(detail);
        }''',
    };
    planted.forEach((name, source) {
      test('flags: $name', () {
        expect(
          findRawErrorViolations('sample.dart', source, isUi: true),
          isNotEmpty,
          reason: source,
        );
      });
    });

    test('does not flag mapped/safe patterns', () {
      const safe = [
        'try {} on AppException catch (e) '
            '{ showM360SnackBar(context, e.message); }',
        'try {} on LicenseOperationException catch (e) '
            '{ _error = e.message; }',
        "_error = ErrorBoundary.handleErrorSimple(e, st, tag: 'x');",
        "SnackBar(content: Text('حل نہیں ہو سکا — \$message'));",
        "final msg = e.toString().toLowerCase(); if (msg.contains('permission')) showUrdu();",
        "AppLogger().warning('x failed', error: e);",
        "throw StateError('darja create failed: \$error');",
        "technicalDetails: 'PostgrestException message=\${e.message}';",
        'final message = _mapAuthError(e.message); Text(message);',
      ];
      for (final source in safe) {
        expect(
          findRawErrorViolations('sample.dart', source, isUi: true),
          isEmpty,
          reason: source,
        );
      }
    });
  });

  test('no raw error reaches the UI anywhere in lib/', () {
    final violations = <String>[];
    var scanned = 0;
    for (final entity
        in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final path = entity.path.replaceAll('\\', '/');
      if (!path.endsWith('.dart')) continue;
      scanned++;
      violations.addAll(findRawErrorViolations(
        path,
        entity.readAsStringSync(),
        isUi: _isUiPath(path),
      ));
    }
    // Guard against the scan silently covering nothing (wrong CWD).
    expect(scanned, greaterThan(300), reason: 'scan must cover all of lib/');
    expect(violations, isEmpty,
        reason: 'Route these through ErrorBoundary/AppException '
            'userMessage (Urdu) and log the raw error via AppLogger:\n'
            '${violations.join('\n')}');
  });
}

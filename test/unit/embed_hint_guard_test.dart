/// Phone-check regression (14 Dec 2026): Wave E migration 087 added
/// composite tenant FKs (fk_*_tenant) beside the legacy single-column
/// FKs. PostgREST then refuses UNHINTED embeds between those table
/// pairs as ambiguous (PGRST201) — fees register, timetable/homework/
/// daily-records class lists, parent children, teacher assignments
/// all errored on the live build while RLS/data were fine.
///
/// Every embed across a pair with two FKs must carry the legacy FK
/// hint (live-verified constraint names). Embeds whose pair has a
/// single FK (hostel/transport/canteen students, timetable staff,
/// installments) stay bare.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/models/daily_records.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';

void main() {
  group('ambiguous embeds carry FK hints', () {
    final libFiles = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
    String read(String path) => File(path).readAsStringSync();

    test('no bare darjas/classes embeds anywhere in lib', () {
      for (final f in libFiles) {
        final s = f.readAsStringSync();
        // Comments may quote the old shape; strip line comments.
        final code = s
            .split('\n')
            .where((l) => !l.trimLeft().startsWith('///'))
            .join('\n');
        expect(code.contains('darjas(name)'), isFalse,
            reason: '${f.path}: bare darjas embed is ambiguous live');
        expect(code.contains('classes(name'), isFalse,
            reason: '${f.path}: bare classes embed is ambiguous live');
      }
    });

    test('fee/finance students embeds are hinted', () {
      for (final path in [
        'lib/data/repositories/fee_repository.dart',
        'lib/data/repositories/finance_repository.dart',
      ]) {
        expect(read(path).contains('students(name'), isFalse,
            reason: '$path: bare students embed is ambiguous live');
      }
      expect(read('lib/data/repositories/fee_repository.dart'),
          contains('students!fees_student_id_fkey'));
      expect(read('lib/data/repositories/finance_repository.dart'),
          contains('students!invoices_student_id_fkey'));
      expect(read('lib/data/repositories/finance_repository.dart'),
          contains('students!payments_student_id_fkey'));
    });

    test('class-list darjas embeds hinted at all four sites', () {
      for (final path in [
        'lib/data/repositories/daily_records_repository.dart',
        'lib/data/repositories/homework_repository.dart',
        'lib/data/repositories/timetable_repository.dart',
        'lib/data/repositories/academic_calendar_repository.dart',
      ]) {
        expect(read(path), contains('darjas!classes_darja_id_fkey(name)'),
            reason: path);
      }
    });
  });

  group('live-shaped payloads parse', () {
    test('fee row with hinted-embed shape (no status column)', () {
      final fee = Fee.fromJson({
        'id': 'f1',
        'student_id': 's1',
        'month': '2026-12',
        'amount_due': 1500.0,
        'amount_paid': 500.0,
        'due_date': '2026-12-10',
        'paid_date': null,
        'tenant_id': 't1',
        'revision': 1,
        'server_version': 7,
        'deleted_at': null,
        'students': {
          'name': 'احمد',
          'roll_no': '12',
          'classes': {'name': 'درجہ اولیٰ'},
        },
      });
      expect(fee.studentName, 'احمد');
      expect(fee.studentClass, 'درجہ اولیٰ');
      expect(fee.amountDuePaisa, 150000);
    });

    test('record class with darjas embed', () {
      final c = RecordClass.fromJson({
        'id': 'c1',
        'name': 'الف',
        'darjas': {'name': 'درجہ اولیٰ'},
      });
      expect(c.darjaName, 'درجہ اولیٰ');
    });
  });

  group('attendance class scope resolution', () {
    test('unrestricted mark scope sees every class (owner)', () {
      expect(
        resolveAttendanceClassIds(
          assignedClassIds: const [],
          markScopeClassIds: null,
          viewScopeClassIds: const {},
        ),
        isNull,
      );
    });

    test('unrestricted view scope sees every class', () {
      expect(
        resolveAttendanceClassIds(
          assignedClassIds: const ['a'],
          markScopeClassIds: const {},
          viewScopeClassIds: null,
        ),
        isNull,
      );
    });

    test('teacher sees assignments union class-scoped grants', () {
      expect(
        resolveAttendanceClassIds(
          assignedClassIds: const ['a'],
          markScopeClassIds: const {'b'},
          viewScopeClassIds: const {},
        ),
        {'a', 'b'},
      );
    });

    test('fail-closed scopes keep assignment-only behaviour', () {
      expect(
        resolveAttendanceClassIds(
          assignedClassIds: const ['a'],
          markScopeClassIds: const {},
          viewScopeClassIds: const {},
        ),
        {'a'},
      );
      expect(
        resolveAttendanceClassIds(
          assignedClassIds: const [],
          markScopeClassIds: const {},
          viewScopeClassIds: const {},
        ),
        isEmpty,
      );
    });
  });

  group('full embed inventory vs live FK pairs (sweep 14 Dec 2026)', () {
    // Every (src -> dst) pair with TWO FKs live (pg_constraint,
    // verified 14 Dec 2026 after 087). An unhinted PostgREST embed
    // across any of these is PGRST201 on the phone. When a future
    // migration adds a composite FK, add the pair here in the same
    // change — this guard then forces hints at every embed site.
    const ambiguousPairs = <String>{
      'accounts>accounts',
      'announcements>profiles',
      'attendance>classes',
      'attendance>students',
      'book_issues>library_books',
      'classes>darjas',
      'darja_sections>darjas',
      'device_sessions>devices',
      'discounts>invoices',
      'discounts>students',
      'exams>classes',
      'expenses>accounts',
      'fee_items>fee_structures',
      'fee_structures>darjas',
      'fees>students',
      'income>accounts',
      'invoice_items>fee_items',
      'invoice_items>invoices',
      'invoices>fee_structures',
      'invoices>invoices',
      'invoices>students',
      'payment_allocations>invoices',
      'payment_allocations>payments',
      'payments>accounts',
      'payments>fees',
      'payments>invoices',
      'payments>students',
      'refunds>payments',
      'refunds>students',
      'results>exams',
      'results>students',
      'scholarships>students',
      'student_guardians>students',
      'students>classes',
      'students>darjas',
      'teacher_class_assignments>classes',
      'transactions>accounts',
    };
    // Reverse embeds (parent embedding children) across a pair with
    // two FKs are ambiguous too.
    bool isAmbiguous(String src, String dst) =>
        ambiguousPairs.contains('$src>$dst') ||
        ambiguousPairs.contains('$dst>$src');

    test('every embed in lib is hinted when its pair is ambiguous', () {
      final embedRe = RegExp(r'([a-z_]+)(![a-z_]+)?\s*\(');
      final fromRe = RegExp(r"\.from\('([a-z_]+)'\)");
      final violations = <String>[];
      for (final f in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        final code = f
            .readAsStringSync()
            .split('\n')
            .where((l) => !l.trimLeft().startsWith('///'))
            .join('\n');
        // Only inspect string literals that look like select lists:
        // contain an embed and no spaces-only prose markers.
        for (final lit in RegExp(r"'([^']*)'").allMatches(code)) {
          final s = lit.group(1)!;
          if (!s.contains('(')) continue;
          // Select lists are comma/asterisk shaped; skip prose/SQL.
          if (s.contains(' ') && !RegExp(r'^[a-z_, *!()]+$').hasMatch(s)) {
            continue;
          }
          final embeds = embedRe.allMatches(s).toList();
          if (embeds.isEmpty) continue;
          // Source table: nearest .from('x') before this literal,
          // else the const-select owners below.
          final before = code.substring(
              lit.start > 1500 ? lit.start - 1500 : 0, lit.start);
          final froms = fromRe.allMatches(before).toList();
          String? src = froms.isEmpty ? null : froms.last.group(1);
          src ??= f.path.endsWith('fee_repository.dart')
              ? 'fees'
              : f.path.endsWith('finance_repository.dart')
                  ? 'invoices'
                  : null;
          if (src == null) continue;
          // Walk embeds with a nesting stack: nested embed's src is
          // its parent embed target.
          // Nesting stack: stack[d] is the table whose embed list
          // is open at depth d (stack[0] = source table).
          final stack = <String>[src];
          for (final e in embeds) {
            // Depth of this embed = parens open before it, where
            // each embed's own '(' counts for its children.
            final opensBefore = '('.allMatches(s.substring(0, e.start)).length;
            final closesBefore = ')'.allMatches(s.substring(0, e.start)).length;
            final depth = opensBefore - closesBefore;
            if (depth < 0) continue; // concat fragment tail
            while (stack.length > depth + 1) {
              stack.removeLast();
            }
            while (stack.length < depth + 1) {
              stack.add(src);
            }
            final dst = e.group(1)!;
            final hint = e.group(2);
            final parent = stack[depth];
            if (hint == null && isAmbiguous(parent, dst)) {
              violations.add('${f.path}: unhinted embed $parent>$dst in "$s"');
            }
            if (stack.length == depth + 1) {
              stack.add(dst);
            } else {
              stack[depth + 1] = dst;
            }
          }
        }
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });
  });
}

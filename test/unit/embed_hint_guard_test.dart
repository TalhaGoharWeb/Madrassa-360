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
}

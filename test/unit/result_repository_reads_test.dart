/// Result-repository READ-path unit tests (REG-P3-058).
///
/// Implementation file under test:
///   lib/data/repositories/result_repository.dart
///     (LocalResultRepository against a REAL in-memory Drift database)
///
/// What is real here (the read paths the existing suite never covered):
///   * getExams — returns all non-deleted exams, newest exam_date first.
///   * getExamById — returns the exam, null when missing.
///   * getExamsWithoutResults — exams with no results rows only.
///   * deleteExam — soft-deletes locally (getExams/getExamById stop
///     returning it) and enqueues a sync_queue `delete` op.
///
/// Upsert validation, publish/lock and draft hiding are covered by
/// test/unit/result_repository_test.dart; this file only adds the reads.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/data/repositories/result_repository.dart';

adb.AppDatabase _openTestDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

LocalResultRepository _repo(adb.AppDatabase db) =>
    LocalResultRepository(db, null);

const _tenant = 't1';

Exam _exam({String id = 'e1', String date = '2026-09-01'}) => Exam(
      id: id,
      tenantId: _tenant,
      name: 'امتحان $id',
      examDate: date,
      totalMarks: 100,
    );

Future<List<Map<String, dynamic>>> _queueRows(
  adb.AppDatabase db,
  String entityId,
) async {
  final rows = await db.customSelect(
    'SELECT operation, payload_json FROM sync_queue WHERE entity_id = ?',
    variables: [Variable.withString(entityId)],
  ).get();
  return [
    for (final r in rows)
      {
        'operation': r.data['operation'],
        'payload': jsonDecode(r.data['payload_json'] as String)
            as Map<String, dynamic>,
      },
  ];
}

void main() {
  group('getExams (REG-P3-058)', () {
    test('returns all exams, newest exam_date first', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      await repo.createExam(_exam(id: 'e-old', date: '2026-01-01'),
          tenantId: _tenant);
      await repo.createExam(_exam(id: 'e-new', date: '2026-09-01'),
          tenantId: _tenant);
      await repo.createExam(_exam(id: 'e-mid', date: '2026-05-01'),
          tenantId: _tenant);

      final exams = await repo.getExams(tenantId: _tenant);
      expect(exams.map((e) => e.id).toList(), ['e-new', 'e-mid', 'e-old']);
    });

    test('empty tenant has no exams', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      expect(await repo.getExams(tenantId: _tenant), isEmpty);
    });

    test('exams of another tenant never leak in', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(id: 'e1'), tenantId: _tenant);
      expect(await repo.getExams(tenantId: 'other-tenant'), isEmpty);
    });
  });

  group('getExamById (REG-P3-058)', () {
    test('returns the exam when present', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);

      final found = await repo.getExamById('e1', tenantId: _tenant);
      expect(found, isNotNull);
      expect(found!.name, 'امتحان e1');
      expect(found.status, ExamStatus.draft);
    });

    test('returns null for a missing exam', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      expect(await repo.getExamById('nope', tenantId: _tenant), isNull);
    });
  });

  group('getExamsWithoutResults (REG-P3-058)', () {
    test('excludes exams that have any results row', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      await repo.createExam(_exam(id: 'e-with'), tenantId: _tenant);
      await repo.createExam(_exam(id: 'e-without'), tenantId: _tenant);
      await repo.upsertResult(
        SubjectResult(
          id: 'r1',
          tenantId: _tenant,
          examId: 'e-with',
          studentId: 's1',
          subject: 'قرآن',
          marksObtained: 80,
          totalMarks: 100,
        ),
        tenantId: _tenant,
      );

      final bare = await repo.getExamsWithoutResults(tenantId: _tenant);
      expect(bare.map((e) => e.id).toList(), ['e-without']);
    });
  });

  group('deleteExam (REG-P3-058)', () {
    test('soft-deletes locally and enqueues a delete op', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      await repo.createExam(_exam(), tenantId: _tenant);
      await repo.deleteExam('e1', tenantId: _tenant);

      expect(await repo.getExams(tenantId: _tenant), isEmpty);
      expect(await repo.getExamById('e1', tenantId: _tenant), isNull);

      final queue = await _queueRows(db, 'e1');
      expect(queue.map((r) => r['operation']), ['create', 'delete']);
      expect(
        (queue.last['payload'] as Map<String, dynamic>)['id'],
        'e1',
      );
    });
  });
}

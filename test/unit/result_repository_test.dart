// Result-repository unit tests (REG-P2-023, REG-P2-030).
//
// Implementation file under test:
//   lib/data/repositories/result_repository.dart
//     (LocalResultRepository against a REAL in-memory Drift database)
//
// What is real here:
//   * upsertResult validation — marks above max, negative marks,
//     NaN/Infinity, and non-positive totals are REJECTED (ArgumentError)
//     and no row is written; boundary marks (0 and exactly max) save.
//   * createExam always creates a draft, whatever status the caller passes.
//   * publishExam / lockExam state machine: draft → published → locked,
//     with StateError on any other transition or on a missing exam.
//   * getExamResults / getStudentSubjectResults hide draft results and
//     show them once published; includeUnpublished: true is the wizard's
//     draft-read path.
//   * A locked exam refuses upsertResult; a published (not yet locked)
//     exam still accepts corrections.
//   * publishExam enqueues a sync_queue 'update' whose payload carries
//     status=published, so sync_apply writes it to the server column.
//
// What is NOT covered here (needs a live database):
//   * the server trigger (058) re-checking the transition + the
//     results.publish permission, the locked-exam results trigger, the
//     strengthened marks CHECK, and the publish-aware RLS policy —
//     those are asserted by test/db/10_exam_publish_guards.sql.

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

Exam _exam({String id = 'e1', ExamStatus status = ExamStatus.draft}) => Exam(
      id: id,
      tenantId: _tenant,
      name: 'سہ ماہی امتحان',
      examDate: '2026-09-01',
      totalMarks: 100,
      status: status,
    );

SubjectResult _result({
  String id = 'r1',
  double obtained = 80,
  double total = 100,
}) =>
    SubjectResult(
      id: id,
      tenantId: _tenant,
      examId: 'e1',
      studentId: 's1',
      subject: 'Quran',
      marksObtained: obtained,
      totalMarks: total,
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
  group('upsertResult validation (REG-P2-023)', () {
    test('rejects marks above max — not clamped, nothing written', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);

      expect(
        () => repo.upsertResult(_result(obtained: 101), tenantId: _tenant),
        throwsArgumentError,
      );
      expect(
        () => repo.upsertResult(_result(obtained: 100.01), tenantId: _tenant),
        throwsArgumentError,
      );
      // Nothing was written: not even a draft-visible row, no queue op.
      final rows = await repo.getStudentSubjectResults(
        studentId: 's1',
        examId: 'e1',
        tenantId: _tenant,
        includeUnpublished: true,
      );
      expect(rows, isEmpty);
      expect(await _queueRows(db, 'r1'), isEmpty);
    });

    test('rejects negative, NaN, infinite marks and bad totals', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);

      for (final bad in [
        _result(obtained: -1),
        _result(obtained: double.nan),
        _result(obtained: double.infinity),
        _result(obtained: 0, total: 0),
        _result(obtained: 0, total: -50),
        _result(obtained: double.nan, total: double.nan),
      ]) {
        expect(
          () => repo.upsertResult(bad, tenantId: _tenant),
          throwsArgumentError,
        );
      }
      final rows = await repo.getStudentSubjectResults(
        studentId: 's1',
        examId: 'e1',
        tenantId: _tenant,
        includeUnpublished: true,
      );
      expect(rows, isEmpty);
    });

    test('accepts boundary marks: 0 and exactly max', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);

      await repo.upsertResult(_result(id: 'r-zero', obtained: 0),
          tenantId: _tenant);
      await repo.upsertResult(_result(id: 'r-max', obtained: 100),
          tenantId: _tenant);
      final rows = await repo.getStudentSubjectResults(
        studentId: 's1',
        examId: 'e1',
        tenantId: _tenant,
        includeUnpublished: true,
      );
      final obtained = rows.map((r) => r.marksObtained).toList()..sort();
      expect(obtained, [0, 100]);
    });
  });

  group('createExam (REG-P2-030)', () {
    test('always creates a draft, even when passed published/locked', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      final created = await repo.createExam(
        _exam(status: ExamStatus.published),
        tenantId: _tenant,
      );
      expect(created.status, ExamStatus.draft);
      final stored = await repo.getExamById('e1', tenantId: _tenant);
      expect(stored?.status, ExamStatus.draft);
    });

    test('rejects a non-positive total', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      expect(
        () => repo.createExam(
          Exam(
            id: 'e-bad',
            tenantId: _tenant,
            name: 'Bad',
            examDate: '2026-09-01',
            totalMarks: 0,
          ),
          tenantId: _tenant,
        ),
        throwsArgumentError,
      );
      expect(await repo.getExamById('e-bad', tenantId: _tenant), isNull);
    });
  });

  group('publish / lock state machine (REG-P2-030)', () {
    test('draft → published → locked, with the status synced', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);

      final published = await repo.publishExam('e1', tenantId: _tenant);
      expect(published.status, ExamStatus.published);
      expect((await repo.getExamById('e1', tenantId: _tenant))?.status,
          ExamStatus.published);

      // The publish enqueues an 'update' carrying the new status, so
      // sync_apply writes it to the server exams.status column.
      final queue = await _queueRows(db, 'e1');
      final updates = queue.where((q) => q['operation'] == 'update').toList();
      expect(updates, hasLength(1));
      expect(
        (updates.single['payload'] as Map<String, dynamic>)['status'],
        'published',
      );

      final locked = await repo.lockExam('e1', tenantId: _tenant);
      expect(locked.status, ExamStatus.locked);
      expect((await repo.getExamById('e1', tenantId: _tenant))?.status,
          ExamStatus.locked);
    });

    test('illegal transitions throw StateError and change nothing', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);

      // draft → locked skips publish.
      expect(() => repo.lockExam('e1', tenantId: _tenant), throwsStateError);
      expect((await repo.getExamById('e1', tenantId: _tenant))?.status,
          ExamStatus.draft);

      await repo.publishExam('e1', tenantId: _tenant);
      // published → published (no re-publish).
      expect(() => repo.publishExam('e1', tenantId: _tenant), throwsStateError);

      await repo.lockExam('e1', tenantId: _tenant);
      // locked is terminal.
      expect(() => repo.publishExam('e1', tenantId: _tenant), throwsStateError);
      expect(() => repo.lockExam('e1', tenantId: _tenant), throwsStateError);
      expect((await repo.getExamById('e1', tenantId: _tenant))?.status,
          ExamStatus.locked);
    });

    test('publishing or locking a missing exam throws', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      expect(
          () => repo.publishExam('nope', tenantId: _tenant), throwsStateError);
      expect(() => repo.lockExam('nope', tenantId: _tenant), throwsStateError);
    });
  });

  group('draft results are hidden until published (REG-P2-030)', () {
    test('getExamResults returns [] for a draft, rows once published',
        () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);
      await repo.upsertResult(_result(), tenantId: _tenant);

      expect(
        await repo.getExamResults('e1', tenantId: _tenant),
        isEmpty,
      );
      // The wizard's draft-read path still sees the entered marks.
      final draft = await repo.getExamResults('e1',
          tenantId: _tenant, includeUnpublished: true);
      expect(draft, hasLength(1));
      expect(draft.single.subjects.single.marksObtained, 80);

      await repo.publishExam('e1', tenantId: _tenant);
      final published = await repo.getExamResults('e1', tenantId: _tenant);
      expect(published, hasLength(1));
      expect(published.single.subjects.single.marksObtained, 80);
    });

    test('getStudentSubjectResults follows the same rule', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);
      await repo.upsertResult(_result(), tenantId: _tenant);

      expect(
        await repo.getStudentSubjectResults(
          studentId: 's1',
          examId: 'e1',
          tenantId: _tenant,
        ),
        isEmpty,
      );
      expect(
        await repo.getStudentSubjectResults(
          studentId: 's1',
          examId: 'e1',
          tenantId: _tenant,
          includeUnpublished: true,
        ),
        hasLength(1),
      );
    });

    test('results for a missing/deleted exam read as []', () async {
      final db = _openTestDb();
      final repo = _repo(db);
      expect(
        await repo.getExamResults('ghost', tenantId: _tenant),
        isEmpty,
      );
      expect(
        await repo.getStudentSubjectResults(
          studentId: 's1',
          examId: 'ghost',
          tenantId: _tenant,
        ),
        isEmpty,
      );
    });
  });

  group('locked exams refuse mark changes (REG-P2-030)', () {
    test('upsertResult throws on a locked exam; published still allows edits',
        () async {
      final db = _openTestDb();
      final repo = _repo(db);
      await repo.createExam(_exam(), tenantId: _tenant);
      await repo.upsertResult(_result(), tenantId: _tenant);

      await repo.publishExam('e1', tenantId: _tenant);
      // Corrections stay possible until the lock step.
      await repo.upsertResult(_result(obtained: 85), tenantId: _tenant);
      final corrected = await repo.getStudentSubjectResults(
        studentId: 's1',
        examId: 'e1',
        tenantId: _tenant,
      );
      expect(corrected.single.marksObtained, 85);

      await repo.lockExam('e1', tenantId: _tenant);
      expect(
        () => repo.upsertResult(_result(obtained: 90), tenantId: _tenant),
        throwsStateError,
      );
      final frozen = await repo.getStudentSubjectResults(
        studentId: 's1',
        examId: 'e1',
        tenantId: _tenant,
      );
      expect(frozen.single.marksObtained, 85);
    });
  });
}

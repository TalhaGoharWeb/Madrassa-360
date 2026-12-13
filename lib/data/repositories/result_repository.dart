/// نتائج ریپوزیٹری
/// Result Repository — LOCAL-FIRST (Phase 5 offline-first sync).
///
/// Reads come from the local Drift envelope tables (`exams`, `results` ⨝
/// `students`); writes go to Drift + a `sync_queue` row in the SAME
/// transaction, then opportunistically trigger [SyncEngine.syncNow].
/// Direct Supabase writes are FORBIDDEN in this repository — the sync engine
/// is the only writer to the server (via the `sync_apply` RPC).
///
/// Local schema (sibling contract, `016_create_core_schema.sql`):
/// `exams(id, tenant_id, name, class_id, revision, server_revision,
/// updated_at, deleted_at, data)` and `results(id, tenant_id, exam_id,
/// student_id, marks, revision, server_revision, updated_at, deleted_at,
/// data)`. `exam_date`/`total_marks`/`subject`/`status` live ONLY in
/// `data`/payloads (and on the server) — the `data` JSON is authoritative.
///
/// Remote reads kept: NONE.
///
/// Marks validation (REG-P2-023): [upsertResult] rejects — never
/// clamps, never drops — any mark outside `0 ≤ obtained ≤ total`
/// (or a non-finite / non-positive total). The server enforces the
/// same rule with `chk_results_marks_sane` (042, strengthened by 058
/// to also reject NULL marks), so a bad row can never land through
/// any path; the client check fails fast with a clear error instead
/// of queueing a row the server will refuse.
///
/// Publish state (REG-P2-030): [Exam.status] is `draft → published →
/// locked` (migration 058). [getExamResults] / [getStudentSubjectResults]
/// hide a draft exam's results unless [includeUnpublished] is true —
/// the wizard's entry/review steps are the only draft readers. A
/// locked exam refuses [upsertResult]; the server enforces both rules
/// too (status-transition trigger + locked-exam results trigger, 058).
///
/// Public method signatures are IDENTICAL to the previous Supabase
/// implementation, except for the additive [includeUnpublished] flag
/// and the new [publishExam]/[lockExam] transitions.

import 'dart:async';

import 'package:drift/drift.dart';

import '../../data/local/app_database.dart' hide SyncQueue;
import '../../core/sync/sync_engine.dart';
import '../models/result.dart';

// ─────────────────────────────────────────────
// Interface (unchanged)
// ─────────────────────────────────────────────

abstract class IResultRepository {
  Future<List<Exam>> getExams({required String tenantId});
  Future<Exam?> getExamById(String id, {required String tenantId});

  /// Results for an exam, visible to viewers only once the exam is
  /// `published`/`locked`. Draft exams return `[]` unless
  /// [includeUnpublished] is true (exam wizard entry/review only).
  /// An exam whose header cannot be read (deleted / never synced)
  /// also returns `[]` — fail closed, never show unreviewed marks.
  Future<List<StudentResult>> getExamResults(String examId,
      {required String tenantId, bool includeUnpublished = false});

  /// Exams that have zero (non-deleted) result rows — single query.
  /// Powers the "نتائج باقی" dashboard alert without one query per exam.
  Future<List<Exam>> getExamsWithoutResults({required String tenantId});

  /// Every visible result across ALL exams — ONE query (PERF-H4).
  /// Replaces the old per-exam fan-out (`getExams` + one
  /// [getExamResults] per exam, each re-reading its exam header).
  /// Same publish gate as [getExamResults]: draft (or status-less)
  /// exams contribute nothing. Ordered newest exam first, then
  /// student, matching the old fan-out's order.
  Future<List<StudentResult>> getAllResults({required String tenantId});

  /// One student's subject results for an exam. Same publish rule as
  /// [getExamResults]: draft exams return `[]` unless
  /// [includeUnpublished] is true.
  Future<List<SubjectResult>> getStudentSubjectResults({
    required String studentId,
    required String examId,
    required String tenantId,
    bool includeUnpublished = false,
  });
  Future<SubjectResult> upsertResult(SubjectResult result,
      {required String tenantId});

  /// Creates a new exam header row (used by the step-by-step exam wizard).
  /// Local-first: writes the envelope + sync_queue row in one transaction.
  /// Always creates the exam as `draft`, whatever status the [Exam]
  /// carries — publish is a separate, permission-checked transition.
  Future<Exam> createExam(Exam exam, {required String tenantId});

  /// Publishes a draft exam (`draft → published`). Results become
  /// visible to viewers. Throws [StateError] unless the exam is
  /// currently `draft`. The server trigger enforces the same
  /// transition and requires `results.publish` for the change.
  Future<Exam> publishExam(String examId, {required String tenantId});

  /// Locks a published exam (`published → locked`). After locking,
  /// marks cannot change anywhere (repository + server trigger).
  /// Throws [StateError] unless the exam is currently `published`.
  Future<Exam> lockExam(String examId, {required String tenantId});

  /// Soft-deletes an exam header row (teacher results screen).
  /// Local-first: sets `deleted_at` + sync_queue row in one transaction,
  /// then triggers the sync engine. Mirrors [createExam]/[upsertResult].
  Future<void> deleteExam(String examId, {required String tenantId});
}

// ─────────────────────────────────────────────
// Local-first implementation
// ─────────────────────────────────────────────

class LocalResultRepository implements IResultRepository {
  LocalResultRepository(this._db, this._engine);

  final AppDatabase _db;

  /// Null when logged out / no active tenant — writes still enqueue
  /// locally and sync later; the opportunistic trigger is skipped.
  final SyncEngine? _engine;

  // ── Queries (local) ─────────────────────────────────────────

  @override
  Future<List<Exam>> getExams({required String tenantId}) async {
    // `exam_date` is not an indexed column — sort inside the data JSON.
    final rows = await LocalRows.query(
      _db,
      'SELECT data FROM exams WHERE tenant_id = ? AND deleted_at IS NULL '
      "ORDER BY json_extract(data, '\$.exam_date') DESC",
      [Variable.withString(tenantId)],
    );
    return rows
        .map((r) =>
            Exam.fromJson((r['_data'] as Map<String, dynamic>?) ?? const {}))
        .toList();
  }

  @override
  Future<Exam?> getExamById(String id, {required String tenantId}) async {
    final row = await LocalRows.byId(_db, 'exams', tenantId, id);
    if (row == null) return null;
    return Exam.fromJson((row['_data'] as Map<String, dynamic>?) ?? const {});
  }

  @override
  Future<List<Exam>> getExamsWithoutResults({required String tenantId}) async {
    // Single NOT EXISTS query — replaces one getExamResults() per exam.
    // `exam_date` is not an indexed column — sort inside the data JSON,
    // mirroring getExams().
    final rows = await LocalRows.query(
      _db,
      'SELECT e.data AS data FROM exams e '
      'WHERE e.tenant_id = ? AND e.deleted_at IS NULL '
      'AND NOT EXISTS (SELECT 1 FROM results r '
      'WHERE r.tenant_id = e.tenant_id AND r.exam_id = e.id '
      'AND r.deleted_at IS NULL) '
      "ORDER BY json_extract(e.data, '\$.exam_date') DESC",
      [Variable.withString(tenantId)],
    );
    return rows
        .map((r) =>
            Exam.fromJson((r['_data'] as Map<String, dynamic>?) ?? const {}))
        .toList();
  }

  @override
  Future<List<StudentResult>> getExamResults(String examId,
      {required String tenantId, bool includeUnpublished = false}) async {
    final exam = await getExamById(examId, tenantId: tenantId);
    // Publish gate (REG-P2-030): a draft exam's results are not
    // readable through the viewer path. Only the wizard's entry/review
    // steps pass includeUnpublished: true. A missing header (deleted
    // or never synced) fails closed the same way.
    if (!includeUnpublished &&
        (exam == null || exam.status == ExamStatus.draft)) {
      return <StudentResult>[];
    }
    // Names come from the indexed envelope columns (fast); the marks
    // themselves from each result's data JSON.
    final rows = await LocalRows.query(
      _db,
      'SELECT r.data AS data, s.name AS student_name, c.name AS class_name '
      'FROM results r '
      'LEFT JOIN students s ON s.id = r.student_id '
      'AND s.tenant_id = r.tenant_id AND s.deleted_at IS NULL '
      'LEFT JOIN classes c ON c.id = s.class_id '
      'AND c.tenant_id = s.tenant_id AND c.deleted_at IS NULL '
      'WHERE r.tenant_id = ? AND r.exam_id = ? '
      'AND r.deleted_at IS NULL '
      'ORDER BY r.student_id',
      [Variable.withString(tenantId), Variable.withString(examId)],
    );

    final Map<String, List<Map<String, dynamic>>> grouped = {};
    for (final row in rows) {
      final payload = (row['_data'] as Map<String, dynamic>?) ?? const {};
      final sid = (payload['student_id'] ?? '') as String;
      grouped.putIfAbsent(sid, () => []).add({
        ...payload,
        'student_name': row['student_name'],
        'class_name': row['class_name'],
      });
    }

    return grouped.entries.map((entry) {
      final rows = entry.value;
      final first = rows.first;
      return StudentResult(
        examId: examId,
        examName: exam?.name ?? '',
        examDate: exam?.examDate ?? '',
        studentId: entry.key,
        studentName: (first['student_name'] ?? '') as String,
        className: (first['class_name'] ?? '') as String,
        subjects: rows.map((r) => SubjectResult.fromJson(r)).toList(),
      );
    }).toList();
  }

  @override
  Future<List<StudentResult>> getAllResults({required String tenantId}) async {
    // PERF-H4: one join for every exam instead of 1 + N queries.
    // The status predicate mirrors the getExamResults publish gate
    // exactly: only published/locked exams are visible; a missing
    // status parses as draft (ExamStatus.fromValue) and stays hidden.
    final rows = await LocalRows.query(
      _db,
      'SELECT r.data AS data, r.exam_id AS exam_id, '
      "json_extract(e.data, '\$.name') AS exam_name, "
      "json_extract(e.data, '\$.exam_date') AS exam_date, "
      's.name AS student_name, c.name AS class_name '
      'FROM results r '
      'JOIN exams e ON e.id = r.exam_id AND e.tenant_id = r.tenant_id '
      'AND e.deleted_at IS NULL '
      "AND json_extract(e.data, '\$.status') IN ('published', 'locked') "
      'LEFT JOIN students s ON s.id = r.student_id '
      'AND s.tenant_id = r.tenant_id AND s.deleted_at IS NULL '
      'LEFT JOIN classes c ON c.id = s.class_id '
      'AND c.tenant_id = s.tenant_id AND c.deleted_at IS NULL '
      'WHERE r.tenant_id = ? AND r.deleted_at IS NULL '
      "ORDER BY json_extract(e.data, '\$.exam_date') DESC, "
      'r.exam_id, r.student_id',
      [Variable.withString(tenantId)],
    );

    // Group by (exam, student), preserving query order — the same
    // shape/order the old per-exam fan-out produced.
    final grouped = <String, List<Map<String, dynamic>>>{};
    final meta = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final payload = (row['_data'] as Map<String, dynamic>?) ?? const {};
      final examId = (row['exam_id'] ?? '') as String;
      final sid = (payload['student_id'] ?? '') as String;
      final key = '$examId|$sid';
      grouped.putIfAbsent(key, () => []).add({
        ...payload,
        'student_name': row['student_name'],
        'class_name': row['class_name'],
      });
      meta.putIfAbsent(
          key,
          () => {
                'exam_id': examId,
                'exam_name': row['exam_name'],
                'exam_date': row['exam_date'],
                'student_id': sid,
              });
    }

    return grouped.entries.map((entry) {
      final subjectRows = entry.value;
      final first = subjectRows.first;
      final m = meta[entry.key]!;
      return StudentResult(
        examId: m['exam_id'] as String,
        examName: (m['exam_name'] ?? '') as String,
        examDate: (m['exam_date'] ?? '') as String,
        studentId: m['student_id'] as String,
        studentName: (first['student_name'] ?? '') as String,
        className: (first['class_name'] ?? '') as String,
        subjects: subjectRows.map((r) => SubjectResult.fromJson(r)).toList(),
      );
    }).toList();
  }

  @override
  Future<List<SubjectResult>> getStudentSubjectResults({
    required String studentId,
    required String examId,
    required String tenantId,
    bool includeUnpublished = false,
  }) async {
    // Publish gate (REG-P2-030) — see getExamResults.
    if (!includeUnpublished) {
      final exam = await getExamById(examId, tenantId: tenantId);
      if (exam == null || exam.status == ExamStatus.draft) {
        return <SubjectResult>[];
      }
    }
    final rows = await LocalRows.query(
      _db,
      'SELECT data FROM results WHERE tenant_id = ? AND student_id = ? '
      'AND exam_id = ? AND deleted_at IS NULL',
      [
        Variable.withString(tenantId),
        Variable.withString(studentId),
        Variable.withString(examId),
      ],
    );
    return rows
        .map((r) => SubjectResult.fromJson(
            (r['_data'] as Map<String, dynamic>?) ?? const {}))
        .toList();
  }

  // ── Writes (local + queue, same transaction) ─────────────────

  /// Marks rule (REG-P2-023): `0 ≤ obtained ≤ total`, both finite,
  /// `total > 0`. Throws [ArgumentError] — never clamps, never drops.
  /// Mirrors the server CHECK `chk_results_marks_sane` (042/058);
  /// the client check fails fast instead of queueing a row the
  /// server will refuse at sync time.
  static void _validateResult(SubjectResult result) {
    if (!result.marksObtained.isFinite || !result.totalMarks.isFinite) {
      throw ArgumentError('Marks must be finite numbers');
    }
    if (result.totalMarks <= 0) {
      throw ArgumentError('totalMarks must be > 0');
    }
    if (result.marksObtained < 0 || result.marksObtained > result.totalMarks) {
      throw ArgumentError(
        'marksObtained must be between 0 and totalMarks '
        '(${result.marksObtained} of ${result.totalMarks})',
      );
    }
  }

  @override
  Future<SubjectResult> upsertResult(SubjectResult result,
      {required String tenantId}) async {
    _validateResult(result);
    // Lock gate (REG-P2-030): a locked exam's marks are frozen. A
    // missing local header (exam never synced to this device) cannot
    // be checked here — the server trigger is the backstop there.
    final exam = await getExamById(result.examId, tenantId: tenantId);
    if (exam != null && exam.status == ExamStatus.locked) {
      throw StateError('Exam ${result.examId} is locked; marks cannot change');
    }
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final exists =
        await SyncQueue.rowExists(_db, 'results', tenantId, result.id);
    final baseRev = exists
        ? await SyncQueue.currentRevision(_db, 'results', tenantId, result.id)
        : 0;

    // Server-shaped payload kept in the envelope's data JSON and queued.
    final data = {
      ...result.toJson(),
      'id': result.id,
      'tenant_id': tenantId,
    };

    await _db.transaction(() async {
      await SyncEngine.writeLocalRow(
        _db,
        table: 'results',
        id: result.id,
        tenantId: tenantId,
        indexed: {
          'exam_id': result.examId,
          'student_id': result.studentId,
          'marks': result.marksObtained,
        },
        data: data,
      );

      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: 'results',
        entityId: result.id,
        operation: exists ? 'update' : 'create',
        payload: {...data, 'updated_at': nowIso},
        baseRevision: baseRev,
      );
    });

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
    return result;
  }

  // ── Exam creation (exam wizard, Phase 7b) ──────────────────────────

  @override
  Future<Exam> createExam(Exam exam, {required String tenantId}) async {
    if (exam.totalMarks <= 0) {
      throw ArgumentError('Exam totalMarks must be > 0');
    }
    // New exams are always draft — publish is a separate,
    // permission-checked transition (REG-P2-030). The server trigger
    // rejects any other initial status, so the local row must agree.
    final draftExam = exam.copyWith(status: ExamStatus.draft);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    // Server-shaped payload kept in the envelope's data JSON and queued.
    // exam_date / total_marks / status live in data (and on the server);
    // the envelope's indexed columns are name + class_id (see file header).
    final data = {
      ...draftExam.toJson(),
      'id': draftExam.id,
      'tenant_id': tenantId,
    };

    await _db.transaction(() async {
      await SyncEngine.writeLocalRow(
        _db,
        table: 'exams',
        id: draftExam.id,
        tenantId: tenantId,
        indexed: {
          'name': draftExam.name,
          'class_id': draftExam.classId,
        },
        data: data,
      );

      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: 'exams',
        entityId: draftExam.id,
        operation: 'create',
        payload: {...data, 'updated_at': nowIso},
        baseRevision: 0,
      );
    });

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
    return draftExam;
  }

  // ── Publish / lock transitions (REG-P2-030) ────────────────────

  @override
  Future<Exam> publishExam(String examId, {required String tenantId}) async {
    final exam = await getExamById(examId, tenantId: tenantId);
    if (exam == null) throw StateError('Exam not found: $examId');
    if (exam.status != ExamStatus.draft) {
      throw StateError(
        'Only a draft exam can be published (current: ${exam.status.value})',
      );
    }
    return _transitionExamStatus(exam, ExamStatus.published,
        tenantId: tenantId);
  }

  @override
  Future<Exam> lockExam(String examId, {required String tenantId}) async {
    final exam = await getExamById(examId, tenantId: tenantId);
    if (exam == null) throw StateError('Exam not found: $examId');
    if (exam.status != ExamStatus.published) {
      throw StateError(
        'Only a published exam can be locked (current: ${exam.status.value})',
      );
    }
    return _transitionExamStatus(exam, ExamStatus.locked, tenantId: tenantId);
  }

  /// Status transition: merge the new status into the existing local
  /// row's data JSON and enqueue the update, so `sync_apply` writes
  /// it to the server `exams.status` column (generic payload columns,
  /// 016). The server trigger re-checks the transition and the
  /// `results.publish` permission on every path.
  Future<Exam> _transitionExamStatus(
    Exam exam,
    ExamStatus to, {
    required String tenantId,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existing = await LocalRows.byId(_db, 'exams', tenantId, exam.id);
    final previous = (existing?['_data'] as Map<String, dynamic>?) ?? const {};
    final row = <String, dynamic>{
      ...previous,
      ...exam.toJson(),
      'id': exam.id,
      'tenant_id': tenantId,
      'status': to.value,
    };
    final baseRev =
        await SyncQueue.currentRevision(_db, 'exams', tenantId, exam.id);

    await _db.transaction(() async {
      await SyncEngine.writeLocalRow(
        _db,
        table: 'exams',
        id: exam.id,
        tenantId: tenantId,
        indexed: {
          'name': exam.name,
          'class_id': exam.classId,
        },
        data: row,
      );

      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: 'exams',
        entityId: exam.id,
        operation: 'update',
        payload: {...row, 'updated_at': nowIso},
        baseRevision: baseRev,
      );
    });

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
    return Exam.fromJson(row);
  }

  // ── Exam deletion (teacher results screen) ─────────────────────────

  @override
  Future<void> deleteExam(String examId, {required String tenantId}) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final baseRev =
        await SyncQueue.currentRevision(_db, 'exams', tenantId, examId);

    await _db.transaction(() async {
      // Soft delete locally: sets deleted_at (epoch millis), refreshes
      // updated_at and bumps revision. The envelope's data JSON needs no
      // patch — Exam carries no is_active flag; deleted_at IS NULL is the
      // only read filter (see getExams).
      await SyncEngine.softDeleteLocalRow(
        _db,
        table: 'exams',
        id: examId,
        tenantId: tenantId,
      );

      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: 'exams',
        entityId: examId,
        operation: 'delete',
        payload: {'id': examId, 'tenant_id': tenantId, 'updated_at': nowIso},
        baseRevision: baseRev,
      );
    });

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
  }
}

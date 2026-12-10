/// طلباء ریپوزیٹری
/// Student Repository — LOCAL-FIRST (Phase 5 offline-first sync).
///
/// Reads come from the local Drift envelope tables (`students` with
/// `classes`/`darjas` name joins); writes go to Drift + a `sync_queue` row
/// in the SAME transaction, then opportunistically trigger
/// [SyncEngine.syncNow]. Direct Supabase writes are FORBIDDEN in this
/// repository — the sync engine is the only writer to the server (via the
/// `sync_apply` RPC).
///
/// Local schema (sibling contract, `016_create_core_schema.sql`):
/// `students(id, tenant_id, name, roll_no, class_id, revision,
/// server_revision, updated_at, deleted_at, data)` — the `data` JSON is
/// authoritative; `darja_id`, `father_name`, `section`, `status`,
/// `is_active`, `photo_url`, etc. live ONLY in `data`/payloads (and on the
/// server). Darja is reached via the class (`classes.darja_id`) — the
/// normalized model the envelope schema implies.
///
/// Write-path guarantees (commercial hardening):
/// * [upsertStudent] normalizes `classId`: a darja UUID is resolved to a
///   real class row (creating a default `<darja> (<section>)` class when
///   the darja has none), so the write model matches the read model's
///   `students → classes → darjas` join.
/// * Empty `rollNo` is auto-assigned the next tenant-scoped roll number.
///   The number minted locally is PROVISIONAL (display/sort only): the
///   queued create payload carries a blank `roll_no` so the server
///   sequence (migration 057, REG-P2-036) mints the authoritative
///   number at apply time — two devices admitting at once can never
///   mint the same number. The server number overwrites the
///   provisional one on pull. Explicit (typed) numbers are queued
///   verbatim; a taken one comes back from sync_apply as a visible
///   `roll_no_taken` conflict (057) instead of a silent retry.
/// * Duplicate admissions (same name + father name + class, live rows) are
///   rejected with [DuplicateStudentException] — checked inside the same
///   transaction as the insert, so double-tap races cannot slip through.
///   The server-side unique index `ux_students_identity` (052, NULL-safe
///   in 054) is the cross-device backstop: a duplicate admitted on
///   another device is rejected by sync_apply (057) as a visible
///   `duplicate_student` conflict, not a silent sync failure.
///
/// Remote reads kept: NONE. (The old SharedPreferences JSON cache is gone —
/// Drift is the cache now.)
///
/// Public method signatures are IDENTICAL to the previous Supabase
/// implementation.

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../data/local/app_database.dart' hide SyncQueue;
import '../../core/sync/sync_engine.dart';
import '../models/student.dart';

// ─────────────────────────────────────────────
// Domain exceptions
// ─────────────────────────────────────────────

/// Thrown when an admission matches an existing live student
/// (same name + father name + class in this tenant).
/// Carries a user-facing Urdu message.
class DuplicateStudentException implements Exception {
  final String message;
  const DuplicateStudentException(
      [this.message = 'یہ طالب علم پہلے سے موجود ہے']);
  @override
  String toString() => 'DuplicateStudentException: $message';
}

// ─────────────────────────────────────────────
// Interface (unchanged)
// ─────────────────────────────────────────────

abstract class IStudentRepository {
  Future<List<Student>> getAllStudents({required String tenantId});

  /// All non-deleted students, including inactive ones — for the admin
  /// register where the active/inactive filter chips must actually filter.
  Future<List<Student>> getAllStudentsIncludingInactive(
      {required String tenantId});

  /// Server-side register page (REG-P2-042): SQL WHERE + LIMIT/OFFSET
  /// over the local Drift store — the register never loads the whole
  /// roster to filter it in memory.
  ///
  /// * [className] — exact class name, or null for all classes.
  /// * [status] — 'active' | 'inactive' | null (all). 'active' matches
  ///   the live filter (missing `is_active` counts as active);
  ///   'inactive' matches rows whose `is_active` is false.
  /// * [query] — case-insensitive substring match on name, father name
  ///   or roll number; LIKE wildcards in the text are literal.
  /// * [total] on the returned page counts ALL matching rows, so the
  ///   screen can show "more available" ([StudentPage.hasMore]).
  Future<StudentPage> searchStudentsPage({
    required String tenantId,
    String? className,
    String? status,
    String? query,
    required int limit,
    required int offset,
  });

  /// Distinct non-empty class names in the tenant's register (all
  /// non-deleted students, active and inactive) — the class-chip source
  /// for the paged register, which can no longer derive the chips from
  /// a loaded roster (REG-P2-042).
  Future<List<String>> getDistinctClassNames({required String tenantId});

  Future<List<Student>> getStudentsByClass(String classId,
      {required String tenantId});
  Future<List<Student>> getStudentsByDarja(String darjaId,
      {required String tenantId});
  Future<Student?> getStudentById(String id, {required String tenantId});
  Future<Student> upsertStudent(Student student, {required String tenantId});
  Future<void> deleteStudent(String id, {required String tenantId});
}

/// One page of the admin register (REG-P2-042).
class StudentPage {
  const StudentPage({
    required this.students,
    required this.total,
    required this.offset,
    required this.limit,
  });

  /// The rows in this page, in roll-number order.
  final List<Student> students;

  /// Rows matching the filter across ALL pages.
  final int total;

  final int offset;
  final int limit;

  /// True when at least one more page exists after this one.
  bool get hasMore => offset + students.length < total;
}

// ─────────────────────────────────────────────
// Local-first implementation
// ─────────────────────────────────────────────

class LocalStudentRepository implements IStudentRepository {
  LocalStudentRepository(this._db, this._engine);

  final AppDatabase _db;

  /// Null when logged out / no active tenant — writes still enqueue
  /// locally and sync later; the opportunistic trigger is skipped.
  final SyncEngine? _engine;

  /// Shape an envelope row into what [Student.fromJson] expects:
  /// the decoded `data` JSON (flat, server-shaped) plus nested
  /// `darjas`/`classes` join maps for the names.
  Student _fromRow(Map<String, dynamic> r) {
    final data = (r['_data'] as Map<String, dynamic>?) ?? const {};
    return Student.fromJson({
      ...data,
      'darjas': {'name': r['darja_name']},
      'classes': {'name': r['class_name']},
    });
  }

  // Darja is reached through the class (normalized): s → c → d.
  // [_from] is shared by the row query and the paged COUNT query
  // (REG-P2-042) — both must join the same tables.
  static const _from = 'students s '
      'LEFT JOIN classes c ON c.id = s.class_id '
      'AND c.tenant_id = s.tenant_id AND c.deleted_at IS NULL '
      'LEFT JOIN darjas d ON d.id = c.darja_id '
      'AND d.tenant_id = c.tenant_id AND d.deleted_at IS NULL ';

  static const _select = 's.data AS data, d.name AS darja_name, '
      'c.name AS class_name '
      'FROM $_from';

  // `is_active` lives in the data JSON (SQLite json_extract maps JSON
  // true → 1, covering both bool and int encodings).
  static const _liveFilter = 's.deleted_at IS NULL '
      "AND (json_extract(s.data, '\$.is_active') IS NULL "
      "OR json_extract(s.data, '\$.is_active') = 1) ";

  static const _notDeleted = 's.deleted_at IS NULL ';

  Future<List<Student>> _queryList(String where, List<Variable> vars) async {
    final rows = await LocalRows.query(
      _db,
      'SELECT $_select WHERE $where ORDER BY s.roll_no',
      vars,
    );
    return rows.map(_fromRow).toList();
  }

  // ── Queries (local) ─────────────────────────────────────────

  @override
  Future<List<Student>> getAllStudents({required String tenantId}) =>
      _queryList(
        's.tenant_id = ? AND $_liveFilter',
        [Variable.withString(tenantId)],
      );

  @override
  Future<List<Student>> getAllStudentsIncludingInactive(
          {required String tenantId}) =>
      _queryList(
        's.tenant_id = ? AND $_notDeleted',
        [Variable.withString(tenantId)],
      );

  @override
  Future<List<Student>> getStudentsByClass(String classId,
          {required String tenantId}) =>
      _queryList(
        's.tenant_id = ? AND s.class_id = ? AND $_liveFilter',
        [Variable.withString(tenantId), Variable.withString(classId)],
      );

  @override
  Future<List<Student>> getStudentsByDarja(String darjaId,
          {required String tenantId}) =>
      _queryList(
        's.tenant_id = ? AND s.class_id IN ('
        'SELECT id FROM classes WHERE tenant_id = ? AND darja_id = ? '
        'AND deleted_at IS NULL) AND $_liveFilter',
        [
          Variable.withString(tenantId),
          Variable.withString(tenantId),
          Variable.withString(darjaId),
        ],
      );

  /// Escape LIKE wildcards so a search for '%' or '_' matches the
  /// literal character, never every row.
  static String _escapeLike(String input) => input
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  @override
  Future<StudentPage> searchStudentsPage({
    required String tenantId,
    String? className,
    String? status,
    String? query,
    required int limit,
    required int offset,
  }) async {
    if (limit < 1) {
      throw ArgumentError.value(limit, 'limit', 'must be >= 1');
    }
    if (offset < 0) {
      throw ArgumentError.value(offset, 'offset', 'must be >= 0');
    }
    final where = StringBuffer('s.tenant_id = ? AND s.deleted_at IS NULL');
    final vars = <Variable>[Variable.withString(tenantId)];
    if (status == 'active') {
      // Missing is_active counts as active — same rule as [_liveFilter].
      where.write(
        " AND (json_extract(s.data, '\$.is_active') IS NULL "
        "OR json_extract(s.data, '\$.is_active') = 1)",
      );
    } else if (status == 'inactive') {
      where.write(" AND json_extract(s.data, '\$.is_active') = 0");
    }
    if (className != null && className.isNotEmpty) {
      where.write(' AND c.name = ?');
      vars.add(Variable.withString(className));
    }
    final q = query?.trim();
    if (q != null && q.isNotEmpty) {
      final pattern = '%${_escapeLike(q)}%';
      // Name / father name live in the data JSON; roll_no is the
      // indexed column (also in the JSON). LIKE is case-insensitive
      // for ASCII via lower() on both sides.
      where.write(
        " AND (lower(json_extract(s.data, '\$.name')) "
        "LIKE lower(?) ESCAPE '\\' "
        "OR lower(json_extract(s.data, '\$.father_name')) "
        "LIKE lower(?) ESCAPE '\\' "
        "OR lower(s.roll_no) LIKE lower(?) ESCAPE '\\')",
      );
      vars.addAll([
        Variable.withString(pattern),
        Variable.withString(pattern),
        Variable.withString(pattern),
      ]);
    }
    // Total first: the count and the page share the WHERE, so the
    // "more available" signal can never disagree with the rows.
    final countRows = await LocalRows.query(
      _db,
      'SELECT COUNT(*) AS n FROM $_from WHERE $where',
      vars,
    );
    final total =
        countRows.isEmpty ? 0 : (countRows.first['n'] as num?)?.toInt() ?? 0;
    final rows = await LocalRows.query(
      _db,
      'SELECT $_select WHERE $where ORDER BY s.roll_no LIMIT ? OFFSET ?',
      [...vars, Variable.withInt(limit), Variable.withInt(offset)],
    );
    return StudentPage(
      students: rows.map(_fromRow).toList(),
      total: total,
      offset: offset,
      limit: limit,
    );
  }

  @override
  Future<List<String>> getDistinctClassNames({required String tenantId}) async {
    final rows = await LocalRows.query(
      _db,
      'SELECT DISTINCT c.name AS name FROM students s '
      'JOIN classes c ON c.id = s.class_id '
      'AND c.tenant_id = s.tenant_id AND c.deleted_at IS NULL '
      'WHERE s.tenant_id = ? AND s.deleted_at IS NULL '
      'AND c.name IS NOT NULL AND length(c.name) > 0 ORDER BY c.name',
      [Variable.withString(tenantId)],
    );
    return rows.map((r) => '${r['name']}').toList();
  }

  @override
  Future<Student?> getStudentById(String id, {required String tenantId}) async {
    final rows = await LocalRows.query(
      _db,
      'SELECT $_select WHERE s.tenant_id = ? AND s.id = ? '
      'AND s.deleted_at IS NULL LIMIT 1',
      [Variable.withString(tenantId), Variable.withString(id)],
    );
    if (rows.isEmpty) return null;
    return _fromRow(rows.first);
  }

  // ── Write-path helpers ──────────────────────────────────────

  /// Normalize [classOrDarjaId] to a real class UUID.
  ///
  /// The admission dialog's picker binds darja rows, but the read model
  /// joins `students.class_id → classes.id`. Resolution order:
  /// 1. live class with this id → use it;
  /// 2. live darja with this id → first live class of that darja,
  ///    preferring one whose name carries the section marker `(section)`;
  /// 3. otherwise create a default `<darja name> (<section>)` class row
  ///    (local + queued `classes` create) and use its id.
  ///
  /// Must be called inside the caller's transaction.
  Future<String> _resolveClassId(
    String tenantId,
    String classOrDarjaId,
    String section,
    String darjaName,
  ) async {
    if (classOrDarjaId.isEmpty) return classOrDarjaId;

    Future<List<Map<String, dynamic>>> q(String sql, List<Object?> args) =>
        LocalRows.query(_db, sql, args.map(Variable.new).toList());

    // 1) Already a live class id?
    var rows = await q(
      'SELECT id FROM classes WHERE tenant_id = ? AND id = ? '
      'AND deleted_at IS NULL LIMIT 1',
      [tenantId, classOrDarjaId],
    );
    if (rows.isNotEmpty) return classOrDarjaId;

    // 2) A darja id? Find its classes, preferring the section match.
    rows = await q(
      'SELECT id FROM darjas WHERE tenant_id = ? AND id = ? '
      'AND deleted_at IS NULL LIMIT 1',
      [tenantId, classOrDarjaId],
    );
    if (rows.isEmpty) return classOrDarjaId; // unknown id — keep as-is.

    if (section.isNotEmpty) {
      rows = await q(
        'SELECT id FROM classes WHERE tenant_id = ? AND darja_id = ? '
        'AND deleted_at IS NULL AND name LIKE ? LIMIT 1',
        [tenantId, classOrDarjaId, '%($section)%'],
      );
      if (rows.isNotEmpty) return '${rows.first['id']}';
    }
    rows = await q(
      'SELECT id FROM classes WHERE tenant_id = ? AND darja_id = ? '
      'AND deleted_at IS NULL ORDER BY name LIMIT 1',
      [tenantId, classOrDarjaId],
    );
    if (rows.isNotEmpty) return '${rows.first['id']}';

    // 3) No class yet for this darja — create the default one so the
    //    roster join keeps working. Queued as a `classes` create for the
    //    sync engine (server applies it via the generic sync_apply RPC).
    final classId = const Uuid().v4();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final className = section.isEmpty ? darjaName : '$darjaName ($section)';
    final data = <String, dynamic>{
      'id': classId,
      'tenant_id': tenantId,
      'darja_id': classOrDarjaId,
      'name': className,
      'is_active': true,
    };
    await SyncEngine.writeLocalRow(
      _db,
      table: 'classes',
      id: classId,
      tenantId: tenantId,
      indexed: {'name': className, 'darja_id': classOrDarjaId},
      data: data,
    );
    await SyncQueue.enqueue(
      _db,
      tenantId: tenantId,
      entity: 'classes',
      entityId: classId,
      operation: 'create',
      payload: {...data, 'updated_at': nowIso},
      baseRevision: 0,
    );
    return classId;
  }

  /// Next tenant-scoped roll number: max numeric live roll_no + 1.
  /// Non-numeric legacy values are ignored. Must run inside the
  /// caller's transaction.
  ///
  /// PROVISIONAL only (REG-P2-036): the server sequence (migration 057)
  /// is the minting authority — the queued create payload carries a
  /// blank roll_no and the server mints at apply time. This local
  /// number exists so the roster can display/sort the student before
  /// the first sync; the server number overwrites it on pull.
  Future<String> _nextRollNo(String tenantId) async {
    final rows = await LocalRows.query(
      _db,
      'SELECT roll_no FROM students WHERE tenant_id = ? AND deleted_at IS NULL',
      [Variable.withString(tenantId)],
    );
    var max = 0;
    for (final r in rows) {
      final n = int.tryParse('${r['roll_no']}'.trim());
      if (n != null && n > max) max = n;
    }
    return '${max + 1}';
  }

  /// Live duplicate: same normalized name + father name + class.
  /// Returns the existing student id, or null. Runs inside the
  /// caller's transaction so check+insert are atomic.
  Future<String?> _findDuplicate(
    String tenantId,
    String name,
    String fatherName,
    String classId,
  ) async {
    final rows = await LocalRows.query(
      _db,
      'SELECT id FROM students WHERE tenant_id = ? AND deleted_at IS NULL '
      "AND (json_extract(data, '\$.is_active') IS NULL "
      "OR json_extract(data, '\$.is_active') = 1) "
      "AND lower(trim(json_extract(data, '\$.name'))) = lower(trim(?)) "
      "AND lower(trim(json_extract(data, '\$.father_name'))) = lower(trim(?)) "
      'AND class_id = ? LIMIT 1',
      [
        Variable.withString(tenantId),
        Variable.withString(name),
        Variable.withString(fatherName),
        Variable.withString(classId),
      ],
    );
    return rows.isEmpty ? null : '${rows.first['id']}';
  }

  // ── Writes (local + queue, same transaction) ─────────────────

  @override
  Future<Student> upsertStudent(Student student,
      {required String tenantId}) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final exists =
        await SyncQueue.rowExists(_db, 'students', tenantId, student.id);
    final baseRev = exists
        ? await SyncQueue.currentRevision(_db, 'students', tenantId, student.id)
        : 0;

    var normalized = student;
    await _db.transaction(() async {
      // 1) Resolve darja UUIDs to real class UUIDs (write model == read model).
      final classId = await _resolveClassId(
        tenantId,
        normalized.classId,
        normalized.section,
        normalized.darjaName,
      );
      // 2) Auto-assign a tenant-scoped roll number when missing.
      // Provisional (REG-P2-036): the queued payload below blanks it
      // so the server sequence (migration 057) mints the
      // authoritative number; the local row keeps this number for
      // display until the server number arrives on pull.
      final autoRollNo = normalized.rollNo.trim().isEmpty;
      final rollNo =
          autoRollNo ? await _nextRollNo(tenantId) : normalized.rollNo.trim();
      // 3) Duplicate guard on create (atomic with the insert below).
      if (!exists) {
        final dupe = await _findDuplicate(
            tenantId, normalized.name, normalized.fatherName, classId);
        if (dupe != null) throw const DuplicateStudentException();
      }
      normalized = normalized.copyWith(classId: classId, rollNo: rollNo);

      // Server-shaped payload kept in the envelope's data JSON and queued.
      final data = {
        ...normalized.toJson(),
        'id': normalized.id,
        'tenant_id': tenantId,
      };

      await SyncEngine.writeLocalRow(
        _db,
        table: 'students',
        id: normalized.id,
        tenantId: tenantId,
        indexed: {
          'name': normalized.name,
          'roll_no': normalized.rollNo,
          'class_id': normalized.classId,
        },
        data: data,
      );

      // Blank roll_no in a queued CREATE means "server, mint one"
      // (migration 057 trigger — REG-P2-036). Updates keep the stored
      // number: the server never renumbers an existing student, and
      // an explicit (typed) number is queued verbatim so a taken one
      // surfaces as a roll_no_taken conflict instead of being
      // silently replaced.
      final queuePayload = {...data, 'updated_at': nowIso};
      if (!exists && autoRollNo) queuePayload['roll_no'] = '';

      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: 'students',
        entityId: normalized.id,
        operation: exists ? 'update' : 'create',
        payload: queuePayload,
        baseRevision: baseRev,
      );
    });

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
    return normalized;
  }

  @override
  Future<void> deleteStudent(String id, {required String tenantId}) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final baseRev =
        await SyncQueue.currentRevision(_db, 'students', tenantId, id);

    await _db.transaction(() async {
      // Soft delete locally: sets deleted_at (epoch millis), refreshes
      // updated_at, bumps revision, and patches the data JSON so the row
      // still reads as inactive until the push completes.
      await SyncEngine.softDeleteLocalRow(
        _db,
        table: 'students',
        id: id,
        tenantId: tenantId,
        dataPatch: {'is_active': false},
      );

      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: 'students',
        entityId: id,
        operation: 'delete',
        payload: {'id': id, 'tenant_id': tenantId, 'updated_at': nowIso},
        baseRevision: baseRev,
      );
    });

    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
  }
}

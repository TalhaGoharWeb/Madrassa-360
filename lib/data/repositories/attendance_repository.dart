/// حاضری ریپوزیٹری
/// Attendance Repository — LOCAL-FIRST (Phase 5 offline-first sync).
///
/// Reads come from the local Drift envelope tables (`students` ⨝
/// `attendance_records`); writes go to Drift + a `sync_queue` row in the
/// SAME transaction, then opportunistically trigger [SyncEngine.syncNow].
/// Direct Supabase writes are FORBIDDEN in this repository — the sync engine
/// is the only writer to the server (via the `sync_apply` RPC).
///
/// Local schema (sibling contract, `016_create_core_schema.sql`):
/// envelope columns `id, tenant_id, student_id, class_id, date, status,
/// revision, server_revision, updated_at, deleted_at, data` — the `data`
/// JSON is authoritative; indexed columns are query hints. `teacher_id`
/// and `note` live ONLY in `data`/payloads (and on the server).
///
/// Phase 13c: registers are per timing. [getClassAttendance] takes the
/// selected [AttendanceTiming]; null (or the default timing) means the
/// legacy/default register, whose local rows may still carry a NULL
/// timing_id (pre-v4 rows, offline fallback) alongside rows stamped
/// with the real default id. A non-default timing matches only its own
/// rows — registers never mix. New record ids are deterministic
/// (UUIDv5 over tenant/student/date/register) so two devices marking
/// the same register offline mint the SAME row id and merge through
/// the normal sync conflict path instead of duplicating.
///
/// Remote reads kept: NONE. The realtime stream is now event-driven:
/// an initial local read, then a re-read after every engine event
/// (local write, push/pull completion). No Supabase realtime dependency.
///
/// Status round-trip: `status.name` (present/absent/leave/late) is stored
/// verbatim in Drift and in the `sync_queue`/`sync_apply` payloads, and
/// parsed back by [_parseStatus] — including `'late'` (Phase 5), which the
/// legacy parsers used to collapse to `present`.
///
/// Public method signatures are IDENTICAL to the previous Supabase
/// implementation (a sibling worker's attendance screen codes against them).

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../data/local/app_database.dart' hide SyncQueue;
import '../../core/sync/sync_engine.dart';
import '../../core/services/supabase_service.dart';
import '../models/academic_calendar.dart';
import '../models/attendance_record.dart';
import '../models/attendance_status.dart';

// ─────────────────────────────────────────────
// Interface (unchanged)
// ─────────────────────────────────────────────

abstract class IAttendanceRepository {
  /// Fetch the register for a class on a given date and [timing]
  /// (null = default/legacy register). Roster students without a
  /// saved row come back with a null id and present status.
  Future<List<AttendanceRecord>> getClassAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  });

  /// Which of [classIds] have at least one (non-deleted) attendance record
  /// for [date] — single query. Powers the teacher's "attendance done"
  /// dashboard card without one full fetch per class.
  Future<Set<String>> getMarkedClassIds({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  });

  /// Saved-register summaries per (class, timing) for [date] — the
  /// «کس نے حاضری نہیں لگائی» grid. Based on actual saved rows only.
  Future<List<RegisterSummary>> getRegisterSummaries({
    required DateTime date,
    required String tenantId,
  });

  /// Daily present/absent/leave counts collapsed to ONE status per
  /// student across all timings (see [collapseDailyStatus] for the
  /// documented semantics) — dashboards must not double-count a
  /// student marked in several registers.
  Future<({int present, int absent, int leave})> getDailyStatusCounts({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  });

  /// [getDailyStatusCounts] broken down PER CLASS — one query for
  /// all [classIds] (PERF-H4; the teacher day-schedule previously
  /// ran one counts query per assigned class). Classes with no
  /// saved rows are absent from the map. A student marked in two
  /// classes counts in each, exactly as per-class calls did.
  Future<Map<String, ({int present, int absent, int leave})>>
      getDailyStatusCountsByClass({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  });

  /// One collapsed status per date for a student over [from]..[to]
  /// (saved rows only, across all timings) — student profile history.
  /// Dates with no saved register are absent from the map, never
  /// defaulted to present.
  Future<Map<String, AttendanceStatus>> getStudentDailyStatuses({
    required String studentId,
    required DateTime from,
    required DateTime to,
    required String tenantId,
  });

  /// Upsert attendance records (insert or update on student_id+date conflict).
  /// Records carry their own tenant_id (see [AttendanceRecord.toUpsertJson]).
  Future<void> saveAttendance(List<AttendanceRecord> records);

  /// Stream of attendance changes for a class+date (local-first: re-reads
  /// the local DB after every sync-engine event).
  Stream<List<AttendanceRecord>> subscribeToAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  });
}

// ─────────────────────────────────────────────
// Local-first implementation
// ─────────────────────────────────────────────

class LocalAttendanceRepository implements IAttendanceRepository {
  LocalAttendanceRepository(this._db, this._engine);

  final AppDatabase _db;

  /// Null when logged out / no active tenant — writes still enqueue
  /// locally and sync later; the opportunistic trigger is skipped.
  final SyncEngine? _engine;

  static const _uuid = Uuid();

  String get _currentUserId {
    try {
      return SupabaseService.currentUser?.id ?? '';
    } catch (_) {
      // Supabase not initialised (tests / early boot): teacher id is
      // only a display default for unsaved rows.
      return '';
    }
  }

  String _dateStr(DateTime d) => d.toIso8601String().substring(0, 10);

  static AttendanceStatus _parseStatus(String s) {
    switch (s) {
      case 'absent':
        return AttendanceStatus.absent;
      case 'leave':
        return AttendanceStatus.leave;
      case 'late':
        return AttendanceStatus.late;
      default:
        return AttendanceStatus.present;
    }
  }

  AttendanceRecord _fromRow(Map<String, dynamic> r, String classId,
      String teacherId, String dateStr, AttendanceTiming? timing) {
    // `_data` is the decoded attendance_records.data JSON (server-shaped
    // for pulled rows, model-shaped for locally written rows).
    final d = (r['_data'] as Map<String, dynamic>?) ?? const {};
    return AttendanceRecord(
      id: r['aid'] as String?,
      tenantId: (d['tenant_id'] ?? r['tenant_id'] ?? '') as String,
      studentId: (r['sid'] ?? '') as String,
      studentName: (r['name'] ?? '') as String,
      studentRollNo: (r['roll_no'] ?? '') as String,
      studentPhotoUrl: r['photo_url'] as String?,
      classId: classId,
      teacherId: (d['teacher_id'] as String?) ?? teacherId,
      date: dateStr,
      status: _parseStatus((d['status'] ?? 'present') as String),
      note: d['note'] as String?,
      // A legacy row in the default register adopts the known default
      // id so saving it stamps timing_id explicitly.
      timingId: (r['timing_id'] as String?) ??
          (d['timing_id'] as String?) ??
          timing?.id,
      timingKey:
          timing?.registerKey ?? ((r['timing_id'] as String?) ?? 'default'),
    );
  }

  // ── Queries (local) ─────────────────────────────────────────

  @override
  Future<List<AttendanceRecord>> getClassAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) async {
    final dateStr = _dateStr(date);
    final teacherId = _currentUserId;
    // Register scoping: a non-default timing matches only its own
    // rows; the default/legacy register also matches NULL timing_id
    // rows (pre-13c local rows and offline-fallback writes).
    final isDefaultRegister = timing == null || timing.isDefault;
    final timingClause = isDefaultRegister
        ? (timing?.id == null
            ? 'AND a.timing_id IS NULL '
            : 'AND (a.timing_id IS NULL OR a.timing_id = ?) ')
        : 'AND a.timing_id = ? ';
    // `photo_url` is not an indexed column — read it from the student
    // envelope's data JSON. `is_active` likewise lives in data (SQLite's
    // json_extract maps JSON true → 1).
    final rows = await LocalRows.query(
      _db,
      'SELECT a.id AS aid, a.data AS data, a.timing_id AS timing_id, '
      's.id AS sid, s.tenant_id, s.name, s.roll_no, '
      "json_extract(s.data, '\$.photo_url') AS photo_url "
      'FROM students s LEFT JOIN attendance_records a '
      'ON a.student_id = s.id AND a.date = ? AND a.tenant_id = s.tenant_id '
      'AND a.deleted_at IS NULL '
      '$timingClause'
      'WHERE s.tenant_id = ? AND s.class_id = ? '
      'AND s.deleted_at IS NULL '
      "AND (json_extract(s.data, '\$.is_active') IS NULL "
      "OR json_extract(s.data, '\$.is_active') = 1) "
      'ORDER BY s.roll_no',
      [
        Variable.withString(dateStr),
        if (timing?.id != null) Variable.withString(timing!.id!),
        Variable.withString(tenantId),
        Variable.withString(classId),
      ],
    );
    return rows
        .map((r) => _fromRow(r, classId, teacherId, dateStr, timing))
        .toList();
  }

  @override
  Future<Set<String>> getMarkedClassIds({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) async {
    if (classIds.isEmpty) return const {};
    final dateStr = _dateStr(date);
    // timing == null → marked in ANY register; a timing scopes the
    // check to that register (default also counts legacy NULL rows).
    final timingClause = timing == null
        ? ''
        : timing.isDefault
            ? (timing.id == null
                ? 'AND timing_id IS NULL '
                : 'AND (timing_id IS NULL OR timing_id = ?) ')
            : 'AND timing_id = ? ';
    // One query for all classes: distinct class_ids with any record that
    // day. Placeholders are bound positionally — never interpolated.
    final placeholders = List.filled(classIds.length, '?').join(', ');
    final rows = await LocalRows.query(
      _db,
      'SELECT DISTINCT class_id AS class_id FROM attendance_records '
      'WHERE tenant_id = ? AND date = ? AND deleted_at IS NULL '
      '$timingClause'
      'AND class_id IN ($placeholders)',
      [
        Variable.withString(tenantId),
        Variable.withString(dateStr),
        if (timing?.id != null) Variable.withString(timing!.id!),
        for (final id in classIds) Variable.withString(id),
      ],
    );
    return {
      for (final r in rows)
        if (r['class_id'] is String) r['class_id'] as String,
    };
  }

  @override
  Future<List<RegisterSummary>> getRegisterSummaries({
    required DateTime date,
    required String tenantId,
  }) async {
    final rows = await LocalRows.query(
      _db,
      'SELECT class_id, '
      "COALESCE(timing_id, json_extract(data, '\$.timing_id')) AS timing_id, "
      "json_extract(data, '\$.teacher_id') AS teacher_id, status, "
      'COUNT(*) AS n FROM attendance_records '
      'WHERE tenant_id = ? AND date = ? AND deleted_at IS NULL '
      'AND class_id IS NOT NULL '
      'GROUP BY class_id, timing_id, teacher_id, status',
      [
        Variable.withString(tenantId),
        Variable.withString(_dateStr(date)),
      ],
    );
    // Merge (class, timing) groups in Dart; the marker shown is the
    // teacher with the most rows in that register.
    final merged = <String, _SummaryAcc>{};
    for (final r in rows) {
      final classId = r['class_id'] as String?;
      if (classId == null) continue;
      final timingId = r['timing_id'] as String?;
      final acc = merged.putIfAbsent(
          '$classId|$timingId', () => _SummaryAcc(classId, timingId));
      final n = (r['n'] as num?)?.toInt() ?? 0;
      acc.marked += n;
      switch (r['status'] as String?) {
        case 'present':
        case 'late':
          acc.present += n;
        case 'absent':
          acc.absent += n;
        case 'leave':
          acc.leave += n;
      }
      final teacherId = r['teacher_id'] as String?;
      if (teacherId != null && teacherId.isNotEmpty) {
        acc.teacherRows[teacherId] = (acc.teacherRows[teacherId] ?? 0) + n;
      }
    }
    return [for (final acc in merged.values) acc.toSummary()];
  }

  @override
  Future<({int present, int absent, int leave})> getDailyStatusCounts({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  }) async {
    if (classIds.isEmpty) return (present: 0, absent: 0, leave: 0);
    final placeholders = List.filled(classIds.length, '?').join(', ');
    final rows = await LocalRows.query(
      _db,
      'SELECT student_id, status FROM attendance_records '
      'WHERE tenant_id = ? AND date = ? AND deleted_at IS NULL '
      'AND class_id IN ($placeholders)',
      [
        Variable.withString(tenantId),
        Variable.withString(_dateStr(date)),
        for (final id in classIds) Variable.withString(id),
      ],
    );
    final byStudent = <String, List<String>>{};
    for (final r in rows) {
      final studentId = r['student_id'] as String?;
      final status = r['status'] as String?;
      if (studentId == null || status == null) continue;
      byStudent.putIfAbsent(studentId, () => []).add(status);
    }
    return _collapseCounts(byStudent.values);
  }

  /// Collapses each student's per-timing statuses to one daily
  /// status and tallies present/absent/leave.
  static ({int present, int absent, int leave}) _collapseCounts(
    Iterable<List<String>> perStudentStatuses,
  ) {
    var present = 0, absent = 0, leave = 0;
    for (final statuses in perStudentStatuses) {
      switch (collapseDailyStatus(statuses)) {
        case AttendanceStatus.present:
        case AttendanceStatus.late:
          present++;
        case AttendanceStatus.absent:
          absent++;
        case AttendanceStatus.leave:
          leave++;
        case null:
          break;
      }
    }
    return (present: present, absent: absent, leave: leave);
  }

  @override
  Future<Map<String, ({int present, int absent, int leave})>>
      getDailyStatusCountsByClass({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  }) async {
    if (classIds.isEmpty) return const {};
    final placeholders = List.filled(classIds.length, '?').join(', ');
    final rows = await LocalRows.query(
      _db,
      'SELECT class_id, student_id, status FROM attendance_records '
      'WHERE tenant_id = ? AND date = ? AND deleted_at IS NULL '
      'AND class_id IN ($placeholders)',
      [
        Variable.withString(tenantId),
        Variable.withString(_dateStr(date)),
        for (final id in classIds) Variable.withString(id),
      ],
    );
    // class -> student -> statuses across timings.
    final byClassStudent = <String, Map<String, List<String>>>{};
    for (final r in rows) {
      final classId = r['class_id'] as String?;
      final studentId = r['student_id'] as String?;
      final status = r['status'] as String?;
      if (classId == null || studentId == null || status == null) continue;
      byClassStudent
          .putIfAbsent(classId, () => {})
          .putIfAbsent(studentId, () => [])
          .add(status);
    }
    return {
      for (final entry in byClassStudent.entries)
        entry.key: _collapseCounts(entry.value.values),
    };
  }

  @override
  Future<Map<String, AttendanceStatus>> getStudentDailyStatuses({
    required String studentId,
    required DateTime from,
    required DateTime to,
    required String tenantId,
  }) async {
    final rows = await LocalRows.query(
      _db,
      'SELECT date, status FROM attendance_records '
      'WHERE tenant_id = ? AND student_id = ? AND deleted_at IS NULL '
      'AND date >= ? AND date <= ? ORDER BY date',
      [
        Variable.withString(tenantId),
        Variable.withString(studentId),
        Variable.withString(_dateStr(from)),
        Variable.withString(_dateStr(to)),
      ],
    );
    final byDate = <String, List<String>>{};
    for (final r in rows) {
      final date = r['date'] as String?;
      final status = r['status'] as String?;
      if (date == null || status == null) continue;
      byDate.putIfAbsent(date, () => []).add(status);
    }
    return {
      for (final entry in byDate.entries)
        if (collapseDailyStatus(entry.value) != null)
          entry.key: collapseDailyStatus(entry.value)!,
    };
  }

  @override
  Future<void> saveAttendance(List<AttendanceRecord> records) async {
    if (records.isEmpty) return;
    final nowIso = DateTime.now().toUtc().toIso8601String();

    // Stable ids first. Phase 13c: a NEW register row gets a
    // deterministic UUIDv5 over (tenant, student, date, register) so
    // two devices marking the same register offline create the same
    // row id and merge via sync conflicts instead of duplicating the
    // student's mark. Existing rows keep their id.
    final ids = <String>[
      for (final r in records)
        r.id ??
            _uuid.v5(
              '6ba7b810-9dad-11d1-80b4-00c04fd430c8', // DNS namespace
              'madrassa360:attendance:${r.tenantId}:${r.studentId}:'
                  '${r.date}:${r.timingKey}',
            ),
    ];

    // ONE pre-fetch for the whole batch: existence + local/server revisions.
    // Replaces per-row rowExists + currentRevision + _localRevisionOf
    // (~3 selects per student → 1 total).
    final prev = await _existingRevisions(ids);

    await _db.transaction(() async {
      final envelopes = <EnvelopeWrite>[];
      final queueRows = <QueueWrite>[];
      for (var i = 0; i < records.length; i++) {
        final r = records[i];
        final id = ids[i];
        final p = prev[id];
        // Tenant-scoped existence, mirroring SyncQueue.rowExists.
        final exists = p != null && p.tenantId == r.tenantId;
        final baseRev = exists ? p.serverRevision : 0;

        // Server-shaped payload: id + the model's upsert fields. Kept in
        // the envelope's data JSON AND queued for the RPC.
        final data = {
          ...r.toUpsertJson(),
          'id': id,
        };

        // Local write spec (indexed hints + data JSON; preserves
        // server_revision, refreshes updated_at as epoch millis).
        // localRevision mirrors _localRevisionOf: (revision ?? 0) + 1.
        envelopes.add(EnvelopeWrite(
          id: id,
          tenantId: r.tenantId,
          indexed: {
            'student_id': r.studentId,
            'class_id': r.classId,
            'date': r.date,
            'timing_id': r.timingId,
            'status': r.status.name,
          },
          data: data,
          localRevision: (exists ? p.revision : 0) + 1,
        ));

        // Enqueue in the SAME transaction (crash safety).
        queueRows.add(QueueWrite(
          tenantId: r.tenantId,
          entity: 'attendance',
          entityId: id,
          operation: exists ? 'update' : 'create',
          payload: {...data, 'updated_at': nowIso},
          baseRevision: baseRev,
        ));
      }
      // Two batched statements for the whole class (was ~2 per student).
      await SyncEngine.writeLocalRows(
        _db,
        table: 'attendance_records',
        rows: envelopes,
      );
      await SyncQueue.enqueueAll(_db, queueRows);
    });

    // Opportunistic sync (no-op when offline or engine unavailable).
    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
  }

  /// Batch pre-fetch of local envelope state for [ids]: id → tenant,
  /// local revision, and last-known server revision. One query total.
  Future<Map<String, ({String tenantId, int revision, int serverRevision})>>
      _existingRevisions(List<String> ids) async {
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await LocalRows.query(
      _db,
      'SELECT id, tenant_id, revision, server_revision FROM attendance_records '
      'WHERE id IN ($placeholders)',
      [for (final id in ids) Variable.withString(id)],
    );
    return {
      for (final r in rows)
        (r['id'] as String): (
          tenantId: (r['tenant_id'] as String?) ?? '',
          revision: (r['revision'] as num?)?.toInt() ?? 0,
          serverRevision: (r['server_revision'] as num?)?.toInt() ?? 0,
        ),
    };
  }

  @override
  Stream<List<AttendanceRecord>> subscribeToAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) async* {
    yield await getClassAttendance(
        classId: classId, date: date, tenantId: tenantId, timing: timing);
    final engine = _engine;
    if (engine == null) return;
    await for (final _ in engine.events) {
      yield await getClassAttendance(
          classId: classId, date: date, tenantId: tenantId, timing: timing);
    }
  }
}

/// Mutable accumulator for [LocalAttendanceRepository.getRegisterSummaries].
class _SummaryAcc {
  _SummaryAcc(this.classId, this.timingId);

  final String classId;
  final String? timingId;
  int marked = 0;
  int present = 0;
  int absent = 0;
  int leave = 0;
  final Map<String, int> teacherRows = {};

  RegisterSummary toSummary() {
    String? teacherId;
    var best = 0;
    teacherRows.forEach((id, n) {
      if (n > best) {
        best = n;
        teacherId = id;
      }
    });
    return RegisterSummary(
      classId: classId,
      timingId: timingId,
      markedCount: marked,
      presentCount: present,
      absentCount: absent,
      leaveCount: leave,
      teacherId: teacherId,
    );
  }
}

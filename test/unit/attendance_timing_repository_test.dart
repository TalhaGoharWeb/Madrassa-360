/// Phase 13c — timing-scoped attendance repository against a REAL
/// in-memory Drift database: registers never mix, legacy NULL-timing
/// rows belong to the default register, new row ids are deterministic
/// per (tenant, student, date, register), summaries and daily counts
/// collapse across timings.
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/repositories/attendance_repository.dart';

const _tenant = 't1';
const _classId = 'c1';
final _date = DateTime(2026, 12, 10);
const _dateStr = '2026-12-10';

const _defaultTiming = AttendanceTiming(
  id: 'timing-default',
  tenantId: _tenant,
  nameUrdu: 'روزانہ',
  isDefault: true,
);
const _fajr = AttendanceTiming(
  id: 'timing-fajr',
  tenantId: _tenant,
  nameUrdu: 'فجر',
  sortOrder: 1,
);
const _asr = AttendanceTiming(
  id: 'timing-asr',
  tenantId: _tenant,
  nameUrdu: 'عصر',
  sortOrder: 2,
);

AttendanceRecord _record(
  String studentId,
  AttendanceStatus status,
  AttendanceTiming timing,
) {
  return AttendanceRecord(
    tenantId: _tenant,
    studentId: studentId,
    studentName: studentId,
    studentRollNo: studentId,
    classId: _classId,
    teacherId: 'teacher-1',
    date: _dateStr,
    status: status,
    timingId: timing.id,
    timingKey: timing.registerKey,
  );
}

void main() {
  late adb.AppDatabase db;
  late LocalAttendanceRepository repo;

  setUp(() async {
    db = adb.AppDatabase(NativeDatabase.memory());
    repo = LocalAttendanceRepository(db, null);
    for (final (id, name, roll) in [
      ('s1', 'احمد', '101'),
      ('s2', 'بلال', '102'),
    ]) {
      await db.customStatement(
        'INSERT INTO students (id, tenant_id, name, roll_no, class_id, '
        'updated_at, data) VALUES (?, ?, ?, ?, ?, 0, ?)',
        [
          id,
          _tenant,
          name,
          roll,
          _classId,
          jsonEncode({'is_active': true}),
        ],
      );
    }
  });

  tearDown(() => db.close());

  test('registers are timing-scoped and never mix', () async {
    await repo.saveAttendance([
      _record('s1', AttendanceStatus.present, _fajr),
      _record('s2', AttendanceStatus.absent, _fajr),
    ]);
    await repo.saveAttendance([
      _record('s1', AttendanceStatus.absent, _asr),
      _record('s2', AttendanceStatus.present, _asr),
    ]);

    final fajr = await repo.getClassAttendance(
        classId: _classId, date: _date, tenantId: _tenant, timing: _fajr);
    expect(fajr.map((r) => r.status),
        [AttendanceStatus.present, AttendanceStatus.absent]);
    expect(fajr.every((r) => r.id != null), isTrue);
    expect(fajr.every((r) => r.timingId == 'timing-fajr'), isTrue);

    final asr = await repo.getClassAttendance(
        classId: _classId, date: _date, tenantId: _tenant, timing: _asr);
    expect(asr.map((r) => r.status),
        [AttendanceStatus.absent, AttendanceStatus.present]);

    // Default register untouched: roster with no saved rows.
    final def = await repo.getClassAttendance(
        classId: _classId,
        date: _date,
        tenantId: _tenant,
        timing: _defaultTiming);
    expect(def, hasLength(2));
    expect(def.every((r) => r.id == null), isTrue);
  });

  test('legacy NULL-timing rows belong to the default register only', () async {
    await db.customStatement(
      'INSERT INTO attendance_records (id, tenant_id, student_id, '
      'class_id, date, timing_id, status, updated_at, data) '
      'VALUES (?, ?, ?, ?, ?, NULL, ?, 0, ?)',
      [
        'legacy-1',
        _tenant,
        's1',
        _classId,
        _dateStr,
        'absent',
        jsonEncode({'status': 'absent', 'teacher_id': 'teacher-9'}),
      ],
    );

    final def = await repo.getClassAttendance(
        classId: _classId,
        date: _date,
        tenantId: _tenant,
        timing: _defaultTiming);
    final s1 = def.firstWhere((r) => r.studentId == 's1');
    expect(s1.id, 'legacy-1');
    expect(s1.status, AttendanceStatus.absent);
    // Adopts the known default id so a re-save stamps it explicitly.
    expect(s1.timingId, 'timing-default');

    final fajr = await repo.getClassAttendance(
        classId: _classId, date: _date, tenantId: _tenant, timing: _fajr);
    expect(fajr.every((r) => r.id == null), isTrue);
  });

  test('new row ids are deterministic per register', () async {
    await repo.saveAttendance([_record('s1', AttendanceStatus.present, _fajr)]);
    final first = await repo.getClassAttendance(
        classId: _classId, date: _date, tenantId: _tenant, timing: _fajr);
    final firstId = first.firstWhere((r) => r.studentId == 's1').id;
    expect(firstId, isNotNull);

    // Re-saving the same unsaved record (another device, same
    // register) mints the SAME id — one envelope row, not two.
    await repo.saveAttendance([_record('s1', AttendanceStatus.absent, _fajr)]);
    final s1Rows = await db.customSelect(
      'SELECT id, status FROM attendance_records WHERE student_id = ?',
      variables: [Variable.withString('s1')],
    ).get();
    expect(s1Rows, hasLength(1));
    expect(s1Rows.single.data['id'], firstId);
    expect(s1Rows.single.data['status'], 'absent');

    // A different timing mints a different id.
    await repo.saveAttendance([_record('s1', AttendanceStatus.present, _asr)]);
    final asr = await repo.getClassAttendance(
        classId: _classId, date: _date, tenantId: _tenant, timing: _asr);
    expect(asr.firstWhere((r) => r.studentId == 's1').id, isNot(firstId));
  });

  test('summaries + marked classes + daily counts collapse', () async {
    await repo.saveAttendance([
      _record('s1', AttendanceStatus.present, _fajr),
      _record('s2', AttendanceStatus.absent, _fajr),
    ]);
    await repo.saveAttendance([
      _record('s1', AttendanceStatus.absent, _asr),
      _record('s2', AttendanceStatus.absent, _asr),
    ]);

    final summaries =
        await repo.getRegisterSummaries(date: _date, tenantId: _tenant);
    expect(summaries, hasLength(2));
    final fajrSummary =
        summaries.firstWhere((s) => s.timingId == 'timing-fajr');
    expect(fajrSummary.markedCount, 2);
    expect(fajrSummary.presentCount, 1);
    expect(fajrSummary.absentCount, 1);
    expect(fajrSummary.teacherId, 'teacher-1');

    expect(
      await repo.getMarkedClassIds(
          classIds: [_classId], date: _date, tenantId: _tenant, timing: _fajr),
      {_classId},
    );
    expect(
      await repo.getMarkedClassIds(
          classIds: [_classId],
          date: _date,
          tenantId: _tenant,
          timing: _defaultTiming),
      isEmpty,
    );
    // Any-timing check (dashboard) sees the class as marked.
    expect(
      await repo.getMarkedClassIds(
          classIds: [_classId], date: _date, tenantId: _tenant),
      {_classId},
    );

    // s1 present at Fajr (absent Asr) = present today; s2 absent both.
    final counts = await repo.getDailyStatusCounts(
        classIds: [_classId], date: _date, tenantId: _tenant);
    expect(counts.present, 1);
    expect(counts.absent, 1);
    expect(counts.leave, 0);
  });

  test('sync payload carries timing_id only when known', () {
    expect(_record('s1', AttendanceStatus.present, _fajr).toUpsertJson(),
        containsPair('timing_id', 'timing-fajr'));
    const legacy = AttendanceRecord(
      tenantId: _tenant,
      studentId: 's1',
      studentName: 'احمد',
      studentRollNo: '101',
      classId: _classId,
      teacherId: 'teacher-1',
      date: _dateStr,
    );
    expect(legacy.toUpsertJson().containsKey('timing_id'), isFalse);
  });
}

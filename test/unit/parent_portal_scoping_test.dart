// Parent portal scoping helpers (Phase 14a).
//
// The client-side companion to migration 069's RLS: an unlinked
// child id must yield NOTHING, attendance days collapse across
// timings with the 13c semantics, and results only group under
// published exams.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/providers/parent_portal_provider.dart';

AttendanceRecord _rec(
  String date,
  AttendanceStatus status, {
  String studentId = 's1',
  String? timingId,
}) =>
    AttendanceRecord(
      id: '$date-$timingId',
      tenantId: 't1',
      studentId: studentId,
      studentName: 'احمد رضا',
      studentRollNo: '12',
      classId: 'c1',
      teacherId: 'u1',
      date: date,
      status: status,
      timingId: timingId,
      timingKey: timingId ?? 'default',
    );

void main() {
  group('child scoping', () {
    test('linked child passes, unlinked child yields nothing', () {
      final rows = [
        (studentId: 's1', value: 'mine'),
        (studentId: 's2', value: 'theirs'),
      ];
      expect(
        scopeToLinkedChild(rows, ['s1'], 's1', (r) => r.studentId)
            .map((r) => r.value),
        ['mine'],
      );
      // Forged / deep-linked id: even though rows exist for s2,
      // the caller is not linked to s2, so nothing comes back.
      expect(
        scopeToLinkedChild(rows, ['s1'], 's2', (r) => r.studentId),
        isEmpty,
      );
      expect(isLinkedChild(['s1'], 's2'), isFalse);
      expect(isLinkedChild(const [], 's1'), isFalse);
    });
  });

  group('attendance day collapse (13c semantics)', () {
    test('present in any timing beats absent in another', () {
      final days = groupAttendanceByDay([
        _rec('2026-12-10', AttendanceStatus.absent, timingId: 'fajr'),
        _rec('2026-12-10', AttendanceStatus.present, timingId: 'asr'),
      ]);
      expect(days, hasLength(1));
      expect(days.single.dayStatus, AttendanceStatus.present);
      expect(days.single.records, hasLength(2));
    });

    test('late beats absent, absent beats leave', () {
      expect(
        groupAttendanceByDay([
          _rec('2026-12-10', AttendanceStatus.absent, timingId: 'fajr'),
          _rec('2026-12-10', AttendanceStatus.late, timingId: 'asr'),
        ]).single.dayStatus,
        AttendanceStatus.late,
      );
      expect(
        groupAttendanceByDay([
          _rec('2026-12-10', AttendanceStatus.leave, timingId: 'fajr'),
          _rec('2026-12-10', AttendanceStatus.absent, timingId: 'asr'),
        ]).single.dayStatus,
        AttendanceStatus.absent,
      );
      expect(
        groupAttendanceByDay([
          _rec('2026-12-10', AttendanceStatus.leave),
        ]).single.dayStatus,
        AttendanceStatus.leave,
      );
    });

    test('days come back newest first', () {
      final days = groupAttendanceByDay([
        _rec('2026-12-08', AttendanceStatus.present),
        _rec('2026-12-10', AttendanceStatus.present),
        _rec('2026-12-09', AttendanceStatus.absent),
      ]);
      expect(
          days.map((d) => d.date), ['2026-12-10', '2026-12-09', '2026-12-08']);
    });

    test('month summary counts days once, only that month', () {
      final summary = attendanceMonthSummary(
        [
          _rec('2026-12-01', AttendanceStatus.present, timingId: 'fajr'),
          _rec('2026-12-01', AttendanceStatus.present, timingId: 'asr'),
          _rec('2026-12-02', AttendanceStatus.absent),
          _rec('2026-12-03', AttendanceStatus.late),
          _rec('2026-11-30', AttendanceStatus.present),
        ],
        '2026-12',
      );
      expect(summary.present, 1);
      expect(summary.absent, 1);
      expect(summary.late, 1);
      expect(summary.leave, 0);
    });
  });

  group('published-exam grouping', () {
    const published = Exam(
      id: 'e1',
      tenantId: 't1',
      name: 'ششماہی امتحان',
      examDate: '2026-12-01',
      totalMarks: 100,
      status: ExamStatus.published,
    );
    const locked = Exam(
      id: 'e2',
      tenantId: 't1',
      name: 'سالانہ امتحان',
      examDate: '2026-06-01',
      totalMarks: 100,
      status: ExamStatus.locked,
    );

    SubjectResult result(String examId, String subject, double marks) =>
        SubjectResult(
          id: '$examId-$subject',
          tenantId: 't1',
          examId: examId,
          studentId: 's1',
          subject: subject,
          marksObtained: marks,
          totalMarks: 50,
        );

    test('groups under published exams, newest first, totals add up', () {
      final grouped = groupResultsByPublishedExam(
        [
          result('e2', 'فقہ', 40),
          result('e1', 'ریاضی', 45),
          result('e1', 'اردو', 35),
        ],
        [published, locked],
      );
      expect(grouped.map((g) => g.exam.id), ['e1', 'e2']);
      expect(grouped.first.totalObtained, 80);
      expect(grouped.first.totalMarks, 100);
      expect(grouped.first.percentage, 80);
    });

    test('draft/unknown exam rows are dropped', () {
      final grouped = groupResultsByPublishedExam(
        [result('e-draft', 'ریاضی', 45), result('e1', 'اردو', 35)],
        [published],
      );
      expect(grouped, hasLength(1));
      expect(grouped.single.subjects.single.subject, 'اردو');
    });
  });
}

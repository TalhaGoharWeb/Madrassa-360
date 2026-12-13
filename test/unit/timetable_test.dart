/// نظام الاوقات — یونٹ ٹیسٹ
/// Timetable unit tests (Phase 15a): time parsing/labels, grid,
/// clash pre-check + server clash mapping, teacher day ordering,
/// slot state, model JSON round-trip.
library;

import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/reports/documents/timetable_document.dart';
import 'package:madrasa_360/core/reports/report_branding.dart';
import 'package:madrasa_360/core/reports/urdu_pdf.dart';
import 'package:madrasa_360/data/models/timetable.dart';

TimetablePeriod _period(String id, int sort, int start, int end,
        {bool isBreak = false}) =>
    TimetablePeriod(
      id: id,
      tenantId: 't1',
      name: 'پیریڈ $id',
      startMinutes: start,
      endMinutes: end,
      sortOrder: sort,
      isBreak: isBreak,
    );

TimetableEntry _entry({
  String classId = 'c1',
  String periodId = 'p1',
  int weekday = 6,
  String subject = 'فقہ',
  String? teacherId,
  String? teacherName,
  String? room,
}) =>
    TimetableEntry(
      id: 'e-$classId-$periodId-$weekday',
      tenantId: 't1',
      classId: classId,
      periodId: periodId,
      weekday: weekday,
      subject: subject,
      teacherId: teacherId,
      teacherName: teacherName,
      room: room,
    );

void main() {
  group('time helpers', () {
    test('parses HH:MM:SS and HH:MM, rejects garbage', () {
      expect(timetableMinutes('08:30:00'), 510);
      expect(timetableMinutes('13:05'), 785);
      expect(timetableMinutes('25:00'), isNull);
      expect(timetableMinutes('abc'), isNull);
      expect(timetableMinutes(null), isNull);
    });

    test('labels carry Urdu day-part', () {
      expect(timetableTimeLabel(8 * 60), '8:00 صبح');
      expect(timetableTimeLabel(12 * 60 + 30), '12:30 دوپہر');
      expect(timetableTimeLabel(13 * 60 + 30), '1:30 دوپہر');
      expect(timetableTimeLabel(18 * 60), '6:00 شام');
      expect(timetableTimeLabel(0), '12:00 صبح');
    });

    test('hhmm round-trip', () {
      expect(timetableHhmm(510), '08:30');
      expect(timetableMinutes(timetableHhmm(785)), 785);
    });
  });

  group('grid + models', () {
    test('grid keys by period|weekday', () {
      final grid = timetableGrid([_entry(), _entry(weekday: 7)]);
      expect(grid['p1|6']?.subject, 'فقہ');
      expect(grid['p1|7'], isNotNull);
      expect(grid['p1|1'], isNull);
    });

    test('period fromJson parses TIME strings', () {
      final p = TimetablePeriod.fromJson({
        'id': 'p1',
        'tenant_id': 't1',
        'name': 'پہلا پیریڈ',
        'start_time': '08:00:00',
        'end_time': '08:45:00',
        'sort_order': 0,
        'is_break': false,
      });
      expect(p.startMinutes, 480);
      expect(p.endMinutes, 525);
      expect(p.toJson()['start_time'], '08:00');
    });

    test('entry fromJson joins teacher name, upsert trims room', () {
      final e = TimetableEntry.fromJson({
        'id': 'e1',
        'tenant_id': 't1',
        'class_id': 'c1',
        'period_id': 'p1',
        'weekday': 6,
        'subject': 'عربی',
        'teacher_id': 'st1',
        'room': ' 3 ',
        'staff': {'name': 'استاد احمد'},
      });
      expect(e.teacherName, 'استاد احمد');
      expect(e.toUpsertJson()['room'], '3');
      expect(_entry(room: '  ').toUpsertJson()['room'], isNull);
    });
  });

  group('clash pre-check', () {
    final existing = [
      _entry(
          classId: 'c2',
          teacherId: 'st1',
          teacherName: 'استاد احمد',
          room: 'کمرہ 3'),
    ];
    const classNames = {'c1': 'جماعت اول', 'c2': 'جماعت دوم'};
    const periodNames = {'p1': 'پہلا پیریڈ'};

    test('same teacher same slot in another class clashes, named', () {
      final msg = timetableClashMessage(
        candidate: _entry(teacherId: 'st1', teacherName: 'استاد احمد'),
        existing: existing,
        classNames: classNames,
        periodNames: periodNames,
      );
      expect(msg, contains('استاد احمد'));
      expect(msg, contains('جماعت دوم'));
    });

    test('same room (case/space-insensitive) clashes', () {
      final msg = timetableClashMessage(
        candidate: _entry(room: ' کمرہ 3 '),
        existing: existing,
        classNames: classNames,
        periodNames: periodNames,
      );
      expect(msg, contains('کمرہ'));
    });

    test('own cell, other day, other period, free teacher: no clash', () {
      expect(
        timetableClashMessage(
          candidate: _entry(classId: 'c2', teacherId: 'st1'),
          existing: existing,
          classNames: classNames,
          periodNames: periodNames,
        ),
        isNull,
      );
      expect(
        timetableClashMessage(
          candidate: _entry(weekday: 7, teacherId: 'st1'),
          existing: existing,
          classNames: classNames,
          periodNames: periodNames,
        ),
        isNull,
      );
      expect(
        timetableClashMessage(
          candidate: _entry(periodId: 'p2', teacherId: 'st1'),
          existing: existing,
          classNames: classNames,
          periodNames: periodNames,
        ),
        isNull,
      );
      expect(
        timetableClashMessage(
          candidate: _entry(teacherId: 'st2', room: 'کمرہ 4'),
          existing: existing,
          classNames: classNames,
          periodNames: periodNames,
        ),
        isNull,
      );
    });

    test('server clash index names map to Urdu, others null', () {
      expect(
        timetableServerClashMessage(
            Exception('duplicate key ux_timetable_teacher_clash')),
        contains('استاد'),
      );
      expect(
        timetableServerClashMessage(
            Exception('duplicate key ux_timetable_room_clash')),
        contains('کمرہ'),
      );
      expect(timetableServerClashMessage(Exception('network')), isNull);
    });
  });

  group('teacher day + slot state', () {
    test('entries period-ordered, other weekdays excluded', () {
      final periods = [
        _period('p2', 1, 525, 570),
        _period('p1', 0, 480, 525),
      ];
      final rows = teacherDayEntries(
        periods: periods,
        entries: [
          _entry(periodId: 'p2'),
          _entry(periodId: 'p1'),
          _entry(periodId: 'p1', weekday: 7),
        ],
        weekday: 6,
      );
      expect(rows.map((r) => r.period.id), ['p1', 'p2']);
    });

    test('slot state done/now/upcoming by clock', () {
      final p = _period('p1', 0, 480, 525);
      expect(timetableSlotState(p, 479), TimetableSlotState.upcoming);
      expect(timetableSlotState(p, 480), TimetableSlotState.now);
      expect(timetableSlotState(p, 524), TimetableSlotState.now);
      expect(timetableSlotState(p, 525), TimetableSlotState.done);
    });
  });

  group('print PDF (smoke, real builder)', () {
    test('class timetable builds non-empty bytes', () async {
      final bytes = await TimetablePdf.build(
        branding: const ReportBranding(
          name: 'Demo Madrassa',
          primary: Color(0xFF0E7C5B),
          secondary: Color(0xFF14532D),
          accent: Color(0xFFF59E0B),
        ),
        urdu: UrduPdf(),
        classLabel: 'جماعت اول',
        periods: [
          _period('p1', 0, 480, 525),
          _period('p2', 1, 525, 555, isBreak: true)
        ],
        entries: [_entry(teacherName: 'استاد احمد', room: '3')],
      );
      expect(bytes.length, greaterThan(1000));
    });

    test('no periods builds honest notice, not a crash', () async {
      final bytes = await TimetablePdf.build(
        branding: const ReportBranding(
          name: 'Demo Madrassa',
          primary: Color(0xFF0E7C5B),
          secondary: Color(0xFF14532D),
          accent: Color(0xFFF59E0B),
        ),
        urdu: UrduPdf(),
        classLabel: 'جماعت اول',
        periods: const [],
        entries: const [],
      );
      expect(bytes.length, greaterThan(500));
    });
  });
}

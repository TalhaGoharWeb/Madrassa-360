/// Phase 13c — academic calendar pure logic: day states (holiday /
/// eid closed, event/exam/ramadan annotated, weekly-off), timing
/// ordering/default, cache round-trip, who-didn't-mark computation,
/// daily-status collapse across timings (dashboard + reports share
/// the semantics), WhatsApp timing naming.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/whatsapp.dart';
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/providers/admin_dashboard_provider.dart';

AcademicCalendar _calendar({
  List<AcademicHoliday> holidays = const [],
  Set<int> weeklyOff = const {},
  List<AttendanceTiming>? timings,
}) {
  return AcademicCalendar(
    tenantId: 't1',
    timings: timings ??
        const [
          AttendanceTiming(
            id: 'asr',
            tenantId: 't1',
            nameUrdu: 'عصر',
            sortOrder: 2,
          ),
          AttendanceTiming(
            id: 'def',
            tenantId: 't1',
            nameUrdu: 'روزانہ',
            sortOrder: 0,
            isDefault: true,
          ),
          AttendanceTiming(
            id: 'fajr',
            tenantId: 't1',
            nameUrdu: 'فجر',
            sortOrder: 1,
          ),
          AttendanceTiming(
            id: 'old',
            tenantId: 't1',
            nameUrdu: 'پرانا',
            sortOrder: 3,
            isActive: false,
          ),
        ],
    holidays: holidays,
    settings: TenantCalendarSettings(
      tenantId: 't1',
      weeklyOffDays: weeklyOff,
    ),
  );
}

void main() {
  group('timings', () {
    test('active timings are sort-ordered, inactive excluded', () {
      final cal = _calendar();
      expect(cal.activeTimings.map((t) => t.id), ['def', 'fajr', 'asr']);
      expect(cal.hasMultipleTimings, isTrue);
      expect(cal.defaultTiming?.id, 'def');
    });

    test('single default timing = legacy behaviour', () {
      final cal = _calendar(timings: const [
        AttendanceTiming(
          id: 'def',
          tenantId: 't1',
          nameUrdu: 'روزانہ',
          isDefault: true,
        ),
      ]);
      expect(cal.hasMultipleTimings, isFalse);
      expect(cal.activeTimings, hasLength(1));
    });

    test('registerKey: default is stable, others key on id', () {
      const def =
          AttendanceTiming(tenantId: 't1', nameUrdu: 'روزانہ', isDefault: true);
      const fajr = AttendanceTiming(id: 'f1', tenantId: 't1', nameUrdu: 'فجر');
      expect(def.registerKey, 'default');
      expect(fajr.registerKey, 'f1');
    });

    test('fallback calendar is one synthetic default register', () {
      final cal = AcademicCalendar.fallback('t9');
      expect(cal.isFallback, isTrue);
      expect(cal.activeTimings, hasLength(1));
      expect(cal.defaultTiming?.id, isNull);
      expect(cal.defaultTiming?.nameUrdu, 'روزانہ');
      expect(cal.isClosed(DateTime(2026, 12, 11)), isFalse);
    });
  });

  group('day states', () {
    final friday = DateTime(2026, 12, 11); // Friday
    final saturday = DateTime(2026, 12, 12);

    test('holiday and eid are closed; event/exam/ramadan annotated', () {
      final cal = _calendar(holidays: [
        AcademicHoliday(
            tenantId: 't1',
            date: friday,
            titleUrdu: 'عید الفطر',
            kind: HolidayKind.eid),
        AcademicHoliday(
            tenantId: 't1',
            date: saturday,
            titleUrdu: 'سالانہ امتحان',
            kind: HolidayKind.exam),
      ]);
      expect(cal.dayState(friday).kind, CalendarDayKind.closedHoliday);
      expect(cal.isClosed(friday), isTrue);
      expect(cal.dayState(saturday).kind, CalendarDayKind.annotated);
      expect(cal.isClosed(saturday), isFalse);
    });

    test('weekly-off closes the weekday; default is none', () {
      expect(_calendar().isClosed(friday), isFalse);
      final cal = _calendar(weeklyOff: {DateTime.friday});
      expect(cal.dayState(friday).kind, CalendarDayKind.weeklyOff);
      expect(cal.isClosed(saturday), isFalse);
    });

    test('holiday title wins over weekly-off label data', () {
      final cal = _calendar(
        weeklyOff: {DateTime.friday},
        holidays: [
          AcademicHoliday(
              tenantId: 't1', date: friday, titleUrdu: 'یومِ آزادی'),
        ],
      );
      final state = cal.dayState(friday);
      expect(state.kind, CalendarDayKind.closedHoliday);
      expect(state.holiday?.titleUrdu, 'یومِ آزادی');
    });

    test('unknown kind code degrades to holiday (closed, safe)', () {
      expect(HolidayKind.fromCode('nonsense'), HolidayKind.holiday);
      expect(HolidayKind.fromCode(null), HolidayKind.holiday);
    });
  });

  group('cache round-trip', () {
    test('timings/holidays/settings survive JSON', () {
      final cal = _calendar(
        weeklyOff: {5},
        holidays: [
          AcademicHoliday(
            id: 'h1',
            tenantId: 't1',
            date: DateTime(2026, 12, 25),
            titleUrdu: 'چھٹی',
          ),
        ],
      );
      final restored = AcademicCalendar.fromCacheJson(cal.toCacheJson());
      expect(restored.fromCache, isTrue);
      expect(restored.timings, hasLength(4));
      expect(restored.defaultTiming?.id, 'def');
      expect(restored.holidays.single.titleUrdu, 'چھٹی');
      expect(restored.settings.weeklyOffDays, {5});
      expect(restored.isClosed(DateTime(2026, 12, 25)), isTrue);
    });
  });

  group('who-didnt-mark computation', () {
    test('class × timing grid with legacy null timing → default', () {
      final cal = _calendar();
      final rows = computeWhoDidntMark(
        classes: const [
          CalendarClassRef(id: 'c1', name: 'اول', studentCount: 10),
          CalendarClassRef(id: 'c2', name: 'دوم', studentCount: 8),
        ],
        activeTimings: cal.activeTimings,
        summaries: const [
          // Legacy row (null timing) counts toward the default.
          RegisterSummary(
              classId: 'c1',
              markedCount: 10,
              presentCount: 9,
              absentCount: 1,
              teacherId: 'u1'),
          RegisterSummary(
              classId: 'c1',
              timingId: 'fajr',
              markedCount: 10,
              presentCount: 10,
              teacherId: 'u2'),
        ],
        markerNames: const {'u1': 'استاد احمد'},
      );
      expect(rows, hasLength(6)); // 2 classes × 3 active timings
      final c1Default =
          rows.firstWhere((r) => r.classRef.id == 'c1' && r.timing.id == 'def');
      expect(c1Default.isMarked, isTrue);
      expect(c1Default.markerName, 'استاد احمد');
      final c1Asr =
          rows.firstWhere((r) => r.classRef.id == 'c1' && r.timing.id == 'asr');
      expect(c1Asr.isMarked, isFalse);
      expect(rows.where((r) => r.isMarked), hasLength(2));
    });
  });

  group('daily collapse across timings', () {
    test('present in any timing = present today', () {
      expect(
          collapseDailyStatus(['absent', 'present']), AttendanceStatus.present);
      expect(collapseDailyStatus(['late', 'absent']), AttendanceStatus.present);
    });

    test('absent beats leave; leave alone stays leave; empty null', () {
      expect(collapseDailyStatus(['leave', 'absent']), AttendanceStatus.absent);
      expect(collapseDailyStatus(['leave', 'leave']), AttendanceStatus.leave);
      expect(collapseDailyStatus(const []), isNull);
    });

    test('dashboard aggregate never double-counts a student', () {
      final counts = aggregateTodayAttendance([
        {'student_id': 's1', 'status': 'present'}, // Fajr
        {'student_id': 's1', 'status': 'absent'}, // Asr
        {'student_id': 's1', 'status': 'present'}, // Maghrib
        {'student_id': 's2', 'status': 'absent'},
        {'student_id': 's2', 'status': 'absent'},
        {'student_id': 's3', 'status': 'leave'},
      ]);
      expect(counts.present, 1);
      expect(counts.absent, 1);
      expect(counts.leave, 1);
    });
  });

  group('whatsapp absence timing label', () {
    test('single-register message is unchanged (no timing named)', () {
      final msg = absenceMessage(studentName: 'احمد', dateLabel: 'جمعہ');
      expect(msg, contains('حاضر نہیں ہوئے'));
      expect(msg, isNot(contains('حاضری میں')));
    });

    test('timing is named when provided', () {
      final msg = absenceMessage(
        studentName: 'احمد',
        dateLabel: 'جمعہ',
        timingLabel: 'عصر',
      );
      expect(msg, contains('عصر کی حاضری میں'));
    });
  });
}

import 'package:madrasa_360/data/models/attendance_status.dart';

/// Phase 13c — academic calendar + per-timing attendance models.
///
/// A tenant may run several named daily registers (timings), e.g.
/// فجر / عصر / مغرب. One timing is the default («روزانہ» at
/// backfill); a tenant that never adds another timing sees exactly
/// the legacy single-register behaviour. Closed days (holiday/eid
/// entries and configured weekly-off weekdays) are stored as
/// holidays — never as a day full of absences.

/// One named daily register.
class AttendanceTiming {
  const AttendanceTiming({
    this.id,
    required this.tenantId,
    required this.nameUrdu,
    this.nameEn,
    this.sortOrder = 0,
    this.isActive = true,
    this.isDefault = false,
  });

  /// Null only for the synthetic offline fallback default (the server
  /// fills the real default timing when such a register syncs).
  final String? id;
  final String tenantId;
  final String nameUrdu;
  final String? nameEn;
  final int sortOrder;
  final bool isActive;
  final bool isDefault;

  String get label => nameUrdu;

  /// Stable key for deterministic local record ids: the default
  /// register is always 'default' (so a device that could not load
  /// the calendar and a device that could still mint the same row id
  /// for the same student/date), other timings key on their id.
  String get registerKey => isDefault ? 'default' : (id ?? 'default');

  factory AttendanceTiming.fromJson(Map<String, dynamic> json) {
    return AttendanceTiming(
      id: json['id'] as String?,
      tenantId: json['tenant_id'] as String? ?? '',
      nameUrdu: json['name_urdu'] as String? ?? 'روزانہ',
      nameEn: json['name_en'] as String?,
      sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
      isActive: json['is_active'] as bool? ?? true,
      isDefault: json['is_default'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'tenant_id': tenantId,
        'name_urdu': nameUrdu,
        'name_en': nameEn,
        'sort_order': sortOrder,
        'is_active': isActive,
        'is_default': isDefault,
      };

  AttendanceTiming copyWith({
    String? nameUrdu,
    String? nameEn,
    int? sortOrder,
    bool? isActive,
  }) {
    return AttendanceTiming(
      id: id,
      tenantId: tenantId,
      nameUrdu: nameUrdu ?? this.nameUrdu,
      nameEn: nameEn ?? this.nameEn,
      sortOrder: sortOrder ?? this.sortOrder,
      isActive: isActive ?? this.isActive,
      isDefault: isDefault,
    );
  }
}

/// Kind of a special calendar date. [holiday] and [eid] are CLOSED
/// days (no register expected); [event], [exam] and [ramadan] are
/// annotated days where attendance is still marked.
enum HolidayKind {
  holiday('holiday', 'چھٹی', true),
  eid('eid', 'عید', true),
  event('event', 'تقریب', false),
  exam('exam', 'امتحان', false),
  ramadan('ramadan', 'رمضان', false);

  const HolidayKind(this.code, this.labelUrdu, this.isClosed);

  final String code;
  final String labelUrdu;
  final bool isClosed;

  static HolidayKind fromCode(String? code) {
    for (final kind in HolidayKind.values) {
      if (kind.code == code) return kind;
    }
    return HolidayKind.holiday;
  }
}

/// One special date in the academic calendar.
class AcademicHoliday {
  const AcademicHoliday({
    this.id,
    required this.tenantId,
    required this.date,
    required this.titleUrdu,
    this.kind = HolidayKind.holiday,
  });

  final String? id;
  final String tenantId;

  /// Date-only (local midnight).
  final DateTime date;
  final String titleUrdu;
  final HolidayKind kind;

  bool get isClosed => kind.isClosed;

  factory AcademicHoliday.fromJson(Map<String, dynamic> json) {
    return AcademicHoliday(
      id: json['id'] as String?,
      tenantId: json['tenant_id'] as String? ?? '',
      date: parseCalendarDate(json['holiday_date'] as String? ?? ''),
      titleUrdu: json['title_urdu'] as String? ?? '',
      kind: HolidayKind.fromCode(json['kind'] as String?),
    );
  }

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'tenant_id': tenantId,
        'holiday_date': calendarDateKey(date),
        'title_urdu': titleUrdu,
        'kind': kind.code,
      };
}

/// Weekly-off weekdays + academic session (tenant_calendar_settings).
class TenantCalendarSettings {
  const TenantCalendarSettings({
    required this.tenantId,
    this.weeklyOffDays = const {},
    this.sessionName,
    this.sessionStart,
    this.sessionEnd,
  });

  final String tenantId;

  /// ISO weekday numbers: Monday=1 … Sunday=7 (DateTime.weekday).
  /// Empty (the default) means no weekly off — legacy behaviour.
  final Set<int> weeklyOffDays;
  final String? sessionName;
  final DateTime? sessionStart;
  final DateTime? sessionEnd;

  bool isWeeklyOff(DateTime date) => weeklyOffDays.contains(date.weekday);

  factory TenantCalendarSettings.fromJson(Map<String, dynamic> json) {
    final rawDays = json['weekly_off_days'];
    return TenantCalendarSettings(
      tenantId: json['tenant_id'] as String? ?? '',
      weeklyOffDays: rawDays is List
          ? rawDays
              .map((e) => (e as num).toInt())
              .where((d) => d >= 1 && d <= 7)
              .toSet()
          : const {},
      sessionName: json['session_name'] as String?,
      sessionStart: json['session_start'] == null
          ? null
          : parseCalendarDate(json['session_start'] as String),
      sessionEnd: json['session_end'] == null
          ? null
          : parseCalendarDate(json['session_end'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'weekly_off_days': weeklyOffDays.toList()..sort(),
        'session_name': sessionName,
        'session_start':
            sessionStart == null ? null : calendarDateKey(sessionStart!),
        'session_end': sessionEnd == null ? null : calendarDateKey(sessionEnd!),
      };

  TenantCalendarSettings copyWith({
    Set<int>? weeklyOffDays,
    String? sessionName,
    DateTime? sessionStart,
    DateTime? sessionEnd,
    bool clearSessionName = false,
    bool clearSessionStart = false,
    bool clearSessionEnd = false,
  }) {
    return TenantCalendarSettings(
      tenantId: tenantId,
      weeklyOffDays: weeklyOffDays ?? this.weeklyOffDays,
      sessionName: clearSessionName ? null : (sessionName ?? this.sessionName),
      sessionStart:
          clearSessionStart ? null : (sessionStart ?? this.sessionStart),
      sessionEnd: clearSessionEnd ? null : (sessionEnd ?? this.sessionEnd),
    );
  }
}

/// What a given date is, calendar-wise.
enum CalendarDayKind {
  /// Ordinary teaching day.
  open,

  /// Closed by a holiday/eid entry.
  closedHoliday,

  /// Closed by the weekly-off configuration.
  weeklyOff,

  /// Annotated (event/exam/ramadan) but attendance is still marked.
  annotated,
}

class CalendarDayState {
  const CalendarDayState(this.kind, [this.holiday]);

  final CalendarDayKind kind;
  final AcademicHoliday? holiday;

  bool get isClosed =>
      kind == CalendarDayKind.closedHoliday ||
      kind == CalendarDayKind.weeklyOff;
}

/// The tenant's whole calendar config as loaded (remote or cache).
class AcademicCalendar {
  const AcademicCalendar({
    required this.tenantId,
    required this.timings,
    required this.holidays,
    required this.settings,
    this.fromCache = false,
    this.isFallback = false,
  });

  final String tenantId;
  final List<AttendanceTiming> timings;
  final List<AcademicHoliday> holidays;
  final TenantCalendarSettings settings;

  /// True when served from the local cache because the remote load
  /// failed (offline). The UI says so honestly.
  final bool fromCache;

  /// True when neither remote nor cache was available: a synthetic
  /// single default register keeps legacy attendance working offline;
  /// the server fills the real default timing on sync.
  final bool isFallback;

  factory AcademicCalendar.fallback(String tenantId) {
    return AcademicCalendar(
      tenantId: tenantId,
      timings: [
        AttendanceTiming(
          tenantId: tenantId,
          nameUrdu: 'روزانہ',
          nameEn: 'Daily',
          isDefault: true,
        ),
      ],
      holidays: const [],
      settings: TenantCalendarSettings(tenantId: tenantId),
      isFallback: true,
    );
  }

  /// Active timings in display order.
  List<AttendanceTiming> get activeTimings {
    final active = timings.where((t) => t.isActive).toList()
      ..sort((a, b) {
        final byOrder = a.sortOrder.compareTo(b.sortOrder);
        return byOrder != 0 ? byOrder : a.nameUrdu.compareTo(b.nameUrdu);
      });
    return active;
  }

  /// All timings (management screen) in display order.
  List<AttendanceTiming> get sortedTimings {
    final all = [...timings]..sort((a, b) {
        final byOrder = a.sortOrder.compareTo(b.sortOrder);
        return byOrder != 0 ? byOrder : a.nameUrdu.compareTo(b.nameUrdu);
      });
    return all;
  }

  AttendanceTiming? get defaultTiming {
    for (final t in timings) {
      if (t.isDefault) return t;
    }
    final active = activeTimings;
    return active.isEmpty ? null : active.first;
  }

  bool get hasMultipleTimings => activeTimings.length > 1;

  AcademicHoliday? holidayOn(DateTime date) {
    final key = calendarDateKey(date);
    for (final h in holidays) {
      if (calendarDateKey(h.date) == key) return h;
    }
    return null;
  }

  CalendarDayState dayState(DateTime date) {
    final holiday = holidayOn(date);
    if (holiday != null && holiday.isClosed) {
      return CalendarDayState(CalendarDayKind.closedHoliday, holiday);
    }
    if (settings.isWeeklyOff(date)) {
      return CalendarDayState(CalendarDayKind.weeklyOff, holiday);
    }
    if (holiday != null) {
      return CalendarDayState(CalendarDayKind.annotated, holiday);
    }
    return const CalendarDayState(CalendarDayKind.open);
  }

  bool isClosed(DateTime date) => dayState(date).isClosed;

  Map<String, dynamic> toCacheJson() => {
        'tenant_id': tenantId,
        'timings': timings.map((t) => t.toJson()).toList(),
        'holidays': holidays.map((h) => h.toJson()).toList(),
        'settings': settings.toJson(),
      };

  factory AcademicCalendar.fromCacheJson(Map<String, dynamic> json) {
    final tenantId = json['tenant_id'] as String? ?? '';
    List<Map<String, dynamic>> rows(String key) {
      final raw = json[key];
      if (raw is! List) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }

    final rawSettings = json['settings'];
    return AcademicCalendar(
      tenantId: tenantId,
      timings: rows('timings').map(AttendanceTiming.fromJson).toList(),
      holidays: rows('holidays').map(AcademicHoliday.fromJson).toList(),
      settings: rawSettings is Map
          ? TenantCalendarSettings.fromJson(
              Map<String, dynamic>.from(rawSettings))
          : TenantCalendarSettings(tenantId: tenantId),
      fromCache: true,
    );
  }
}

/// `yyyy-MM-dd` key for a date (local).
String calendarDateKey(DateTime date) {
  final y = date.year.toString().padLeft(4, '0');
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Parse a `yyyy-MM-dd` date (tolerates a full ISO timestamp).
DateTime parseCalendarDate(String value) {
  final datePart = value.split('T').first;
  final parts = datePart.split('-');
  if (parts.length != 3) return DateTime.now();
  return DateTime(
    int.tryParse(parts[0]) ?? DateTime.now().year,
    int.tryParse(parts[1]) ?? 1,
    int.tryParse(parts[2]) ?? 1,
  );
}

/// Urdu weekday names indexed by ISO weekday (Mon=1 … Sun=7).
const Map<int, String> urduWeekdayNames = {
  1: 'پیر',
  2: 'منگل',
  3: 'بدھ',
  4: 'جمعرات',
  5: 'جمعہ',
  6: 'ہفتہ',
  7: 'اتوار',
};

/// One-tap timing presets offered by the management screen.
const List<({String urdu, String en})> attendanceTimingPresets = [
  (urdu: 'فجر', en: 'Fajr'),
  (urdu: 'ظہر', en: 'Zuhr'),
  (urdu: 'عصر', en: 'Asr'),
  (urdu: 'مغرب', en: 'Maghrib'),
  (urdu: 'عشاء', en: 'Isha'),
];

/// Saved-register summary for one (class, timing) on one date, built
/// from actual attendance rows — roster presence alone never counts
/// as "marked" (the register defaults everyone to present in the UI).
class RegisterSummary {
  const RegisterSummary({
    required this.classId,
    this.timingId,
    this.markedCount = 0,
    this.presentCount = 0,
    this.absentCount = 0,
    this.leaveCount = 0,
    this.teacherId,
  });

  final String classId;

  /// Null = legacy/default register rows that predate timings.
  final String? timingId;
  final int markedCount;
  final int presentCount;
  final int absentCount;
  final int leaveCount;

  /// teacher_id recorded on the register rows, when present.
  final String? teacherId;

  bool get isMarked => markedCount > 0;
}

/// A class as the who-didn't-mark view needs it.
class CalendarClassRef {
  const CalendarClassRef({
    required this.id,
    required this.name,
    this.darjaName,
    this.studentCount = 0,
  });

  final String id;
  final String name;
  final String? darjaName;
  final int studentCount;

  String get label =>
      darjaName == null || darjaName!.isEmpty ? name : '$darjaName — $name';
}

/// One cell of the class × timing grid.
class WhoDidntMarkRow {
  const WhoDidntMarkRow({
    required this.classRef,
    required this.timing,
    this.summary,
    this.markerName,
  });

  final CalendarClassRef classRef;
  final AttendanceTiming timing;
  final RegisterSummary? summary;

  /// Resolved display name of the marker, when available.
  final String? markerName;

  bool get isMarked => summary?.isMarked ?? false;
}

/// Pure computation of the class × timing marked/unmarked grid.
///
/// A summary with a null timingId (legacy rows) counts toward the
/// default timing. Summaries for inactive timings are ignored here
/// (history stays in reports; the daily grid is about today's duty).
List<WhoDidntMarkRow> computeWhoDidntMark({
  required List<CalendarClassRef> classes,
  required List<AttendanceTiming> activeTimings,
  required List<RegisterSummary> summaries,
  Map<String, String> markerNames = const {},
}) {
  String? defaultTimingId;
  for (final t in activeTimings) {
    if (t.isDefault) defaultTimingId = t.id;
  }
  final byKey = <String, RegisterSummary>{};
  for (final s in summaries) {
    final timingId = s.timingId ?? defaultTimingId;
    byKey['${s.classId}|$timingId'] = s;
  }
  return [
    for (final classRef in classes)
      for (final timing in activeTimings)
        WhoDidntMarkRow(
          classRef: classRef,
          timing: timing,
          summary: byKey['${classRef.id}|${timing.id}'],
          markerName:
              markerNames[byKey['${classRef.id}|${timing.id}']?.teacherId],
        ),
  ];
}

/// Collapse one student's marks across timings into ONE daily status,
/// so dashboards/reports never double-count a student who appears in
/// the Fajr, Asr and Maghrib registers.
///
/// Semantics (documented choice, Phase 13c): "present today" means
/// present (or late) in ANY timing; failing that, absent in any
/// timing; failing that, on leave. A student present at Fajr but
/// absent at Asr therefore counts present in the daily summary,
/// while the Asr register and its WhatsApp absence queue still show
/// the Asr absence. Returns null for no marks.
AttendanceStatus? collapseDailyStatus(Iterable<String> statusCodes) {
  var sawAbsent = false;
  var sawLeave = false;
  for (final code in statusCodes) {
    switch (code) {
      case 'present':
      case 'late':
        return AttendanceStatus.present;
      case 'absent':
        sawAbsent = true;
      case 'leave':
        sawLeave = true;
    }
  }
  if (sawAbsent) return AttendanceStatus.absent;
  if (sawLeave) return AttendanceStatus.leave;
  return null;
}

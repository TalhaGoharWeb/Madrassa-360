/// نظام الاوقات — ماڈلز
/// Timetable models (Phase 15a, migration 075). Periods are the
/// madrasa's daily routine slots, independent of attendance
/// timings (068): a timing is a register, a period is a lesson.
/// Weekday is ISO 1=Monday…7=Sunday (Dart [DateTime.weekday]);
/// display order starts Saturday (madrasa week).
library;

import '../../core/utils/json_parse.dart';

/// Urdu weekday names keyed by ISO weekday.
const Map<int, String> timetableWeekdayUrdu = {
  1: 'پیر',
  2: 'منگل',
  3: 'بدھ',
  4: 'جمعرات',
  5: 'جمعہ',
  6: 'ہفتہ',
  7: 'اتوار',
};

/// Display order: Saturday first (madrasa week), Friday last.
const List<int> timetableWeekdayOrder = [6, 7, 1, 2, 3, 4, 5];

/// Subject presets for the cell editor (free text stays possible).
const List<String> timetableSubjectPresets = [
  'قرآن',
  'حفظ',
  'ناظرہ',
  'حدیث',
  'فقہ',
  'عربی',
  'اردو',
  'ریاضی',
  'انگریزی',
];

/// "08:30:00" / "08:30" → minutes since midnight. Null when the
/// stored value cannot be parsed (never guessed).
int? timetableMinutes(String? hhmm) {
  if (hhmm == null) return null;
  final parts = hhmm.split(':');
  if (parts.length < 2) return null;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
    return null;
  }
  return h * 60 + m;
}

/// Minutes since midnight → "08:30" (DB TIME payload).
String timetableHhmm(int minutes) {
  final h = (minutes ~/ 60).toString().padLeft(2, '0');
  final m = (minutes % 60).toString().padLeft(2, '0');
  return '$h:$m';
}

/// Minutes → readable Urdu time label, e.g. «8:00 صبح», «1:30 دوپہر».
String timetableTimeLabel(int minutes) {
  final h24 = minutes ~/ 60;
  final m = minutes % 60;
  final period = h24 < 12
      ? 'صبح'
      : h24 < 17
          ? 'دوپہر'
          : h24 < 20
              ? 'شام'
              : 'رات';
  var h12 = h24 % 12;
  if (h12 == 0) h12 = 12;
  return '$h12:${m.toString().padLeft(2, '0')} $period';
}

/// One routine slot (lesson or break).
class TimetablePeriod {
  final String id;
  final String tenantId;
  final String name;

  /// Minutes since midnight.
  final int startMinutes;
  final int endMinutes;
  final int sortOrder;
  final bool isBreak;

  const TimetablePeriod({
    required this.id,
    required this.tenantId,
    required this.name,
    required this.startMinutes,
    required this.endMinutes,
    this.sortOrder = 0,
    this.isBreak = false,
  });

  factory TimetablePeriod.fromJson(Map<String, dynamic> j) => TimetablePeriod(
        id: jsonString(j['id']),
        tenantId: jsonString(j['tenant_id']),
        name: jsonString(j['name']),
        startMinutes: timetableMinutes(jsonStringOrNull(j['start_time'])) ?? 0,
        endMinutes: timetableMinutes(jsonStringOrNull(j['end_time'])) ?? 0,
        sortOrder: jsonInt(j['sort_order'], 0),
        isBreak: jsonBool(j['is_break'], false),
      );

  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'name': name,
        'start_time': timetableHhmm(startMinutes),
        'end_time': timetableHhmm(endMinutes),
        'sort_order': sortOrder,
        'is_break': isBreak,
      };

  String get timeRangeLabel =>
      '${timetableTimeLabel(startMinutes)} — ${timetableTimeLabel(endMinutes)}';

  /// True when [nowMinutes] falls inside this period.
  bool containsMinute(int nowMinutes) =>
      nowMinutes >= startMinutes && nowMinutes < endMinutes;

  TimetablePeriod copyWith({
    String? name,
    int? startMinutes,
    int? endMinutes,
    int? sortOrder,
    bool? isBreak,
  }) =>
      TimetablePeriod(
        id: id,
        tenantId: tenantId,
        name: name ?? this.name,
        startMinutes: startMinutes ?? this.startMinutes,
        endMinutes: endMinutes ?? this.endMinutes,
        sortOrder: sortOrder ?? this.sortOrder,
        isBreak: isBreak ?? this.isBreak,
      );
}

/// One class's lesson in one period on one weekday.
class TimetableEntry {
  final String id;
  final String tenantId;
  final String classId;
  final String periodId;
  final int weekday;
  final String subject;
  final String? teacherId;
  final String? teacherName;
  final String? room;

  const TimetableEntry({
    required this.id,
    required this.tenantId,
    required this.classId,
    required this.periodId,
    required this.weekday,
    required this.subject,
    this.teacherId,
    this.teacherName,
    this.room,
  });

  factory TimetableEntry.fromJson(Map<String, dynamic> j) {
    final staff = j['staff'];
    return TimetableEntry(
      id: jsonString(j['id']),
      tenantId: jsonString(j['tenant_id']),
      classId: jsonString(j['class_id']),
      periodId: jsonString(j['period_id']),
      weekday: jsonInt(j['weekday'], 1),
      subject: jsonString(j['subject']),
      teacherId: jsonStringOrNull(j['teacher_id']),
      teacherName: staff is Map ? jsonStringOrNull(staff['name']) : null,
      room: jsonStringOrNull(j['room']),
    );
  }

  /// Upsert payload on UNIQUE(tenant_id, class_id, period_id,
  /// weekday) — idempotent cell save.
  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'class_id': classId,
        'period_id': periodId,
        'weekday': weekday,
        'subject': subject,
        'teacher_id': teacherId,
        'room': (room == null || room!.trim().isEmpty) ? null : room!.trim(),
      };

  TimetableEntry copyWith({
    String? classId,
    int? weekday,
    String? subject,
    String? teacherId,
    String? teacherName,
    String? room,
  }) =>
      TimetableEntry(
        id: id,
        tenantId: tenantId,
        classId: classId ?? this.classId,
        periodId: periodId,
        weekday: weekday ?? this.weekday,
        subject: subject ?? this.subject,
        teacherId: teacherId ?? this.teacherId,
        teacherName: teacherName ?? this.teacherName,
        room: room ?? this.room,
      );
}

/// A staff row for the teacher picker.
class TimetableTeacher {
  final String id;
  final String name;
  final String? designation;

  const TimetableTeacher({
    required this.id,
    required this.name,
    this.designation,
  });

  factory TimetableTeacher.fromJson(Map<String, dynamic> j) => TimetableTeacher(
        id: jsonString(j['id']),
        name: jsonString(j['name']),
        designation: jsonStringOrNull(j['designation']),
      );
}

/// Grid lookup: entries keyed 'periodId|weekday'.
Map<String, TimetableEntry> timetableGrid(List<TimetableEntry> entries) => {
      for (final e in entries) '${e.periodId}|${e.weekday}': e,
    };

/// Client-side clash pre-check (the DB partial unique indexes are
/// the enforcement; this gives the editor an instant, named
/// message before saving). Returns an Urdu clash description or
/// null. [candidate] replaces any existing entry in its own cell.
String? timetableClashMessage({
  required TimetableEntry candidate,
  required List<TimetableEntry> existing,
  required Map<String, String> classNames,
  required Map<String, String> periodNames,
}) {
  for (final e in existing) {
    if (e.periodId != candidate.periodId ||
        e.weekday != candidate.weekday ||
        e.classId == candidate.classId) {
      continue;
    }
    final where =
        '${periodNames[candidate.periodId] ?? 'اسی پیریڈ'}، ${timetableWeekdayUrdu[candidate.weekday]}';
    final otherClass = classNames[e.classId] ?? 'ایک اور جماعت';
    if (candidate.teacherId != null && e.teacherId == candidate.teacherId) {
      final who = candidate.teacherName ?? e.teacherName ?? 'یہ استاد';
      return '$who $where میں پہلے ہی $otherClass میں پڑھا رہے ہیں';
    }
    final room = candidate.room?.trim().toLowerCase();
    if (room != null &&
        room.isNotEmpty &&
        e.room?.trim().toLowerCase() == room) {
      return 'کمرہ ${candidate.room!.trim()} $where میں پہلے ہی $otherClass کے استعمال میں ہے';
    }
  }
  return null;
}

/// Maps a server unique-violation to a clear Urdu clash message.
/// The index names come from migration 075; anything else returns
/// null so the caller shows its generic honest error.
String? timetableServerClashMessage(Object error) {
  final s = error.toString();
  if (s.contains('ux_timetable_teacher_clash')) {
    return 'یہ استاد اسی پیریڈ اور دن میں ایک اور جماعت میں پڑھا رہے ہیں — استاد یا پیریڈ بدلیں';
  }
  if (s.contains('ux_timetable_room_clash')) {
    return 'یہ کمرہ اسی پیریڈ اور دن میں ایک اور جماعت کے استعمال میں ہے — کمرہ یا پیریڈ بدلیں';
  }
  return null;
}

/// Today's entries for one teacher, period-ordered. Breaks carry
/// no entries, so nothing to filter.
List<({TimetablePeriod period, TimetableEntry entry})> teacherDayEntries({
  required List<TimetablePeriod> periods,
  required List<TimetableEntry> entries,
  required int weekday,
}) {
  final byId = {for (final p in periods) p.id: p};
  final rows = <({TimetablePeriod period, TimetableEntry entry})>[
    for (final e in entries)
      if (e.weekday == weekday && byId[e.periodId] != null)
        (period: byId[e.periodId]!, entry: e),
  ];
  rows.sort((a, b) {
    final c = a.period.sortOrder.compareTo(b.period.sortOrder);
    return c != 0 ? c : a.period.startMinutes.compareTo(b.period.startMinutes);
  });
  return rows;
}

/// Current/next period state for dashboard + teacher view.
enum TimetableSlotState { done, now, upcoming }

TimetableSlotState timetableSlotState(
  TimetablePeriod period,
  int nowMinutes,
) {
  if (period.containsMinute(nowMinutes)) return TimetableSlotState.now;
  return nowMinutes >= period.endMinutes
      ? TimetableSlotState.done
      : TimetableSlotState.upcoming;
}

/// آج کا شیڈول — role day-schedule data (v3).
///
/// Pure-data providers mapping REAL provider rows to [DayScheduleEvent]s
/// for the [DayTimeline] widget. An empty list means the role genuinely has
/// no schedule data today — the dashboard then shows the honest empty
/// state. Nothing here invents rows.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/observability/app_logger.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/date_utils.dart' as app_date;
import '../core/utils/money_format.dart';
import 'announcement_provider.dart';
import 'attendance_provider.dart';
import 'dashboard_data_provider.dart';
import 'fee_provider.dart';
import '../data/models/timetable.dart';
import 'result_provider.dart';
import 'teacher_portal_provider.dart';
import 'timetable_provider.dart';

/// Schedule state of one event: done (✓), now (● pulsing), upcoming (○).
enum DayScheduleState { done, now, upcoming }

/// One schedule event — pure data, rendered by [DayTimeline].
class DayScheduleEvent {
  /// Urdu title, e.g. 'حاضری — جماعت پنجم'.
  final String title;

  /// Optional supporting line.
  final String? subtitle;

  /// Optional time label. Null when the source data carries no real time —
  /// callers must never fabricate one.
  final String? timeLabel;

  final DayScheduleState state;

  const DayScheduleEvent({
    required this.title,
    this.subtitle,
    this.timeLabel,
    this.state = DayScheduleState.upcoming,
  });
}

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Orders events done → now → upcoming, and promotes the first pending
/// event to [DayScheduleState.now] so the timeline always has a focal
/// "happening now" row when anything is still open.
List<DayScheduleEvent> _orderEvents(List<DayScheduleEvent> events) {
  final done = events.where((e) => e.state == DayScheduleState.done).toList();
  final pending =
      events.where((e) => e.state != DayScheduleState.done).toList();
  final ordered = <DayScheduleEvent>[...done];
  for (var i = 0; i < pending.length; i++) {
    final e = pending[i];
    ordered.add(i == 0
        ? DayScheduleEvent(
            title: e.title,
            subtitle: e.subtitle,
            timeLabel: e.timeLabel,
            state: DayScheduleState.now,
          )
        : e);
  }
  return ordered;
}

// ─────────────────────────────────────────────────────────────
// Teacher: today's attendance per assigned class.
// ─────────────────────────────────────────────────────────────

/// One event per assigned class: attendance marked today → done,
/// otherwise upcoming. Phase 13c: "marked" means saved register rows
/// exist in ANY timing (the roster alone is always non-empty and
/// proved nothing); the student count collapses across timings.
final teacherDayScheduleProvider =
    FutureProvider<List<DayScheduleEvent>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];

  // Phase 15a: today's timetable periods for this teacher come
  // first, with real times and real done/now/upcoming state.
  // Failure or no staff link contributes nothing — attendance
  // events below still show.
  final timetableEvents = <DayScheduleEvent>[];
  // PERF (dashboard medium): timetable and assignments are
  // independent — start both before awaiting either.
  final assignmentsFuture = ref.watch(teacherAssignmentsProvider.future);
  try {
    final mine = await ref.watch(myTimetableProvider.future);
    if (mine.hasStaffLink) {
      final now = DateTime.now();
      final rows = teacherDayEntries(
        periods: mine.periods,
        entries: mine.entries,
        weekday: now.weekday,
      );
      for (final row in rows) {
        final slot = timetableSlotState(row.period, now.hour * 60 + now.minute);
        timetableEvents.add(DayScheduleEvent(
          title: '${row.entry.subject} — ${row.period.name}',
          subtitle: [
            mine.classNames[row.entry.classId],
            if (row.entry.room != null && row.entry.room!.trim().isNotEmpty)
              'کمرہ ${row.entry.room!.trim()}',
          ].whereType<String>().join(' • '),
          timeLabel: row.period.timeRangeLabel,
          state: switch (slot) {
            TimetableSlotState.done => DayScheduleState.done,
            TimetableSlotState.now => DayScheduleState.now,
            TimetableSlotState.upcoming => DayScheduleState.upcoming,
          },
        ));
      }
    }
  } catch (e) {
    // Deliberate fallback: timetable unavailable (offline/pre-075
    // server) — schedule falls back to attendance events only.
    AppLogger().warning('teacherDaySchedule timetable unavailable', error: e);
  }

  final assignments = await assignmentsFuture;
  if (assignments.isEmpty) return timetableEvents;
  final today = DateTime.now();
  final repo = ref.watch(attendanceRepositoryProvider);
  final classIds = [for (final a in assignments) a.classId];
  final markedIds = await repo.getMarkedClassIds(
    classIds: classIds,
    date: today,
    tenantId: tenantId,
  );
  // PERF-H4: one batched counts query for every marked class —
  // previously one getDailyStatusCounts() call per class.
  final countsByClass = markedIds.isEmpty
      ? const <String, ({int present, int absent, int leave})>{}
      : await repo.getDailyStatusCountsByClass(
          classIds: markedIds.toList(),
          date: today,
          tenantId: tenantId,
        );
  final events = <DayScheduleEvent>[];
  for (final a in assignments) {
    final done = markedIds.contains(a.classId);
    var subtitle = 'حاضری درج کرنا باقی ہے';
    if (done) {
      final counts =
          countsByClass[a.classId] ?? (present: 0, absent: 0, leave: 0);
      final students = counts.present + counts.absent + counts.leave;
      subtitle = '$students طلبہ کی حاضری درج ہو گئی';
    }
    events.add(DayScheduleEvent(
      title: 'حاضری — ${a.className}',
      subtitle: subtitle,
      state: done ? DayScheduleState.done : DayScheduleState.upcoming,
    ));
  }
  if (timetableEvents.isEmpty) return _orderEvents(events);
  // Timetable states are real clock states — keep them, attendance
  // follows. Done first, then now, then upcoming (stable).
  final all = [...timetableEvents, ...events];
  int rank(DayScheduleState st) => switch (st) {
        DayScheduleState.done => 0,
        DayScheduleState.now => 1,
        DayScheduleState.upcoming => 2,
      };
  final indexed = [for (var i = 0; i < all.length; i++) (i, all[i])];
  indexed.sort((a, b) {
    final c = rank(a.$2.state).compareTo(rank(b.$2.state));
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
});

// ─────────────────────────────────────────────────────────────
// Accountant: today's collection + outstanding dues.
// ─────────────────────────────────────────────────────────────

/// Today's fee collection (done when > 0) plus outstanding dues
/// (upcoming). Real rows from [todayCollectionProvider] and
/// [feeSummaryProvider].
final accountantDayScheduleProvider =
    FutureProvider<List<DayScheduleEvent>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  // NOTE (sibling perf-agent refactor, 2026-10-03): todayCollectionProvider
  // is now Provider<AsyncValue<double>>; read synchronously like the
  // dashboard call sites do.
  final collected = ref.watch(todayCollectionProvider).valueOrNull ?? 0.0;
  final summary = await ref.watch(feeSummaryProvider.future);
  final events = <DayScheduleEvent>[
    DayScheduleEvent(
      title: 'آج کی وصولی',
      subtitle: collected > 0
          ? '${formatPK(collected)} وصول ہو چکے'
          : 'ابھی کوئی وصولی نہیں ہوئی',
      state: collected > 0 ? DayScheduleState.done : DayScheduleState.upcoming,
    ),
  ];
  if (summary.pendingCount > 0) {
    events.add(DayScheduleEvent(
      title: 'بقایا فیس کی وصولی',
      subtitle:
          '${summary.pendingCount} فیس بقایا ہے — ${formatPK(summary.totalDue)}',
      state: DayScheduleState.upcoming,
    ));
  }
  return _orderEvents(events);
});

// ─────────────────────────────────────────────────────────────
// Exam: upcoming exams by date.
// ─────────────────────────────────────────────────────────────

/// Next exams sorted by [Exam.examDate]: past → done, today → now,
/// future → upcoming. Real rows from [allExamsProvider].
final examDayScheduleProvider =
    FutureProvider<List<DayScheduleEvent>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final exams = await ref.watch(allExamsProvider.future);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final dated = <({DateTime date, String name})>[];
  for (final exam in exams) {
    final d = DateTime.tryParse(exam.examDate);
    if (d == null) continue;
    dated.add((date: DateTime(d.year, d.month, d.day), name: exam.name));
  }
  dated.sort((a, b) => a.date.compareTo(b.date));
  final events = <DayScheduleEvent>[];
  for (final e in dated.take(6)) {
    final label = app_date.DateUtils.formatDateUrdu(e.date);
    if (e.date.isBefore(today)) {
      events.add(DayScheduleEvent(
        title: e.name,
        subtitle: label,
        timeLabel: label,
        state: DayScheduleState.done,
      ));
    } else {
      events.add(DayScheduleEvent(
        title: e.name,
        subtitle: label,
        timeLabel: label,
        state: DayScheduleState.upcoming,
      ));
    }
  }
  return _orderEvents(events);
});

// ─────────────────────────────────────────────────────────────
// Principal: today's announcements + today's new admissions.
// ─────────────────────────────────────────────────────────────

/// Announcements scheduled for today plus students admitted today.
/// Real rows from [announcementListProvider] and [newAdmissionsProvider].
final principalDayScheduleProvider =
    FutureProvider<List<DayScheduleEvent>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final now = DateTime.now();
  final events = <DayScheduleEvent>[];

  // PERF: admissions fetch starts now, in parallel with periods.
  final admissionsFuture = ref.watch(newAdmissionsProvider.future);
  // Phase 15a: current (or next) routine period, real times only.
  try {
    final periods = await ref.watch(timetablePeriodsProvider.future);
    final nowMin = now.hour * 60 + now.minute;
    for (final p in periods) {
      final slot = timetableSlotState(p, nowMin);
      if (slot == TimetableSlotState.done) continue;
      events.add(DayScheduleEvent(
        title: p.isBreak ? '${p.name} — وقفہ' : p.name,
        subtitle:
            slot == TimetableSlotState.now ? 'ابھی جاری ہے' : 'اگلا پیریڈ',
        timeLabel: p.timeRangeLabel,
        state: slot == TimetableSlotState.now
            ? DayScheduleState.now
            : DayScheduleState.upcoming,
      ));
      break;
    }
  } catch (e) {
    // Deliberate fallback: timetable unavailable —
    // announcements/admissions still show.
    AppLogger().warning('principalDaySchedule timetable unavailable', error: e);
  }

  final announcements = ref.watch(announcementListProvider);
  for (final a in announcements) {
    final scheduled = a.scheduledAt;
    if (scheduled != null && _isSameDay(scheduled, now)) {
      events.add(DayScheduleEvent(
        title: a.title,
        subtitle: 'آج کا اعلان',
        timeLabel: app_date.DateUtils.formatTime(scheduled),
        state: DayScheduleState.upcoming,
      ));
    }
  }

  final admissions = await admissionsFuture;
  final todayCount = admissions.where((s) {
    final d = DateTime.tryParse(s.dateOfAdmit ?? '');
    return d != null && _isSameDay(d, now);
  }).length;
  if (todayCount > 0) {
    events.add(DayScheduleEvent(
      title: 'نئے داخلے',
      subtitle:
          '$todayCount ${todayCount == 1 ? 'طالب علم' : 'طلبہ'} کا آج داخلہ ہوا',
      state: DayScheduleState.done,
    ));
  }

  return _orderEvents(events);
});

// ─────────────────────────────────────────────────────────────
// Clerk: today's admissions + outstanding dues.
// ─────────────────────────────────────────────────────────────

/// Students admitted today (done) plus outstanding fee dues (upcoming).
/// Real rows from [newAdmissionsProvider] and [feeSummaryProvider].
final clerkDayScheduleProvider =
    FutureProvider<List<DayScheduleEvent>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final now = DateTime.now();
  final events = <DayScheduleEvent>[];

  // PERF: admissions and fee summary are independent — parallel.
  final admissionsFuture = ref.watch(newAdmissionsProvider.future);
  final summaryFuture = ref.watch(feeSummaryProvider.future);
  final admissions = await admissionsFuture;
  final todayCount = admissions.where((s) {
    final d = DateTime.tryParse(s.dateOfAdmit ?? '');
    return d != null && _isSameDay(d, now);
  }).length;
  if (todayCount > 0) {
    events.add(DayScheduleEvent(
      title: 'آج کے نئے داخلے',
      subtitle:
          '$todayCount ${todayCount == 1 ? 'طالب علم' : 'طلبہ'} کا داخلہ مکمل',
      state: DayScheduleState.done,
    ));
  }

  final summary = await summaryFuture;
  if (summary.pendingCount > 0) {
    events.add(DayScheduleEvent(
      title: 'بقایا فیس کی وصولی',
      subtitle: '${summary.pendingCount} فیس بقایا ہے',
      state: DayScheduleState.upcoming,
    ));
  }

  return _orderEvents(events);
});

/// تعلیمی کیلنڈر — پروائیڈرز
/// Academic-calendar providers (Phase 13c). Every provider bails out
/// when [currentTenantIdProvider] is null — the client never queries
/// unscoped. RLS is the server-side enforcement (calendar.manage for
/// writes, attendance.view for reads).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../core/sync/sync_providers.dart';
import '../data/models/academic_calendar.dart';
import '../data/repositories/academic_calendar_repository.dart';
import 'attendance_provider.dart';

final academicCalendarRepositoryProvider =
    Provider<IAcademicCalendarRepository>(
  (ref) => AcademicCalendarRepository(ref.watch(appDatabaseProvider)),
);

/// The tenant calendar (remote → local cache → legacy fallback; the
/// result says honestly which source served it).
final academicCalendarProvider = FutureProvider<AcademicCalendar>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return AcademicCalendar.fallback('');
  return ref
      .watch(academicCalendarRepositoryProvider)
      .loadCalendar(tenantId: tenantId);
});

/// All tenant classes for the who-didn't-mark grid.
final calendarClassesProvider =
    FutureProvider<List<CalendarClassRef>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(academicCalendarRepositoryProvider)
      .listClasses(tenantId: tenantId);
});

/// «کس نے حاضری نہیں لگائی» data for one date: calendar + class ×
/// timing grid with marker names resolved where available. Summaries
/// come from the local attendance envelope (synced + pending rows),
/// so a register marked on this device shows immediately and other
/// devices' registers appear after sync pull.
final whoDidntMarkProvider = FutureProvider.autoDispose.family<
    ({
      AcademicCalendar calendar,
      CalendarDayState dayState,
      List<WhoDidntMarkRow> rows,
    }),
    DateTime>((ref, date) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final calendar = await ref.watch(academicCalendarProvider.future);
  if (tenantId == null) {
    return (
      calendar: calendar,
      dayState: calendar.dayState(date),
      rows: const <WhoDidntMarkRow>[],
    );
  }
  final classes = await ref.watch(calendarClassesProvider.future);
  final summaries = await ref
      .watch(attendanceRepositoryProvider)
      .getRegisterSummaries(date: date, tenantId: tenantId);
  final markerIds = [
    for (final s in summaries)
      if (s.teacherId != null) s.teacherId!,
  ];
  final names = await ref
      .watch(academicCalendarRepositoryProvider)
      .markerNames(markerIds);
  return (
    calendar: calendar,
    dayState: calendar.dayState(date),
    rows: computeWhoDidntMark(
      classes: classes,
      activeTimings: calendar.activeTimings,
      summaries: summaries,
      markerNames: names,
    ),
  );
});

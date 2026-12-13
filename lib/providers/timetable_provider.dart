/// نظام الاوقات — پروائیڈرز
/// Timetable providers (Phase 15a). Every provider bails out
/// (empty result) when [currentTenantIdProvider] is null — the
/// client never queries unscoped. Reads go through
/// [ITimetableRepository]; RLS is the server-side enforcement.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/daily_records.dart';
import '../data/models/timetable.dart';
import '../data/repositories/timetable_repository.dart';
import 'auth_provider.dart';

final timetableRepositoryProvider = Provider<ITimetableRepository>(
  (ref) => TimetableRepository(),
);

/// Classes available to the timetable picker.
final timetableClassesProvider = FutureProvider<List<RecordClass>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(timetableRepositoryProvider).listClasses(tenantId: tenantId);
});

/// Staff available to the teacher picker.
final timetableTeachersProvider =
    FutureProvider<List<TimetableTeacher>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(timetableRepositoryProvider)
      .listTeachers(tenantId: tenantId);
});

/// Routine periods, sort-ordered.
final timetablePeriodsProvider =
    FutureProvider<List<TimetablePeriod>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(timetableRepositoryProvider).listPeriods(tenantId: tenantId);
});

/// Whole-week entries for one class.
final timetableClassEntriesProvider = FutureProvider.autoDispose
    .family<List<TimetableEntry>, String>((ref, classId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(timetableRepositoryProvider)
      .entriesForClass(tenantId: tenantId, classId: classId);
});

/// Every entry the caller may see (clash pre-check / copy source).
final timetableAllEntriesProvider =
    FutureProvider<List<TimetableEntry>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(timetableRepositoryProvider).allEntries(tenantId: tenantId);
});

/// «میرا شیڈول» — entries where the signed-in user's staff record
/// teaches, with periods and class names resolved. Empty when the
/// user has no linked staff row (honest: nothing invented).
final myTimetableProvider = FutureProvider<
    ({
      List<TimetablePeriod> periods,
      List<TimetableEntry> entries,
      Map<String, String> classNames,
      bool hasStaffLink,
    })>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final userId = ref.watch(currentUserProvider)?.id;
  if (tenantId == null || userId == null) {
    return (
      periods: const <TimetablePeriod>[],
      entries: const <TimetableEntry>[],
      classNames: const <String, String>{},
      hasStaffLink: false,
    );
  }
  final repo = ref.watch(timetableRepositoryProvider);
  final staffId = await repo.staffIdForUser(tenantId: tenantId, userId: userId);
  if (staffId == null) {
    return (
      periods: const <TimetablePeriod>[],
      entries: const <TimetableEntry>[],
      classNames: const <String, String>{},
      hasStaffLink: false,
    );
  }
  final periods = await repo.listPeriods(tenantId: tenantId);
  final entries =
      await repo.entriesForTeacherUser(tenantId: tenantId, userId: userId);
  final classes = await repo.listClasses(tenantId: tenantId);
  return (
    periods: periods,
    entries: entries,
    classNames: {for (final c in classes) c.id: c.name},
    hasStaffLink: true,
  );
});

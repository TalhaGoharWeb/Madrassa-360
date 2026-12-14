/// گھر کا کام — پروائیڈرز
/// Homework providers (Phase 14f). Every provider bails out (empty
/// result) when [currentTenantIdProvider] is null — the client
/// never queries unscoped. Reads go through [IHomeworkRepository];
/// RLS is the server-side enforcement.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/observability/app_logger.dart';
import '../core/services/tenant_context.dart';
import '../data/models/daily_records.dart';
import '../data/models/homework.dart';
import '../data/repositories/homework_repository.dart';

final homeworkRepositoryProvider = Provider<IHomeworkRepository>(
  (ref) => HomeworkRepository(),
);

/// Parameters for a class+assigned-date homework query.
class HomeworkParams {
  final String classId;
  final DateTime date;

  const HomeworkParams({required this.classId, required this.date});

  @override
  bool operator ==(Object other) =>
      other is HomeworkParams &&
      other.classId == classId &&
      homeworkDateStr(other.date) == homeworkDateStr(date);

  @override
  int get hashCode => Object.hash(classId, homeworkDateStr(date));
}

/// Classes available to the homework picker.
final homeworkClassesProvider = FutureProvider<List<RecordClass>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(homeworkRepositoryProvider).listClasses(tenantId: tenantId);
});

/// One assignment row on the home list: the assignment plus its
/// completion tally against the current roster.
class HomeworkListItem {
  final Homework homework;
  final HomeworkTally tally;

  const HomeworkListItem({required this.homework, required this.tally});
}

/// Roster + assignments given on the selected date, each with its
/// tally. The roster rides along so the detail screen and the
/// tallies share one denominator.
final homeworkDayProvider = FutureProvider.autoDispose.family<
    ({
      List<RecordStudent> students,
      List<HomeworkListItem> items,
      Map<String, Map<String, HomeworkCompletion>> completions,
    }),
    HomeworkParams>((ref, params) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return (
      students: const <RecordStudent>[],
      items: const <HomeworkListItem>[],
      completions: const <String, Map<String, HomeworkCompletion>>{},
    );
  }
  final repo = ref.watch(homeworkRepositoryProvider);
  final students =
      await repo.listStudents(tenantId: tenantId, classId: params.classId);
  final assignments = await repo.homeworkForClassDate(
    tenantId: tenantId,
    classId: params.classId,
    assignedOn: params.date,
  );
  final completions = await repo.completionsForHomework(
    tenantId: tenantId,
    homeworkIds: [for (final h in assignments) h.id],
  );
  final rosterIds = [for (final s in students) s.id];
  return (
    students: students,
    items: [
      for (final h in assignments)
        HomeworkListItem(
          homework: h,
          tally: tallyHomework(rosterIds, completions[h.id] ?? const {}),
        ),
    ],
    completions: completions,
  );
});

/// Roster + markings for one assignment (detail screen).
final homeworkDetailProvider = FutureProvider.autoDispose.family<
    ({
      List<RecordStudent> students,
      Map<String, HomeworkCompletion> completions,
    }),
    Homework>((ref, homework) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return (
      students: const <RecordStudent>[],
      completions: const <String, HomeworkCompletion>{},
    );
  }
  final repo = ref.watch(homeworkRepositoryProvider);
  final students =
      await repo.listStudents(tenantId: tenantId, classId: homework.classId);
  final completions = await repo.completionsForHomework(
    tenantId: tenantId,
    homeworkIds: [homework.id],
  );
  return (
    students: students,
    completions: completions[homework.id] ?? const {},
  );
});

/// Assignments due today/tomorrow (computed-alert source). Failure
/// or no tenant contributes 0 — the alert simply does not exist.
final homeworkDueSoonCountProvider = FutureProvider<int>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return 0;
  try {
    return await ref
        .watch(homeworkRepositoryProvider)
        .dueSoonCount(tenantId: tenantId);
  } catch (e) {
    AppLogger().warning('homework due-soon count failed', error: e);
    return 0;
  }
});

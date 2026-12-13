/// حفظ، نماز اور تربیت — پروائیڈرز
/// Daily-records providers (Phase 13a). Every provider bails out
/// (empty result) when [currentTenantIdProvider] is null — the client
/// never queries unscoped. Reads go through
/// [IDailyRecordsRepository]; RLS is the server-side enforcement.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/daily_records.dart';
import '../data/repositories/daily_records_repository.dart';

final dailyRecordsRepositoryProvider = Provider<IDailyRecordsRepository>(
  (ref) => DailyRecordsRepository(),
);

/// Parameters for a class+date record query.
class DailyRecordParams {
  final String classId;
  final DateTime date;

  const DailyRecordParams({required this.classId, required this.date});

  @override
  bool operator ==(Object other) =>
      other is DailyRecordParams &&
      other.classId == classId &&
      _dateStr(other.date) == _dateStr(date);

  @override
  int get hashCode => Object.hash(classId, _dateStr(date));

  static String _dateStr(DateTime d) => d.toIso8601String().substring(0, 10);
}

/// Classes available to the record screens' picker.
final recordClassesProvider = FutureProvider<List<RecordClass>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(dailyRecordsRepositoryProvider).listClasses(
        tenantId: tenantId,
      );
});

/// Roster + that day's hifz records for a class.
final hifzDayProvider = FutureProvider.autoDispose.family<
    ({List<RecordStudent> students, Map<String, HifzDailyRecord> records}),
    DailyRecordParams>((ref, params) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return (
      students: const <RecordStudent>[],
      records: const <String, HifzDailyRecord>{},
    );
  }
  final repo = ref.watch(dailyRecordsRepositoryProvider);
  final students =
      await repo.listStudents(tenantId: tenantId, classId: params.classId);
  final records = await repo.hifzRecordsForDate(
    tenantId: tenantId,
    studentIds: [for (final s in students) s.id],
    date: params.date,
  );
  return (students: students, records: records);
});

/// Roster + that day's namaz records for a class.
final namazDayProvider = FutureProvider.autoDispose.family<
    ({List<RecordStudent> students, Map<String, NamazDailyRecord> records}),
    DailyRecordParams>((ref, params) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return (
      students: const <RecordStudent>[],
      records: const <String, NamazDailyRecord>{},
    );
  }
  final repo = ref.watch(dailyRecordsRepositoryProvider);
  final students =
      await repo.listStudents(tenantId: tenantId, classId: params.classId);
  final records = await repo.namazRecordsForDate(
    tenantId: tenantId,
    studentIds: [for (final s in students) s.id],
    date: params.date,
  );
  return (students: students, records: records);
});

/// Roster + that day's tarbiyat records for a class.
final tarbiyatDayProvider = FutureProvider.autoDispose.family<
    ({List<RecordStudent> students, Map<String, TarbiyatDailyRecord> records}),
    DailyRecordParams>((ref, params) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return (
      students: const <RecordStudent>[],
      records: const <String, TarbiyatDailyRecord>{},
    );
  }
  final repo = ref.watch(dailyRecordsRepositoryProvider);
  final students =
      await repo.listStudents(tenantId: tenantId, classId: params.classId);
  final records = await repo.tarbiyatRecordsForDate(
    tenantId: tenantId,
    studentIds: [for (final s in students) s.id],
    date: params.date,
  );
  return (students: students, records: records);
});

/// One student's tracker state + recent hifz history (detail view).
final hifzStudentDetailProvider = FutureProvider.autoDispose.family<
    ({StudentHifzProgress? progress, List<HifzDailyRecord> history}),
    String>((ref, studentId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return (progress: null, history: const <HifzDailyRecord>[]);
  }
  final repo = ref.watch(dailyRecordsRepositoryProvider);
  final progress =
      await repo.hifzProgress(tenantId: tenantId, studentId: studentId);
  final history =
      await repo.hifzHistory(tenantId: tenantId, studentId: studentId);
  return (progress: progress, history: history);
});

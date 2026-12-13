import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/observability/app_logger.dart';
import '../core/services/tenant_context.dart';
import '../data/models/academic_calendar.dart';
import '../data/models/attendance_record.dart';
import '../data/models/attendance_status.dart';
import '../data/repositories/attendance_repository.dart';
import '../core/sync/sync_providers.dart';

/// حاضری کی حالت کا انتظام
/// Attendance State Management using Riverpod
///
/// NOTE (mock purge, Phase 6): the Phase-1 in-memory attendance state
/// (the legacy state/notifier classes and the Phase-1 student model) was
/// deleted — nothing in the app referenced it after the teacher attendance
/// screen was rewired to [classAttendanceProvider]. This file now only
/// carries the repository-backed (tenant-scoped, local-first) providers.

// ─────────────────────────────────────────────
// Repository-backed Attendance Providers
// (tenant-scoped; Supabase via IAttendanceRepository)
// ─────────────────────────────────────────────

/// Parameters for attendance queries (classId + date + timing).
/// Phase 13c: [timing] null = default/legacy register. Equality keys
/// on the timing's register identity (id + isDefault), not its name.
class AttendanceParams {
  final String classId;
  final DateTime date;
  final AttendanceTiming? timing;

  const AttendanceParams({
    required this.classId,
    required this.date,
    this.timing,
  });

  @override
  bool operator ==(Object other) =>
      other is AttendanceParams &&
      other.classId == classId &&
      _dateStr(other.date) == _dateStr(date) &&
      other.timing?.id == timing?.id &&
      (other.timing?.isDefault ?? true) == (timing?.isDefault ?? true);

  @override
  int get hashCode => Object.hash(
      classId, _dateStr(date), timing?.id, timing?.isDefault ?? true);

  String _dateStr(DateTime d) => d.toIso8601String().substring(0, 10);
}

/// Repository provider (local-first: Drift + sync engine)
final attendanceRepositoryProvider = Provider<IAttendanceRepository>((ref) {
  return LocalAttendanceRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(syncEngineProvider),
  );
});

/// Fetch attendance records for a class on a given date
final classAttendanceProvider = FutureProvider.autoDispose
    .family<List<AttendanceRecord>, AttendanceParams>((ref, params) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <AttendanceRecord>[];
  final repo = ref.watch(attendanceRepositoryProvider);
  return repo.getClassAttendance(
      classId: params.classId,
      date: params.date,
      tenantId: tenantId,
      timing: params.timing);
});

/// Realtime stream of attendance records for a class+date
final attendanceStreamProvider = StreamProvider.autoDispose
    .family<List<AttendanceRecord>, AttendanceParams>((ref, params) {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return Stream<List<AttendanceRecord>>.empty();
  final repo = ref.watch(attendanceRepositoryProvider);
  return repo.subscribeToAttendance(
      classId: params.classId,
      date: params.date,
      tenantId: tenantId,
      timing: params.timing);
});

/// Notifier for saving attendance changes
class AttendanceRecordNotifier extends AsyncNotifier<void> {
  @override
  Future<void> build() async {}

  Future<void> save(List<AttendanceRecord> records) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) {
      state = AsyncError(StateError('No active tenant'), StackTrace.current);
      return;
    }
    final repo = ref.read(attendanceRepositoryProvider);
    state = const AsyncLoading();
    try {
      await repo.saveAttendance(records);
      state = const AsyncData(null);
    } catch (e, st) {
      AppLogger().warning('AttendanceRecordNotifier.save failed', error: e);
      // Local-first: saveAttendance writes to Drift + the sync queue in one
      // transaction, so a failure here is a LOCAL failure (no separate
      // offline queue needed — the legacy OfflineSyncService fallback is
      // obsolete). The queue row was never created, so the user can retry.
      state = AsyncError(e, st);
    }
    // Invalidate the cache so next read is fresh
    if (records.isNotEmpty) {
      final first = records.first;
      final params = AttendanceParams(
        classId: first.classId,
        date: DateTime.tryParse(first.date) ?? DateTime.now(),
        timing: AttendanceTiming(
          id: first.timingId,
          tenantId: first.tenantId,
          nameUrdu: '',
          isDefault: first.timingKey == 'default',
        ),
      );
      ref.invalidate(classAttendanceProvider(params));
    }
  }
}

final attendanceRecordNotifierProvider =
    AsyncNotifierProvider<AttendanceRecordNotifier, void>(
        AttendanceRecordNotifier.new);

/// Last-30-days collapsed daily statuses for one student (saved rows
/// only, across timings) — student profile stat + tab.
final studentAttendanceHistoryProvider = FutureProvider.autoDispose
    .family<Map<String, AttendanceStatus>, String>((ref, studentId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const {};
  final today = DateTime.now();
  return ref.watch(attendanceRepositoryProvider).getStudentDailyStatuses(
        studentId: studentId,
        from: today.subtract(const Duration(days: 29)),
        to: today,
        tenantId: tenantId,
      );
});

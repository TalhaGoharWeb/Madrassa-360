/// حفظ، نماز اور تربیت — ریپوزیٹری
/// Daily-records repository (Phase 13a): Hifz/Nazira/Qaidah, Namaz
/// tracker, Tarbiyat chart (migration 067).
///
/// WRITE PATH — direct Supabase upserts, NOT the offline sync queue.
/// Attendance is local-first (Drift envelope + sync_queue + the
/// server `sync_apply` whitelist); adding three new sync entities
/// needs a Drift schema migration + codegen + a sync_apply
/// redefinition, which is a separate, larger change. Until then
/// these modules follow the fee-payment path instead: direct writes
/// through the authenticated client, RLS-enforced server-side, with
/// the UNIQUE(tenant_id, student_id, record_date) upsert key making
/// every save idempotent and safely retryable. A failed save throws
/// the real error — never a fake success — and the ustaz retries.
/// Consequence, stated honestly: recording requires connectivity.
///
/// Tenant identity/authority is enforced by RLS from the trusted
/// auth context (is_tenant_member + tenant_has_permission, migration
/// 067); the tenant_id in payloads/queries is scoping, not authority.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../models/daily_records.dart';

abstract class IDailyRecordsRepository {
  /// All classes in the tenant (picker source), name-ordered.
  Future<List<RecordClass>> listClasses({required String tenantId});

  /// Active students of one class, roll-number ordered.
  Future<List<RecordStudent>> listStudents({
    required String tenantId,
    required String classId,
  });

  /// Hifz records for [studentIds] on [date], keyed by student id.
  /// Students with no record that day are absent from the map.
  Future<Map<String, HifzDailyRecord>> hifzRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  });

  /// Upsert one student's hifz record for its day (idempotent).
  Future<void> saveHifzRecord(HifzDailyRecord record);

  /// Recent hifz history for one student, newest first.
  Future<List<HifzDailyRecord>> hifzHistory({
    required String tenantId,
    required String studentId,
    int limit = 30,
  });

  /// 30-para tracker state for one student, or null if never set.
  Future<StudentHifzProgress?> hifzProgress({
    required String tenantId,
    required String studentId,
  });

  /// Tracker state for several students (parent view), keyed by id.
  Future<Map<String, StudentHifzProgress>> hifzProgressForStudents({
    required String tenantId,
    required List<String> studentIds,
  });

  /// Upsert tracker state (idempotent on the PK).
  Future<void> saveHifzProgress(StudentHifzProgress progress);

  /// Namaz records for [studentIds] on [date], keyed by student id.
  Future<Map<String, NamazDailyRecord>> namazRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  });

  /// Bulk upsert namaz records (whole-class save; idempotent).
  Future<void> saveNamazRecords(List<NamazDailyRecord> records);

  /// Recent namaz records for several students (parent view),
  /// newest first, capped at [limit] rows total.
  Future<List<NamazDailyRecord>> namazRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  });

  /// Recent hifz records for several students (parent view),
  /// newest first, capped at [limit] rows total.
  Future<List<HifzDailyRecord>> hifzRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  });

  /// Recent tarbiyat records for several students (parent view),
  /// newest first, capped at [limit] rows total.
  Future<List<TarbiyatDailyRecord>> tarbiyatRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  });

  /// Tarbiyat records for [studentIds] on [date], keyed by student id.
  Future<Map<String, TarbiyatDailyRecord>> tarbiyatRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  });

  /// Upsert one student's tarbiyat record for its day (idempotent).
  Future<void> saveTarbiyatRecord(TarbiyatDailyRecord record);
}

class DailyRecordsRepository implements IDailyRecordsRepository {
  /// [client] is a test seam (fee-repository pattern): production
  /// passes nothing and the global [SupabaseService.client] is used.
  DailyRecordsRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  static String _dateStr(DateTime d) => d.toIso8601String().substring(0, 10);

  /// Stamp recorded_by from the trusted session when the caller left
  /// it unset. Attribution only — RLS decides authority.
  Map<String, dynamic> _stamped(Map<String, dynamic> payload) {
    if (payload['recorded_by'] == null) {
      payload['recorded_by'] = _client.auth.currentUser?.id;
    }
    return payload;
  }

  @override
  Future<List<RecordClass>> listClasses({required String tenantId}) async {
    final rows = await _client
        .from('classes')
        .select('id, name, darjas(name)')
        .eq('tenant_id', tenantId)
        .order('name')
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => RecordClass.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<RecordStudent>> listStudents({
    required String tenantId,
    required String classId,
  }) async {
    final rows = await _client
        .from('students')
        .select('id, name, roll_no, class_id')
        .eq('tenant_id', tenantId)
        .eq('class_id', classId)
        .eq('is_active', true)
        .order('roll_no')
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => RecordStudent.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Map<String, HifzDailyRecord>> hifzRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  }) async {
    if (studentIds.isEmpty) return const {};
    final rows = await _client
        .from('hifz_daily_records')
        .select()
        .eq('tenant_id', tenantId)
        .eq('record_date', _dateStr(date))
        .inFilter('student_id', studentIds)
        .withNetworkTimeout();
    return {
      for (final r in rows as List)
        (r as Map<String, dynamic>)['student_id'] as String:
            HifzDailyRecord.fromJson(r),
    };
  }

  @override
  Future<void> saveHifzRecord(HifzDailyRecord record) async {
    await _client
        .from('hifz_daily_records')
        .upsert(
          _stamped(record.toUpsertJson()),
          onConflict: 'tenant_id,student_id,record_date',
        )
        .withNetworkTimeout();
  }

  @override
  Future<List<HifzDailyRecord>> hifzHistory({
    required String tenantId,
    required String studentId,
    int limit = 30,
  }) async {
    final rows = await _client
        .from('hifz_daily_records')
        .select()
        .eq('tenant_id', tenantId)
        .eq('student_id', studentId)
        .order('record_date', ascending: false)
        .limit(limit)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => HifzDailyRecord.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<StudentHifzProgress?> hifzProgress({
    required String tenantId,
    required String studentId,
  }) async {
    final rows = await _client
        .from('student_hifz_progress')
        .select()
        .eq('tenant_id', tenantId)
        .eq('student_id', studentId)
        .limit(1)
        .withNetworkTimeout();
    final list = rows as List;
    if (list.isEmpty) return null;
    return StudentHifzProgress.fromJson(list.first as Map<String, dynamic>);
  }

  @override
  Future<Map<String, StudentHifzProgress>> hifzProgressForStudents({
    required String tenantId,
    required List<String> studentIds,
  }) async {
    if (studentIds.isEmpty) return const {};
    final rows = await _client
        .from('student_hifz_progress')
        .select()
        .eq('tenant_id', tenantId)
        .inFilter('student_id', studentIds)
        .withNetworkTimeout();
    return {
      for (final r in rows as List)
        (r as Map<String, dynamic>)['student_id'] as String:
            StudentHifzProgress.fromJson(r),
    };
  }

  @override
  Future<void> saveHifzProgress(StudentHifzProgress progress) async {
    await _client
        .from('student_hifz_progress')
        .upsert(
          progress.toUpsertJson(),
          onConflict: 'tenant_id,student_id',
        )
        .withNetworkTimeout();
  }

  @override
  Future<Map<String, NamazDailyRecord>> namazRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  }) async {
    if (studentIds.isEmpty) return const {};
    final rows = await _client
        .from('namaz_daily_records')
        .select()
        .eq('tenant_id', tenantId)
        .eq('record_date', _dateStr(date))
        .inFilter('student_id', studentIds)
        .withNetworkTimeout();
    return {
      for (final r in rows as List)
        (r as Map<String, dynamic>)['student_id'] as String:
            NamazDailyRecord.fromJson(r),
    };
  }

  @override
  Future<void> saveNamazRecords(List<NamazDailyRecord> records) async {
    if (records.isEmpty) return;
    await _client.from('namaz_daily_records').upsert(
      [for (final r in records) _stamped(r.toUpsertJson())],
      onConflict: 'tenant_id,student_id,record_date',
    ).withNetworkTimeout();
  }

  @override
  Future<List<NamazDailyRecord>> namazRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  }) async {
    if (studentIds.isEmpty) return const [];
    final rows = await _client
        .from('namaz_daily_records')
        .select()
        .eq('tenant_id', tenantId)
        .inFilter('student_id', studentIds)
        .order('record_date', ascending: false)
        .limit(limit)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => NamazDailyRecord.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<HifzDailyRecord>> hifzRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  }) async {
    if (studentIds.isEmpty) return const [];
    final rows = await _client
        .from('hifz_daily_records')
        .select()
        .eq('tenant_id', tenantId)
        .inFilter('student_id', studentIds)
        .order('record_date', ascending: false)
        .limit(limit)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => HifzDailyRecord.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<TarbiyatDailyRecord>> tarbiyatRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  }) async {
    if (studentIds.isEmpty) return const [];
    final rows = await _client
        .from('tarbiyat_daily_records')
        .select()
        .eq('tenant_id', tenantId)
        .inFilter('student_id', studentIds)
        .order('record_date', ascending: false)
        .limit(limit)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TarbiyatDailyRecord.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Map<String, TarbiyatDailyRecord>> tarbiyatRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  }) async {
    if (studentIds.isEmpty) return const {};
    final rows = await _client
        .from('tarbiyat_daily_records')
        .select()
        .eq('tenant_id', tenantId)
        .eq('record_date', _dateStr(date))
        .inFilter('student_id', studentIds)
        .withNetworkTimeout();
    return {
      for (final r in rows as List)
        (r as Map<String, dynamic>)['student_id'] as String:
            TarbiyatDailyRecord.fromJson(r),
    };
  }

  @override
  Future<void> saveTarbiyatRecord(TarbiyatDailyRecord record) async {
    await _client
        .from('tarbiyat_daily_records')
        .upsert(
          _stamped(record.toUpsertJson()),
          onConflict: 'tenant_id,student_id,record_date',
        )
        .withNetworkTimeout();
  }
}

/// نظام الاوقات — ریپوزیٹری
/// Timetable repository (Phase 15a, migration 075).
///
/// WRITE PATH — direct Supabase writes, NOT the offline sync queue
/// (daily-records pattern, 067/073): timetable is not a sync_apply
/// entity. Cell saves upsert on UNIQUE(tenant_id, class_id,
/// period_id, weekday), so they are idempotent and retryable; a
/// failed save throws the real error — teacher/room clashes are
/// enforced by DB partial unique indexes and mapped to a clear
/// Urdu message by the caller. Consequence, stated honestly in
/// the UI: editing requires connectivity.
///
/// Tenant identity/authority is enforced by RLS from the trusted
/// auth context (is_tenant_member + tenant_has_permission /
/// is_guardian_of, migration 075); tenant_id in payloads/queries
/// is scoping, not authority. Composite FKs block cross-tenant
/// class/period/teacher links structurally.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../models/daily_records.dart';
import '../models/timetable.dart';

abstract class ITimetableRepository {
  /// All classes in the tenant (picker source), name-ordered.
  Future<List<RecordClass>> listClasses({required String tenantId});

  /// Active staff (teacher picker source), name-ordered.
  Future<List<TimetableTeacher>> listTeachers({required String tenantId});

  /// Routine periods, sort-ordered.
  Future<List<TimetablePeriod>> listPeriods({required String tenantId});

  /// Entries for one class (whole week), teacher name joined.
  Future<List<TimetableEntry>> entriesForClass({
    required String tenantId,
    required String classId,
  });

  /// Every entry in the tenant (clash pre-check + copy source).
  /// RLS scopes: timetable.view holders see all; a guardian only
  /// their child's class rows.
  Future<List<TimetableEntry>> allEntries({required String tenantId});

  /// Entries where the signed-in user's staff record teaches.
  /// Empty when the user has no linked staff row.
  Future<List<TimetableEntry>> entriesForTeacherUser({
    required String tenantId,
    required String userId,
  });

  /// The staff id linked to [userId], or null.
  Future<String?> staffIdForUser({
    required String tenantId,
    required String userId,
  });

  /// Create or update one period; returns the stored row.
  Future<TimetablePeriod> savePeriod(TimetablePeriod period);

  /// Delete one period (its entries cascade).
  Future<void> deletePeriod({required String tenantId, required String id});

  /// Upsert one cell entry (idempotent on the cell unique key).
  Future<void> saveEntry(TimetableEntry entry);

  /// Bulk upsert entries (copy day / copy class).
  Future<void> saveEntries(List<TimetableEntry> entries);

  /// Delete one cell entry.
  Future<void> deleteEntry({
    required String tenantId,
    required String classId,
    required String periodId,
    required int weekday,
  });
}

class TimetableRepository implements ITimetableRepository {
  /// [client] is a test seam (fee-repository pattern).
  TimetableRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  static const _entrySelect = '*, staff(name)';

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
  Future<List<TimetableTeacher>> listTeachers(
      {required String tenantId}) async {
    final rows = await _client
        .from('staff')
        .select('id, name, designation')
        .eq('tenant_id', tenantId)
        .eq('is_active', true)
        .order('name')
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TimetableTeacher.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<TimetablePeriod>> listPeriods({required String tenantId}) async {
    final rows = await _client
        .from('timetable_periods')
        .select()
        .eq('tenant_id', tenantId)
        .order('sort_order')
        .order('start_time')
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TimetablePeriod.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<TimetableEntry>> entriesForClass({
    required String tenantId,
    required String classId,
  }) async {
    final rows = await _client
        .from('timetable_entries')
        .select(_entrySelect)
        .eq('tenant_id', tenantId)
        .eq('class_id', classId)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TimetableEntry.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<TimetableEntry>> allEntries({required String tenantId}) async {
    final rows = await _client
        .from('timetable_entries')
        .select(_entrySelect)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TimetableEntry.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<String?> staffIdForUser({
    required String tenantId,
    required String userId,
  }) async {
    final rows = await _client
        .from('staff')
        .select('id')
        .eq('tenant_id', tenantId)
        .eq('user_id', userId)
        .limit(1)
        .withNetworkTimeout();
    final list = rows as List;
    if (list.isEmpty) return null;
    return (list.first as Map<String, dynamic>)['id'] as String?;
  }

  @override
  Future<List<TimetableEntry>> entriesForTeacherUser({
    required String tenantId,
    required String userId,
  }) async {
    final staffId = await staffIdForUser(tenantId: tenantId, userId: userId);
    if (staffId == null) return const [];
    final rows = await _client
        .from('timetable_entries')
        .select(_entrySelect)
        .eq('tenant_id', tenantId)
        .eq('teacher_id', staffId)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TimetableEntry.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<TimetablePeriod> savePeriod(TimetablePeriod period) async {
    if (period.id.isEmpty) {
      final row = await _client
          .from('timetable_periods')
          .insert(period.toJson())
          .select()
          .single()
          .withNetworkTimeout();
      return TimetablePeriod.fromJson(row);
    }
    final row = await _client
        .from('timetable_periods')
        .update(period.toJson())
        .eq('id', period.id)
        .eq('tenant_id', period.tenantId)
        .select()
        .single()
        .withNetworkTimeout();
    return TimetablePeriod.fromJson(row);
  }

  @override
  Future<void> deletePeriod(
      {required String tenantId, required String id}) async {
    await _client
        .from('timetable_periods')
        .delete()
        .eq('id', id)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<void> saveEntry(TimetableEntry entry) async {
    await _client
        .from('timetable_entries')
        .upsert(
          entry.toUpsertJson(),
          onConflict: 'tenant_id,class_id,period_id,weekday',
        )
        .withNetworkTimeout();
  }

  @override
  Future<void> saveEntries(List<TimetableEntry> entries) async {
    if (entries.isEmpty) return;
    await _client.from('timetable_entries').upsert(
      [for (final e in entries) e.toUpsertJson()],
      onConflict: 'tenant_id,class_id,period_id,weekday',
    ).withNetworkTimeout();
  }

  @override
  Future<void> deleteEntry({
    required String tenantId,
    required String classId,
    required String periodId,
    required int weekday,
  }) async {
    await _client
        .from('timetable_entries')
        .delete()
        .eq('tenant_id', tenantId)
        .eq('class_id', classId)
        .eq('period_id', periodId)
        .eq('weekday', weekday)
        .withNetworkTimeout();
  }
}

/// گھر کا کام — ریپوزیٹری
/// Homework repository (Phase 14f, migration 073).
///
/// WRITE PATH — direct Supabase writes, NOT the offline sync queue
/// (daily-records pattern, 067): homework is not a sync_apply
/// entity, and adding one needs a Drift migration + codegen + a
/// sync_apply redefinition. Marking upserts on
/// UNIQUE(homework_id, student_id), so saves are idempotent and
/// safely retryable; a failed save throws the real error — never a
/// fake success. Consequence, stated honestly in the UI: assigning
/// and marking require connectivity.
///
/// Tenant identity/authority is enforced by RLS from the trusted
/// auth context (is_tenant_member + tenant_has_permission /
/// is_guardian_of, migration 073); tenant_id in payloads/queries is
/// scoping, not authority. Composite FKs block cross-tenant
/// class/homework/student links structurally.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/daily_records.dart';
import '../models/homework.dart';

abstract class IHomeworkRepository {
  /// All classes in the tenant (picker source), name-ordered.
  Future<List<RecordClass>> listClasses({required String tenantId});

  /// Active students of one class, roll-number ordered.
  Future<List<RecordStudent>> listStudents({
    required String tenantId,
    required String classId,
  });

  /// Assignments for one class given on [assignedOn], newest first.
  Future<List<Homework>> homeworkForClassDate({
    required String tenantId,
    required String classId,
    required DateTime assignedOn,
  });

  /// Recent assignments for one class (parent view): assigned in
  /// the last [days] days or due in the future, newest first.
  Future<List<Homework>> recentHomeworkForClass({
    required String tenantId,
    required String classId,
    int days = 14,
    int limit = 30,
  });

  /// Count of assignments due today/tomorrow tenant-wide (alert).
  Future<int> dueSoonCount({required String tenantId});

  /// Create one assignment; returns the stored row.
  Future<Homework> createHomework(Homework homework);

  /// Completions for several assignments, keyed homeworkId →
  /// (studentId → completion). RLS scopes what the caller may see:
  /// staff see the class, a guardian only their own child's rows.
  Future<Map<String, Map<String, HomeworkCompletion>>> completionsForHomework({
    required String tenantId,
    required List<String> homeworkIds,
  });

  /// Bulk upsert markings (whole-roster save; idempotent).
  Future<void> saveCompletions(List<HomeworkCompletion> completions);
}

class HomeworkRepository implements IHomeworkRepository {
  /// [client] is a test seam (fee-repository pattern).
  HomeworkRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  @override
  Future<List<RecordClass>> listClasses({required String tenantId}) async {
    return fetchAllPages(
      (from, to) => _client
          .from('classes')
          .select('id, name, darjas!classes_darja_id_fkey(name)')
          .eq('tenant_id', tenantId)
          .order('name')
          .order('id')
          .range(from, to),
      RecordClass.fromJson,
    );
  }

  @override
  Future<List<RecordStudent>> listStudents({
    required String tenantId,
    required String classId,
  }) async {
    return fetchAllPages(
      (from, to) => _client
          .from('students')
          .select('id, name, roll_no, class_id')
          .eq('tenant_id', tenantId)
          .eq('class_id', classId)
          .eq('is_active', true)
          .order('roll_no')
          .order('id')
          .range(from, to),
      RecordStudent.fromJson,
    );
  }

  @override
  Future<List<Homework>> homeworkForClassDate({
    required String tenantId,
    required String classId,
    required DateTime assignedOn,
  }) async {
    return fetchAllPages(
      (from, to) => _client
          .from('homework')
          .select()
          .eq('tenant_id', tenantId)
          .eq('class_id', classId)
          .eq('assigned_on', homeworkDateStr(assignedOn))
          .order('created_at', ascending: false)
          .order('id')
          .range(from, to),
      Homework.fromJson,
    );
  }

  @override
  Future<List<Homework>> recentHomeworkForClass({
    required String tenantId,
    required String classId,
    int days = 14,
    int limit = 30,
  }) async {
    final since = DateTime.now().subtract(Duration(days: days));
    return fetchAllPages(
      (from, to) => _client
          .from('homework')
          .select()
          .eq('tenant_id', tenantId)
          .eq('class_id', classId)
          .gte('due_on', homeworkDateStr(since))
          .order('assigned_on', ascending: false)
          .order('id')
          .range(from, to),
      Homework.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<int> dueSoonCount({required String tenantId}) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    // PERF-C3: exact head-count, zero rows transferred.
    return exactCount(_client
        .from('homework')
        .select('id')
        .eq('tenant_id', tenantId)
        .inFilter(
            'due_on', [homeworkDateStr(today), homeworkDateStr(tomorrow)]));
  }

  @override
  Future<Homework> createHomework(Homework homework) async {
    final payload = homework.toInsertJson();
    payload['created_by'] ??= _client.auth.currentUser?.id;
    final row = await _client
        .from('homework')
        .insert(payload)
        .select()
        .single()
        .withNetworkTimeout();
    return Homework.fromJson(row);
  }

  @override
  Future<Map<String, Map<String, HomeworkCompletion>>> completionsForHomework({
    required String tenantId,
    required List<String> homeworkIds,
  }) async {
    if (homeworkIds.isEmpty) return const {};
    final completions = await fetchAllPages(
      (from, to) => _client
          .from('homework_completions')
          .select()
          .eq('tenant_id', tenantId)
          .inFilter('homework_id', homeworkIds)
          .order('id')
          .range(from, to),
      HomeworkCompletion.fromJson,
    );
    final out = <String, Map<String, HomeworkCompletion>>{};
    for (final c in completions) {
      out.putIfAbsent(c.homeworkId, () => {})[c.studentId] = c;
    }
    return out;
  }

  @override
  Future<void> saveCompletions(List<HomeworkCompletion> completions) async {
    if (completions.isEmpty) return;
    final uid = _client.auth.currentUser?.id;
    await _client.from('homework_completions').upsert(
      [
        for (final c in completions)
          {...c.toUpsertJson(), 'marked_by': c.markedBy ?? uid},
      ],
      onConflict: 'homework_id,student_id',
    ).withNetworkTimeout();
  }
}

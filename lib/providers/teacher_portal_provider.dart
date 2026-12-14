/// استاد پورٹل پروائیڈرز
/// Teacher Portal Providers — assignment + tenant scoped (Phase 4).
///
/// A teacher sees the classes they are assigned to
/// (`public.teacher_class_assignments`, migration 015); an
/// unrestricted-scope holder (owner/admin, who holds no assignment
/// row) sees every class their attendance/results scope allows.
/// Every query is tenant-scoped, and every provider bails out
/// (returns []) when [currentTenantIdProvider] is null — never
/// query unscoped. Load failures rethrow (never fake-empty) so the
/// screens' error branches render. RLS is the server-side
/// enforcement point; these filters are the client-side companion.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/observability/app_logger.dart';
import '../core/constants/app_permissions.dart';
import '../core/services/scope_service.dart';
import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/paged_query.dart';
import '../data/models/student.dart';
import 'attendance_provider.dart';
import 'auth_provider.dart';

// ─────────────────────────────────────────────
// Models (portal-local; mirror migration 015)
// ─────────────────────────────────────────────

/// One row of `public.teacher_class_assignments` with the class name joined.
class TeacherClassAssignment {
  final String id;
  final String tenantId;
  final String teacherUserId;
  final String classId;
  final String className;
  final String subject;
  final String? academicYear;
  final bool isActive;

  const TeacherClassAssignment({
    required this.id,
    required this.tenantId,
    required this.teacherUserId,
    required this.classId,
    required this.className,
    required this.subject,
    this.academicYear,
    this.isActive = true,
  });

  factory TeacherClassAssignment.fromJson(Map<String, dynamic> json) {
    final cls = json['classes'] as Map<String, dynamic>?;
    return TeacherClassAssignment(
      id: json['id'] as String,
      tenantId: (json['tenant_id'] ?? '') as String,
      teacherUserId: json['teacher_user_id'] as String,
      classId: json['class_id'] as String,
      className: cls?['name'] as String? ?? '',
      subject: (json['subject'] as String?) ?? '',
      academicYear: json['academic_year'] as String?,
      isActive: json['is_active'] as bool? ?? true,
    );
  }
}

/// One row of `public.classes` the teacher is assigned to.
class AssignedClass {
  final String id;
  final String name;
  final String? darjaId;

  const AssignedClass({
    required this.id,
    required this.name,
    this.darjaId,
  });

  factory AssignedClass.fromJson(Map<String, dynamic> json) {
    return AssignedClass(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? '',
      darjaId: json['darja_id'] as String?,
    );
  }
}

// ─────────────────────────────────────────────
// Assignments
// ─────────────────────────────────────────────

/// Active class assignments for the signed-in teacher inside the active
/// tenant. [] when logged out or tenant-less.
final teacherAssignmentsProvider =
    FutureProvider<List<TeacherClassAssignment>>((ref) async {
  final userId = ref.watch(currentUserProvider)?.id;
  final tenantId = ref.watch(currentTenantIdProvider);
  if (userId == null || tenantId == null) return <TeacherClassAssignment>[];

  try {
    return await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('teacher_class_assignments')
          .select('*, classes!teacher_class_assignments_class_id_fkey(name)')
          .eq('teacher_user_id', userId)
          .eq('tenant_id', tenantId)
          .eq('is_active', true)
          .order('id')
          .range(from, to),
      TeacherClassAssignment.fromJson,
    );
  } catch (e) {
    AppLogger().warning('teacherAssignmentsProvider failed', error: e);
    rethrow;
  }
});

/// Ids of the teacher's assigned classes (derived, sync).
final teacherAssignedClassIdsProvider = Provider<List<String>>((ref) {
  final assignments =
      ref.watch(teacherAssignmentsProvider).valueOrNull ?? const [];
  return assignments.map((a) => a.classId).toList();
});

/// Which classes the attendance/results pickers may offer.
///
/// Null = every class in the tenant: one of the caller's scopes
/// is unrestricted (`all`), e.g. the tenant owner/admin, who holds
/// no teacher_class_assignments row yet must mark any register
/// (phone check 14 Dec 2026: owner saw «آپ کو کوئی جماعت تفویض نہیں
/// کی گئی»). Otherwise the union of explicit assignments and any
/// class-scoped grant. Fail-closed scope loads (empty set) keep the
/// assignment-only behaviour; RLS remains the real enforcement.
///
/// S4 note: the union deliberately includes the results
/// view/enter scopes beside attendance mark/view, so a
/// results-only admin gets a working results picker. The shared
/// picker therefore also offers that admin classes in the
/// attendance picker — acceptable: attendance writes stay gated
/// by attendance permission + RLS scope_allows server-side.
Set<String>? resolveClassPickerIds({
  required List<String> assignedClassIds,
  required List<Set<String>?> scopeClassIds,
}) {
  if (scopeClassIds.any((ids) => ids == null)) return null;
  return {
    ...assignedClassIds,
    for (final ids in scopeClassIds) ...ids!,
  };
}

/// Attendance-only resolution (kept for existing callers/tests).
Set<String>? resolveAttendanceClassIds({
  required List<String> assignedClassIds,
  required Set<String>? markScopeClassIds,
  required Set<String>? viewScopeClassIds,
}) =>
    resolveClassPickerIds(
      assignedClassIds: assignedClassIds,
      scopeClassIds: [markScopeClassIds, viewScopeClassIds],
    );

/// S1: may the caller see [classId]'s roster? True when the class
/// is explicitly assigned OR any relevant scope (attendance
/// mark/view, results view/enter) is unrestricted (null) or
/// contains the class. Fail-closed empty scopes deny.
bool canAccessClassRoster({
  required String classId,
  required List<String> assignedClassIds,
  required List<Set<String>?> scopeClassIds,
}) {
  if (assignedClassIds.contains(classId)) return true;
  return scopeClassIds.any((ids) => ids == null || ids.contains(classId));
}

/// Scope class-id sets for the four picker/roster permissions.
/// Null entries = unrestricted (`all`).
Future<List<Set<String>?>> _pickerScopeClassIds(Ref ref) async {
  final scopes = ref.read(scopeServiceProvider);
  return Future.wait([
    scopes.classIdsInScope(AppPermissions.markAttendance),
    scopes.classIdsInScope(AppPermissions.viewAttendance),
    scopes.classIdsInScope(AppPermissions.viewResults),
    scopes.classIdsInScope(AppPermissions.enterResults),
  ]);
}

/// Full class rows for the attendance/results pickers
/// (tenant-scoped): assigned classes for teachers, every class
/// for unrestricted-scope holders (owner/admin).
final teacherAssignedClassesProvider =
    FutureProvider<List<AssignedClass>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final assignedIds = ref.watch(teacherAssignedClassIdsProvider);
  if (tenantId == null) return <AssignedClass>[];

  try {
    final classIds = resolveClassPickerIds(
      assignedClassIds: assignedIds,
      scopeClassIds: await _pickerScopeClassIds(ref),
    );
    if (classIds != null && classIds.isEmpty) return <AssignedClass>[];
    return await fetchAllPages(
      (from, to) {
        var query = SupabaseService.client
            .from('classes')
            .select('id, name, darja_id')
            .eq('tenant_id', tenantId);
        if (classIds != null) {
          query = query.inFilter('id', classIds.toList());
        }
        return query.order('name').order('id').range(from, to);
      },
      AssignedClass.fromJson,
    );
  } catch (e) {
    AppLogger().warning('teacherAssignedClassesProvider failed', error: e);
    rethrow;
  }
});

// ─────────────────────────────────────────────
// Students of one accessible class
// ─────────────────────────────────────────────

/// Active students of [classId] — ONLY when the caller may access
/// that class (assigned, or attendance/results scope unrestricted
/// or containing it; see [canAccessClassRoster]). A forged class
/// id outside every scope returns [].
final teacherClassStudentsProvider = FutureProvider.autoDispose
    .family<List<Student>, String>((ref, classId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final assigned = ref.watch(teacherAssignedClassIdsProvider);
  if (tenantId == null) return <Student>[];

  try {
    if (!assigned.contains(classId)) {
      final allowed = canAccessClassRoster(
        classId: classId,
        assignedClassIds: assigned,
        scopeClassIds: await _pickerScopeClassIds(ref),
      );
      if (!allowed) return <Student>[];
    }
    return await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('students')
          .select()
          .eq('tenant_id', tenantId)
          .eq('class_id', classId)
          .eq('is_active', true)
          .isFilter('deleted_at', null)
          .order('roll_no')
          .order('id')
          .range(from, to),
      Student.fromJson,
    );
  } catch (e) {
    AppLogger().warning('teacherClassStudentsProvider failed', error: e);
    rethrow;
  }
});

// ─────────────────────────────────────────────
// Subjects of one class (results entry)
// ─────────────────────────────────────────────

/// S2 pure union: assignment subjects first (existing teacher
/// order), then timetable subjects; trimmed, distinct, non-empty.
List<String> unionEntrySubjects({
  required Iterable<String> assignmentSubjects,
  required Iterable<String> timetableSubjects,
}) {
  final seen = <String>[];
  for (final raw in [...assignmentSubjects, ...timetableSubjects]) {
    final subject = raw.trim();
    if (subject.isNotEmpty && !seen.contains(subject)) seen.add(subject);
  }
  return seen;
}

/// Distinct subjects timetabled for [classId] (tenant-scoped).
/// The owner/admin holds no assignment row, so assignment subjects
/// alone blocked results entry («کوئی مضمون درج نہیں»); the
/// timetable is the second honest source. Failures rethrow —
/// never fake-empty.
final classTimetableSubjectsProvider = FutureProvider.autoDispose
    .family<List<String>, String>((ref, classId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null || classId.isEmpty) return <String>[];
  try {
    final rows = await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('timetable_entries')
          .select('subject')
          .eq('tenant_id', tenantId)
          .eq('class_id', classId)
          .order('subject')
          .order('id')
          .range(from, to),
      (r) => (r['subject'] as String?) ?? '',
    );
    return unionEntrySubjects(
      assignmentSubjects: const [],
      timetableSubjects: rows,
    );
  } catch (e) {
    AppLogger().warning('classTimetableSubjectsProvider failed', error: e);
    rethrow;
  }
});

/// Total student headcount across all of the teacher's assigned classes.
final teacherStudentCountProvider = FutureProvider<int>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final classIds = ref.watch(teacherAssignedClassIdsProvider);
  if (tenantId == null || classIds.isEmpty) return 0;
  // PERF-C3: one exact head-count, zero rows — previously this
  // downloaded every assigned class's full student list to count.
  return exactCount(SupabaseService.client
      .from('students')
      .select('id')
      .eq('tenant_id', tenantId)
      .inFilter('class_id', classIds)
      .eq('is_active', true)
      .isFilter('deleted_at', null));
});

/// Present headcount TODAY across the teacher's assigned classes.
///
/// Phase 6 (mock purge): replaces the hard-coded '23' the dashboard used
/// to render. Phase 13c: collapsed to one status per student across
/// all timings (present in ANY register = present today — see
/// collapseDailyStatus), so Fajr+Asr+Maghrib marks never triple-count.
/// Only SAVED rows count; an unmarked roster no longer reads as
/// everyone-present.
final teacherTodayPresentProvider = FutureProvider<int>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return 0;
  final classIds = ref.watch(teacherAssignedClassIdsProvider);
  if (classIds.isEmpty) return 0;
  final counts =
      await ref.watch(attendanceRepositoryProvider).getDailyStatusCounts(
            classIds: classIds,
            date: DateTime.now(),
            tenantId: tenantId,
          );
  return counts.present;
});

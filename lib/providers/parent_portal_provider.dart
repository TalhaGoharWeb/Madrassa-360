/// والدین پورٹل پروائیڈرز
/// Parent Portal Providers — link-table + tenant scoped (Phase 4).
///
/// Every provider here bails out (returns []) when
/// [currentTenantIdProvider] is null — the client never queries unscoped.
/// All rows are filtered by `tenant_id` AND by the guardian link
/// (`public.student_guardians`, migration 015), so a parent only ever
/// sees their own children. RLS is the server-side enforcement point;
/// these filters are the client-side companion.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/observability/app_logger.dart';
import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/network_timeout.dart';
import '../core/utils/paged_query.dart';
import '../data/models/announcement.dart';
import '../data/models/attendance_record.dart';
import '../data/models/attendance_status.dart';
import '../data/models/daily_records.dart';
import '../data/models/fee.dart';
import '../data/models/finance.dart';
import '../data/models/homework.dart';
import '../data/models/result.dart';
import '../data/models/student.dart';
import '../data/models/timetable.dart';
import 'auth_provider.dart';
import 'daily_records_provider.dart';
import 'homework_provider.dart';
import 'timetable_provider.dart';

/// Arguments for scoped attendance reads.
class ParentAttendanceArgs {
  /// The child whose attendance is read (must be the caller's own child).
  final String studentId;

  /// How many trailing days to fetch (0 = today only).
  final int days;

  const ParentAttendanceArgs({required this.studentId, this.days = 30});

  @override
  bool operator ==(Object other) =>
      other is ParentAttendanceArgs &&
      other.studentId == studentId &&
      other.days == days;

  @override
  int get hashCode => Object.hash(studentId, days);
}

// ─────────────────────────────────────────────
// Guardian link → own children
// ─────────────────────────────────────────────

/// Student ids linked to the signed-in guardian inside the active tenant
/// (via `public.student_guardians`). [] when logged out or tenant-less —
/// callers must never fall back to the legacy `parent_user_id` column or
/// to an unscoped query.
final parentChildIdsProvider = FutureProvider<List<String>>((ref) async {
  final userId = ref.watch(currentUserProvider)?.id;
  final tenantId = ref.watch(currentTenantIdProvider);
  if (userId == null || tenantId == null) return <String>[];

  try {
    return await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('student_guardians')
          .select('student_id')
          .eq('guardian_user_id', userId)
          .eq('tenant_id', tenantId)
          .order('student_id')
          .range(from, to),
      (r) => r['student_id'] as String,
    );
  } catch (e) {
    AppLogger().warning('parentChildIdsProvider failed', error: e);
    // Wave H: never fake-empty — the portal/fee-history error
    // branches (honest Urdu + retry) were dead while this
    // swallowed the failure into an empty list.
    rethrow;
  }
});

/// The parent's own children (tenant-scoped, link-scoped), with class
/// and darja names joined for display. The darja name rides the
/// classes→darjas FK (proven pattern, daily-records listClasses);
/// students.darja_id has no declared FK in the migration chain, so a
/// direct students→darjas embed is not safe to assume.
final parentChildrenProvider = FutureProvider<List<Student>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) return <Student>[];

  try {
    final rows = await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('students')
          .select('*, classes!students_class_id_fkey(name, '
              'darjas!classes_darja_id_fkey(name))')
          .eq('tenant_id', tenantId)
          .inFilter('id', childIds)
          .isFilter('deleted_at', null)
          .order('roll_no')
          .order('id')
          .range(from, to),
      (r) => r,
    );
    return rows.map((m) {
      final student = Student.fromJson(m);
      final darja = (m['classes'] as Map?)?['darjas'];
      final darjaName = darja is Map ? darja['name'] as String? : null;
      return (darjaName == null || darjaName.isEmpty)
          ? student
          : student.copyWith(darjaName: darjaName);
    }).toList();
  } catch (e) {
    AppLogger().warning('parentChildrenProvider failed', error: e);
    // Wave H: never fake-empty — the portal/fee-history error
    // branches (honest Urdu + retry) were dead while this
    // swallowed the failure into an empty list.
    rethrow;
  }
});

// ─────────────────────────────────────────────
// Scoped child data
// ─────────────────────────────────────────────

/// Fee records for the parent's own children only.
final parentFeesProvider = FutureProvider<List<Fee>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) return <Fee>[];

  try {
    return await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('fees')
          .select()
          .eq('tenant_id', tenantId)
          .inFilter('student_id', childIds)
          .isFilter('deleted_at', null)
          .order('month', ascending: false)
          .order('id')
          .range(from, to),
      Fee.fromJson,
    );
  } catch (e) {
    AppLogger().warning('parentFeesProvider failed', error: e);
    // Wave H: never fake-empty — the portal/fee-history error
    // branches (honest Urdu + retry) were dead while this
    // swallowed the failure into an empty list.
    rethrow;
  }
});

/// Exam result rows for the parent's own children only.
final parentResultsProvider = FutureProvider<List<SubjectResult>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) return <SubjectResult>[];

  try {
    return await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('results')
          .select()
          .eq('tenant_id', tenantId)
          .inFilter('student_id', childIds)
          .isFilter('deleted_at', null)
          .order('id')
          .range(from, to),
      SubjectResult.fromJson,
    );
  } catch (e) {
    AppLogger().warning('parentResultsProvider failed', error: e);
    // Wave H: never fake-empty — the portal/fee-history error
    // branches (honest Urdu + retry) were dead while this
    // swallowed the failure into an empty list.
    rethrow;
  }
});

/// Attendance records for one of the parent's own children.
/// The [ParentAttendanceArgs.studentId] is re-checked against the
/// guardian link — a forged id that isn't the caller's child returns [].
final parentAttendanceProvider = FutureProvider.autoDispose
    .family<List<AttendanceRecord>, ParentAttendanceArgs>((ref, args) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || !childIds.contains(args.studentId)) {
    return <AttendanceRecord>[];
  }

  try {
    final since = DateTime.now().subtract(Duration(days: args.days));
    final from = since.toIso8601String().substring(0, 10);
    final rows = await fetchAllPages(
      (fromRow, toRow) => SupabaseService.client
          .from('attendance')
          .select()
          .eq('tenant_id', tenantId)
          .eq('student_id', args.studentId)
          .gte('date', from)
          .isFilter('deleted_at', null)
          .order('date', ascending: false)
          .order('id')
          .range(fromRow, toRow),
      (r) => r,
    );
    return rows.map((m) {
      return AttendanceRecord(
        id: m['id'] as String?,
        tenantId: (m['tenant_id'] ?? '') as String,
        studentId: m['student_id'] as String,
        studentName: (m['student_name'] as String?) ?? '',
        studentRollNo: (m['student_roll_no'] as String?) ?? '',
        studentPhotoUrl: m['student_photo_url'] as String?,
        classId: (m['class_id'] ?? '') as String,
        teacherId: (m['teacher_id'] ?? '') as String,
        date: (m['date'] ?? '') as String,
        status: _parseAttendanceStatus(m['status'] as String?),
        note: m['note'] as String?,
        // Phase 13c: one row per timing register.
        timingId: m['timing_id'] as String?,
        timingKey: (m['timing_id'] as String?) ?? 'default',
      );
    }).toList();
  } catch (e) {
    AppLogger().warning('parentAttendanceProvider failed', error: e);
    return <AttendanceRecord>[];
  }
});

/// Parse the DB status string (same mapping as the attendance repository).
AttendanceStatus _parseAttendanceStatus(String? s) {
  switch (s) {
    case 'absent':
      return AttendanceStatus.absent;
    case 'leave':
      return AttendanceStatus.leave;
    case 'late':
      return AttendanceStatus.late;
    case 'present':
    default:
      return AttendanceStatus.present;
  }
}

/// Announcements for the parent portal: tenant-scoped, limited to targets
/// a parent may see (`all`, `parents`). The parent role holds
/// `notifications.view`, so RLS permits these rows server-side too.
final parentAnnouncementsProvider =
    FutureProvider<List<Announcement>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Announcement>[];

  try {
    // Bounded newest-50 window, target filtered server-side
    // (PERF-H3: previously every announcement ever posted).
    final rows = await SupabaseService.client
        .from('announcements')
        .select()
        .eq('tenant_id', tenantId)
        .inFilter('target', ['all', 'parents'])
        .isFilter('deleted_at', null)
        .order('created_at', ascending: false)
        .limit(50)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => Announcement.fromJson(r as Map<String, dynamic>))
        .where((a) =>
            a.target == AnnouncementTarget.all ||
            a.target == AnnouncementTarget.parents)
        .toList();
  } catch (e) {
    AppLogger().warning('parentAnnouncementsProvider failed', error: e);
    return <Announcement>[];
  }
});

/// Hifz progress (30-para tracker) for the parent's own children
/// (Phase 13a). Read-only. RLS (migration 069) allows the guardian
/// link (student_guardians) or the legacy parent_user_id fallback —
/// never another child's data.
final parentHifzProgressProvider =
    FutureProvider<Map<String, StudentHifzProgress>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) {
    return <String, StudentHifzProgress>{};
  }
  try {
    return await ref
        .watch(dailyRecordsRepositoryProvider)
        .hifzProgressForStudents(
          tenantId: tenantId,
          studentIds: childIds,
        );
  } catch (e) {
    AppLogger().warning('parentHifzProgressProvider failed', error: e);
    return <String, StudentHifzProgress>{};
  }
});

/// Recent namaz records for the parent's own children (Phase 13a),
/// newest first. Same RLS posture as [parentHifzProgressProvider].
final parentNamazRecentProvider =
    FutureProvider<List<NamazDailyRecord>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) return <NamazDailyRecord>[];
  try {
    return await ref
        .watch(dailyRecordsRepositoryProvider)
        .namazRecentForStudents(
          tenantId: tenantId,
          studentIds: childIds,
        );
  } catch (e) {
    AppLogger().warning('parentNamazRecentProvider failed', error: e);
    return <NamazDailyRecord>[];
  }
});

/// Recent hifz records for the parent's own children (Phase 14a),
/// newest first. Same RLS posture as [parentHifzProgressProvider].
final parentHifzRecentProvider =
    FutureProvider<List<HifzDailyRecord>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) return <HifzDailyRecord>[];
  try {
    return await ref
        .watch(dailyRecordsRepositoryProvider)
        .hifzRecentForStudents(
          tenantId: tenantId,
          studentIds: childIds,
          limit: 30,
        );
  } catch (e) {
    AppLogger().warning('parentHifzRecentProvider failed', error: e);
    return <HifzDailyRecord>[];
  }
});

/// Recent tarbiyat records for the parent's own children (Phase 14a),
/// newest first. Same RLS posture as [parentHifzProgressProvider].
final parentTarbiyatRecentProvider =
    FutureProvider<List<TarbiyatDailyRecord>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) return <TarbiyatDailyRecord>[];
  try {
    return await ref
        .watch(dailyRecordsRepositoryProvider)
        .tarbiyatRecentForStudents(
          tenantId: tenantId,
          studentIds: childIds,
          limit: 30,
        );
  } catch (e) {
    AppLogger().warning('parentTarbiyatRecentProvider failed', error: e);
    return <TarbiyatDailyRecord>[];
  }
});

/// Posted fee payments (receipts) for the parent's own children
/// (Phase 14a), newest first. Draft/void receipts never leave the
/// server for a parent: the query filters status='posted' AND
/// migration 069's payments SELECT policy enforces the same.
final parentPaymentsProvider = FutureProvider<List<Payment>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || childIds.isEmpty) return <Payment>[];

  try {
    return await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('payments')
          .select()
          .eq('tenant_id', tenantId)
          .inFilter('student_id', childIds)
          .eq('status', 'posted')
          .isFilter('deleted_at', null)
          .order('payment_date', ascending: false)
          .order('id')
          .range(from, to),
      Payment.fromJson,
    );
  } catch (e) {
    AppLogger().warning('parentPaymentsProvider failed', error: e);
    // Wave H: never fake-empty — the portal/fee-history error
    // branches (honest Urdu + retry) were dead while this
    // swallowed the failure into an empty list.
    rethrow;
  }
});

/// Published/locked exams in the tenant (Phase 14a) — labels for the
/// result rows. Draft exams are excluded client-side as well as by
/// the results RLS publish gate (058/069): a parent only ever sees
/// results the madrasa has published.
final parentPublishedExamsProvider = FutureProvider<List<Exam>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Exam>[];

  try {
    final exams = await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('exams')
          .select()
          .eq('tenant_id', tenantId)
          .inFilter('status', ['published', 'locked'])
          .isFilter('deleted_at', null)
          .order('exam_date', ascending: false)
          .order('id')
          .range(from, to),
      Exam.fromJson,
    );
    return exams.where((e) => e.status != ExamStatus.draft).toList();
  } catch (e) {
    AppLogger().warning('parentPublishedExamsProvider failed', error: e);
    // Wave H: never fake-empty — the portal/fee-history error
    // branches (honest Urdu + retry) were dead while this
    // swallowed the failure into an empty list.
    rethrow;
  }
});

/// One child's recent homework + own completion status (Phase
/// 14f). The child id is re-checked against the guardian link; RLS
/// (migration 073) allows the guardian only their child's class
/// assignments and their own child's completion rows — never
/// another child's marking.
class ParentHomeworkArgs {
  final String studentId;
  final String classId;

  const ParentHomeworkArgs({required this.studentId, required this.classId});

  @override
  bool operator ==(Object other) =>
      other is ParentHomeworkArgs &&
      other.studentId == studentId &&
      other.classId == classId;

  @override
  int get hashCode => Object.hash(studentId, classId);
}

final parentHomeworkProvider = FutureProvider.autoDispose.family<
    List<({Homework homework, HomeworkStatus? status})>,
    ParentHomeworkArgs>((ref, args) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || !childIds.contains(args.studentId)) {
    return const [];
  }
  try {
    final repo = ref.watch(homeworkRepositoryProvider);
    final assignments = await repo.recentHomeworkForClass(
      tenantId: tenantId,
      classId: args.classId,
    );
    final completions = await repo.completionsForHomework(
      tenantId: tenantId,
      homeworkIds: [for (final h in assignments) h.id],
    );
    return [
      for (final h in assignments)
        (
          homework: h,
          status: completions[h.id]?[args.studentId]?.status,
        ),
    ];
  } catch (e) {
    AppLogger().warning('parentHomeworkProvider failed', error: e);
    return const [];
  }
});

/// Child's class timetable (Phase 15a): periods + whole-week
/// entries. Guardian link re-checked client-side; RLS (075)
/// scopes entries to the child's class server-side.
final parentTimetableProvider = FutureProvider.autoDispose.family<
    ({
      List<TimetablePeriod> periods,
      List<TimetableEntry> entries,
    }),
    ParentHomeworkArgs>((ref, args) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  final childIds = await ref.watch(parentChildIdsProvider.future);
  if (tenantId == null || !childIds.contains(args.studentId)) {
    return (
      periods: const <TimetablePeriod>[],
      entries: const <TimetableEntry>[],
    );
  }
  try {
    final repo = ref.watch(timetableRepositoryProvider);
    final periods = await repo.listPeriods(tenantId: tenantId);
    final entries = await repo.entriesForClass(
      tenantId: tenantId,
      classId: args.classId,
    );
    return (periods: periods, entries: entries);
  } catch (e) {
    AppLogger().warning('parentTimetableProvider failed', error: e);
    return (
      periods: const <TimetablePeriod>[],
      entries: const <TimetableEntry>[],
    );
  }
});

// ─────────────────────────────────────────────
// Pure child-scoping helpers (Phase 14a)
// ─────────────────────────────────────────────
//
// The portal's client-side companion to RLS: every per-child view
// re-checks the guardian link before rendering, so a forged/deep-
// linked child id yields nothing even before the server is asked.

/// True only when [studentId] is one of the caller's linked children.
bool isLinkedChild(List<String> childIds, String studentId) =>
    childIds.contains(studentId);

/// Rows belonging to [studentId] — but ONLY when that child is
/// linked; an unlinked id always yields []. [studentIdOf] extracts
/// the row's student id.
List<T> scopeToLinkedChild<T>(
  List<T> rows,
  List<String> childIds,
  String studentId,
  String? Function(T row) studentIdOf,
) {
  if (!isLinkedChild(childIds, studentId)) return <T>[];
  return rows.where((r) => studentIdOf(r) == studentId).toList();
}

/// One calendar day's attendance across timings, collapsed with the
/// Phase 13c counting semantics: present/late in ANY timing counts
/// as attended (present beats late), else absent in any timing,
/// else leave.
class ParentAttendanceDay {
  final String date; // yyyy-MM-dd
  final List<AttendanceRecord> records; // one per timing register
  final AttendanceStatus dayStatus;

  const ParentAttendanceDay({
    required this.date,
    required this.records,
    required this.dayStatus,
  });
}

/// Group attendance rows by day (newest first) with the collapsed
/// day status. Rows for other students must already be scoped out.
List<ParentAttendanceDay> groupAttendanceByDay(List<AttendanceRecord> records) {
  final byDate = <String, List<AttendanceRecord>>{};
  for (final r in records) {
    byDate.putIfAbsent(r.date, () => []).add(r);
  }
  final dates = byDate.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final date in dates)
      ParentAttendanceDay(
        date: date,
        records: byDate[date]!,
        dayStatus: _collapseDayStatus(byDate[date]!),
      ),
  ];
}

AttendanceStatus _collapseDayStatus(List<AttendanceRecord> records) {
  var hasLate = false;
  var hasAbsent = false;
  for (final r in records) {
    switch (r.status) {
      case AttendanceStatus.present:
        return AttendanceStatus.present;
      case AttendanceStatus.late:
        hasLate = true;
      case AttendanceStatus.absent:
        hasAbsent = true;
      case AttendanceStatus.leave:
        break;
    }
  }
  if (hasLate) return AttendanceStatus.late;
  if (hasAbsent) return AttendanceStatus.absent;
  return AttendanceStatus.leave;
}

/// Day-status counts for one calendar month ('yyyy-MM' prefix).
/// Returns a record of (present, late, absent, leave) DAY counts —
/// a day with three timing registers still counts once.
({int present, int late, int absent, int leave}) attendanceMonthSummary(
  List<AttendanceRecord> records,
  String yearMonth,
) {
  var present = 0, late = 0, absent = 0, leave = 0;
  for (final day in groupAttendanceByDay(records)) {
    if (!day.date.startsWith(yearMonth)) continue;
    switch (day.dayStatus) {
      case AttendanceStatus.present:
        present++;
      case AttendanceStatus.late:
        late++;
      case AttendanceStatus.absent:
        absent++;
      case AttendanceStatus.leave:
        leave++;
    }
  }
  return (present: present, late: late, absent: absent, leave: leave);
}

/// One published exam's results for a child, aggregated.
class ParentExamResult {
  final Exam exam;
  final List<SubjectResult> subjects;

  const ParentExamResult({required this.exam, required this.subjects});

  double get totalObtained =>
      subjects.fold(0, (sum, s) => sum + s.marksObtained);
  double get totalMarks => subjects.fold(0, (sum, s) => sum + s.totalMarks);
  double get percentage =>
      totalMarks > 0 ? (totalObtained / totalMarks) * 100 : 0;
}

/// Group result rows under their published exams (newest exam
/// first). Rows whose exam is not in [publishedExams] (draft or
/// unknown) are dropped — defence in depth beside the RLS gate.
List<ParentExamResult> groupResultsByPublishedExam(
  List<SubjectResult> results,
  List<Exam> publishedExams,
) {
  final byId = {for (final e in publishedExams) e.id: e};
  final grouped = <String, List<SubjectResult>>{};
  for (final r in results) {
    if (!byId.containsKey(r.examId)) continue;
    grouped.putIfAbsent(r.examId, () => []).add(r);
  }
  final exams = grouped.keys.map((id) => byId[id]!).toList()
    ..sort((a, b) => b.examDate.compareTo(a.examDate));
  return [
    for (final exam in exams)
      ParentExamResult(exam: exam, subjects: grouped[exam.id]!),
  ];
}

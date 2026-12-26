/// طلباء پروائیڈر
/// Student Provider — repository-backed state management

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../core/observability/app_logger.dart';
import '../data/models/student.dart';
import '../data/repositories/student_repository.dart';
import '../data/repositories/storage_repository.dart';
import '../core/sync/sync_engine.dart';
import '../core/sync/sync_providers.dart';
import '../core/services/photo_url.dart';
import '../core/services/tenant_context.dart';
import '../services/photo_upload_service.dart';

// ─────────────────────────────────────────────
// Repository Provider
// ─────────────────────────────────────────────

final studentRepositoryProvider = Provider<IStudentRepository>((ref) {
  return LocalStudentRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(syncEngineProvider),
  );
});

// ─────────────────────────────────────────────
// All Students
// ─────────────────────────────────────────────

final allStudentsProvider = FutureProvider<List<Student>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Student>[];
  final repo = ref.watch(studentRepositoryProvider);
  return repo.getAllStudents(tenantId: tenantId);
});

/// Graduated students only (alumni screen). PERF (expensive build):
/// the status filter runs once per roster change here, not on every
/// alumni-screen rebuild/keystroke; the screen only applies its
/// search query over this already-small list.
final graduatedStudentsProvider = Provider<AsyncValue<List<Student>>>((ref) {
  return ref.watch(allStudentsProvider).whenData(
        (students) =>
            students.where((s) => s.status == Student.statusGraduated).toList(),
      );
});

// ─────────────────────────────────────────────
// Admin Register filtering (REG-P3-065, REG-P2-042)
// ─────────────────────────────────────────────

/// Rows per server-side register page (REG-P2-042).
const kStudentRegisterPageSize = 50;

/// The admin register's committed filter state.
///
/// Built from the screen's debounced search text + chips + pager.
/// [query] is the COMMITTED value — the screen debounces keystrokes
/// for 300 ms before rebuilding this filter, so typing never refilters.
class StudentRegisterFilter {
  const StudentRegisterFilter({
    this.className = 'all',
    this.status = 'all',
    this.query = '',
    this.page = 0,
  });

  /// 'all' or an exact class name.
  final String className;

  /// 'all' | 'active' | 'inactive'.
  final String status;

  /// Committed (debounced) search text, already trimmed.
  final String query;

  /// 0-based server-side page.
  final int page;

  @override
  bool operator ==(Object other) =>
      other is StudentRegisterFilter &&
      other.className == className &&
      other.status == status &&
      other.query == query &&
      other.page == page;

  @override
  int get hashCode => Object.hash(className, status, query, page);
}

/// The register page for one filter: this page's rows + the chip list
/// + the full matching count.
class StudentRegisterView {
  const StudentRegisterView({
    required this.students,
    required this.classNames,
    required this.total,
    required this.hasMore,
  });

  /// This page's rows, in roll-number order.
  final List<Student> students;

  /// Distinct non-empty class names in the FULL register — from a
  /// SELECT DISTINCT, never from the loaded page, so the chip list
  /// does not collapse when a class is selected or a later page
  /// is showing.
  final List<String> classNames;

  /// Rows matching the filter across ALL pages.
  final int total;

  /// True when at least one more page exists after this one.
  final bool hasMore;
}

/// Server-paged register view (REG-P2-042): filter in, page out.
///
/// Class/status/search filtering runs in SQL
/// ([IStudentRepository.searchStudentsPage]) — the roster itself is
/// never loaded whole. The screen only watches this provider; the
/// search text the provider sees is the screen's debounced (committed)
/// value, so typing never refilters per keystroke (REG-P3-065).
final studentRegisterViewProvider = FutureProvider.autoDispose
    .family<StudentRegisterView, StudentRegisterFilter>((ref, filter) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return const StudentRegisterView(
      students: [],
      classNames: [],
      total: 0,
      hasMore: false,
    );
  }
  final repo = ref.watch(studentRepositoryProvider);
  final results = await Future.wait([
    repo.searchStudentsPage(
      tenantId: tenantId,
      className: filter.className == 'all' ? null : filter.className,
      status: filter.status == 'all' ? null : filter.status,
      query: filter.query.isEmpty ? null : filter.query,
      limit: kStudentRegisterPageSize,
      offset: filter.page * kStudentRegisterPageSize,
    ),
    repo.getDistinctClassNames(tenantId: tenantId),
  ]);
  final page = results[0] as StudentPage;
  final classNames = results[1] as List<String>;
  return StudentRegisterView(
    students: page.students,
    classNames: classNames,
    total: page.total,
    hasMore: page.hasMore,
  );
});

// ─────────────────────────────────────────────
// Students by Class (family provider keyed by classId)
// ─────────────────────────────────────────────

final studentsByClassProvider = FutureProvider.autoDispose
    .family<List<Student>, String>((ref, classId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Student>[];
  final repo = ref.watch(studentRepositoryProvider);
  return repo.getStudentsByClass(classId, tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Students by Darja (family provider keyed by darjaId)
// ─────────────────────────────────────────────

final studentsByDarjaProvider = FutureProvider.autoDispose
    .family<List<Student>, String>((ref, darjaId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Student>[];
  final repo = ref.watch(studentRepositoryProvider);
  return repo.getStudentsByDarja(darjaId, tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Single Student (family provider keyed by studentId)
// ─────────────────────────────────────────────

final studentByIdProvider =
    FutureProvider.autoDispose.family<Student?, String>((ref, studentId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  final repo = ref.watch(studentRepositoryProvider);
  return repo.getStudentById(studentId, tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Student Mutations Notifier
// ─────────────────────────────────────────────

class StudentNotifier extends AsyncNotifier<void> {
  @override
  Future<void> build() async {}

  Future<Student> save(Student student) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) throw StateError('No active tenant');
    final repo = ref.read(studentRepositoryProvider);
    final saved = await repo.upsertStudent(student, tenantId: tenantId);
    // Invalidate relevant caches
    ref.invalidate(allStudentsProvider);
    ref.invalidate(studentRegisterViewProvider);
    ref.invalidate(studentsByClassProvider(student.classId));
    ref.invalidate(studentsByDarjaProvider(student.darjaId));
    return saved;
  }

  Future<void> delete(String studentId) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) throw StateError('No active tenant');
    final repo = ref.read(studentRepositoryProvider);
    final student = await repo.getStudentById(studentId, tenantId: tenantId);
    await repo.deleteStudent(studentId, tenantId: tenantId);
    ref.invalidate(allStudentsProvider);
    ref.invalidate(studentRegisterViewProvider);
    if (student != null) {
      ref.invalidate(studentsByClassProvider(student.classId));
      ref.invalidate(studentsByDarjaProvider(student.darjaId));
    }
  }

  /// Upload a profile photo and point the student record at its
  /// storage PATH (sweep W2 #4 — the bucket is private, so the old
  /// public URL never rendered; display signs the path).
  ///
  /// Online: the upload-image Edge Function validates and stores
  /// the bytes and writes photo_url server-side; the local row +
  /// queued update carry the same path. Offline / not-yet-synced
  /// record: bytes are staged in `pending_uploads` and the queued
  /// update carries '_pending_upload_id', so the engine uploads
  /// the bytes BEFORE pushing the row. On web there is no staging
  /// filesystem, so the fallback uploads the bytes directly; if
  /// that fails the photo is NOT saved and null is returned (the
  /// caller tells the user — never a silent "queued" claim).
  /// Returns the storage path.
  Future<String?> uploadPhoto(String studentId, XFile photo) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return null;
    try {
      final db = ref.read(appDatabaseProvider);
      final row = await LocalRows.byId(db, 'students', tenantId, studentId);
      if (row == null) return null;

      final edge = await tryEdgePhotoUpload(
        tenantId: tenantId,
        kind: PhotoKind.student,
        entityId: studentId,
        photo: photo,
      );
      final String path;
      String? uploadId;
      switch (edge) {
        case PhotoEdgeDenied(:final reason):
          AppLogger().warning('StudentNotifier.uploadPhoto denied: $reason');
          return null;
        case PhotoEdgeStored(path: final storedPath):
          path = storedPath;
        case PhotoEdgeUnavailable():
          final ext = photo.name.split('.').last.toLowerCase();
          path = photoStoragePath(PhotoKind.student,
              tenantId: tenantId, entityId: studentId, extension: ext);
          final stagedPath = await PendingUploadQueue.stagePhoto(
              tenantId, photo, '$studentId.$ext');
          if (stagedPath != null) {
            uploadId = await PendingUploadQueue.enqueueUpload(
              db,
              tenantId: tenantId,
              localPath: stagedPath,
              bucket: PhotoKind.student.bucket,
              destPath: path,
            );
          } else {
            // Web: no offline staging — upload the bytes now or
            // fail honestly (row must not point at missing bytes).
            try {
              await PendingUploadQueue.uploadBytesDirect(
                bucket: PhotoKind.student.bucket,
                destPath: path,
                bytes: await photo.readAsBytes(),
              );
            } catch (e) {
              AppLogger().warning(
                  'StudentNotifier.uploadPhoto web direct upload failed',
                  error: e);
              return null;
            }
          }
      }

      final engine = ref.read(syncEngineProvider);
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final data = <String, dynamic>{
        ...(row['_data'] as Map<String, dynamic>),
        'photo_url': path,
      };
      final baseRev =
          await SyncQueue.currentRevision(db, 'students', tenantId, studentId);
      await db.transaction(() async {
        await SyncEngine.writeLocalRow(
          db,
          table: 'students',
          id: studentId,
          tenantId: tenantId,
          indexed: {
            'name': row['name'],
            'roll_no': row['roll_no'],
            'class_id': row['class_id'],
          },
          data: data,
        );
        await SyncQueue.enqueue(
          db,
          tenantId: tenantId,
          entity: 'students',
          entityId: studentId,
          operation: 'update',
          payload: {
            ...data,
            'id': studentId,
            'tenant_id': tenantId,
            'updated_at': nowIso,
            if (uploadId != null) '_pending_upload_id': uploadId,
          },
          baseRevision: baseRev,
        );
      });
      engine?.notifyLocalChange();
      unawaited(engine?.syncNow() ?? Future.value());
      ref.invalidate(allStudentsProvider);
      ref.invalidate(studentRegisterViewProvider);
      return path;
    } catch (e) {
      AppLogger().warning('StudentNotifier.uploadPhoto failed', error: e);
      return null;
    }
  }
}

final studentNotifierProvider =
    AsyncNotifierProvider<StudentNotifier, void>(StudentNotifier.new);

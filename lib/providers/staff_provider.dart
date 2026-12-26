/// عملہ پروائیڈر
/// Staff Provider — repository-backed state management

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../core/observability/app_logger.dart';
import '../data/models/staff.dart';
import '../data/repositories/staff_repository.dart';
import '../data/repositories/storage_repository.dart';
import '../core/sync/sync_providers.dart';
import '../core/services/photo_url.dart';
import '../core/services/tenant_context.dart';
import '../services/photo_upload_service.dart';

// ─────────────────────────────────────────────
// Repository Provider
// ─────────────────────────────────────────────

final staffRepositoryProvider = Provider<IStaffRepository>((ref) {
  return LocalStaffRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(syncEngineProvider),
  );
});

// ─────────────────────────────────────────────
// All Staff
// ─────────────────────────────────────────────

final allStaffProvider = FutureProvider<List<Staff>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <Staff>[];
  final repo = ref.watch(staffRepositoryProvider);
  return repo.getStaff(tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Single Staff Member
// ─────────────────────────────────────────────

final staffByIdProvider =
    FutureProvider.autoDispose.family<Staff?, String>((ref, staffId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  final repo = ref.watch(staffRepositoryProvider);
  return repo.getStaffById(staffId, tenantId: tenantId);
});

// ─────────────────────────────────────────────
// Staff Mutations Notifier
// ─────────────────────────────────────────────

class StaffNotifier extends AsyncNotifier<void> {
  @override
  Future<void> build() async {}

  Future<Staff> save(Staff staff) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) throw StateError('No active tenant');
    final repo = ref.read(staffRepositoryProvider);
    final saved = await repo.upsertStaff(staff, tenantId: tenantId);
    ref.invalidate(allStaffProvider);
    return saved;
  }

  Future<void> delete(String staffId) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) throw StateError('No active tenant');
    final repo = ref.read(staffRepositoryProvider);
    await repo.deleteStaff(staffId, tenantId: tenantId);
    ref.invalidate(allStaffProvider);
  }

  /// Upload a profile photo and point the staff record at its
  /// storage PATH (sweep W2 #4 — private bucket; the old public
  /// URL never rendered, display signs the path). Online via the
  /// upload-image Edge Function; offline / not-yet-synced via the
  /// staged `pending_uploads` queue ('_pending_upload_id' holds
  /// the row push until the bytes land). On web there is no staging
  /// filesystem, so the fallback uploads the bytes directly; if
  /// that fails the photo is NOT saved and null is returned (the
  /// caller tells the user — never a silent "queued" claim).
  /// Returns the storage path.
  Future<String?> uploadPhoto(String staffId, XFile photo) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return null;
    try {
      final repo = ref.read(staffRepositoryProvider);
      final existing = await repo.getStaffById(staffId, tenantId: tenantId);
      if (existing == null) return null;

      final edge = await tryEdgePhotoUpload(
        tenantId: tenantId,
        kind: PhotoKind.staff,
        entityId: staffId,
        photo: photo,
      );
      final String path;
      String? uploadId;
      switch (edge) {
        case PhotoEdgeDenied(:final reason):
          AppLogger().warning('StaffNotifier.uploadPhoto denied: $reason');
          return null;
        case PhotoEdgeStored(path: final storedPath):
          path = storedPath;
        case PhotoEdgeUnavailable():
          final ext = photo.name.split('.').last.toLowerCase();
          path = photoStoragePath(PhotoKind.staff,
              tenantId: tenantId, entityId: staffId, extension: ext);
          final stagedPath = await PendingUploadQueue.stagePhoto(
              tenantId, photo, '$staffId.$ext');
          if (stagedPath != null) {
            final db = ref.read(appDatabaseProvider);
            uploadId = await PendingUploadQueue.enqueueUpload(
              db,
              tenantId: tenantId,
              localPath: stagedPath,
              bucket: PhotoKind.staff.bucket,
              destPath: path,
            );
          } else {
            // Web: no offline staging — upload the bytes now or
            // fail honestly (row must not point at missing bytes).
            try {
              await PendingUploadQueue.uploadBytesDirect(
                bucket: PhotoKind.staff.bucket,
                destPath: path,
                bytes: await photo.readAsBytes(),
              );
            } catch (e) {
              AppLogger().warning(
                  'StaffNotifier.uploadPhoto web direct upload failed',
                  error: e);
              return null;
            }
          }
      }
      await repo.upsertStaff(existing.copyWith(photoUrl: path),
          tenantId: tenantId, pendingUploadId: uploadId);
      ref.invalidate(allStaffProvider);
      return path;
    } catch (e) {
      AppLogger().warning('StaffNotifier.uploadPhoto failed', error: e);
      return null;
    }
  }
}

final staffNotifierProvider =
    AsyncNotifierProvider<StaffNotifier, void>(StaffNotifier.new);

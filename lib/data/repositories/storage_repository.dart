/// اسٹوریج ریپوزیٹری
/// PendingUploadQueue — Phase 5 offline-first storage uploads.
///
/// DESIGN: the app NEVER writes file bytes to Supabase Storage directly
/// from the UI thread. Instead a photo (or any upload) flows through
/// three decoupled steps:
///
///   1. [stagePhoto] — copy the picked bytes into app-private storage
///      (`<appSupport>/Madrassa360/uploads/<tenantId>/<fileName>`).
///   2. [enqueueUpload] / [enqueueDelete] — insert a row in the local
///      `pending_uploads` table (`op`: 'upload'/'delete', `status`:
///      'pending'). Returns the upload id.
///   3. The DB row that references the file carries the FUTURE public URL
///      (see [publicUrl]) plus a `_pending_upload_id` hint in its queued
///      payload. The sync engine performs the actual byte upload first and
///      only then pushes any queue row whose payload carries that
///      `_pending_upload_id`.
///
/// ORDERING RULE (why the hold exists): the file bytes stay on local
/// disk, but the DB row references the public URL — which is only valid
/// AFTER the bytes reach the bucket. Pushing the row first would publish
/// a dead URL (or, on the server, violate NOT NULL photo constraints).
/// Holding the row behind the upload guarantees URL validity when the
/// row lands. The `pending_uploads` row is the engine's unit of retry:
/// byte upload → flip to 'done' → release dependent queue rows.
///
/// WEB: a browser has no app-private filesystem the sync engine could
/// re-read, and this phase adds no IndexedDB byte store. [stagePhoto]
/// therefore returns null on web and the caller uploads the bytes
/// directly via [uploadBytesDirect] — the same direct-storage write
/// the native fallback ultimately performs, just without the offline
/// queue. If that direct upload fails (offline), the caller surfaces
/// the failure; nothing claims the photo was queued.

import 'package:drift/drift.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FileOptions;
import 'package:uuid/uuid.dart';

import '../../data/local/app_database.dart';
import '../../core/services/supabase_service.dart';
import 'upload_staging.dart';

class PendingUploadQueue {
  PendingUploadQueue._();

  /// Stage [photo]'s bytes in app-private storage:
  /// `<appSupport>/Madrassa360/uploads/<tenantId>/<fileName>`
  /// (directories created as needed). Returns the staged path, or
  /// null on web where staging is impossible (see library doc) —
  /// the caller then uploads directly via [uploadBytesDirect].
  static Future<String?> stagePhoto(
      String tenantId, XFile photo, String fileName) async {
    final bytes = await photo.readAsBytes();
    return stageUploadBytes(
        tenantId: tenantId, fileName: fileName, bytes: bytes);
  }

  /// Upload [bytes] straight to [bucket]/[destPath] (upsert — the
  /// same write the sync engine performs for a staged upload).
  /// This is the web fallback when [stagePhoto] returns null; it
  /// throws on failure so the caller can report honestly instead
  /// of pointing a DB row at bytes that never landed.
  static Future<void> uploadBytesDirect({
    required String bucket,
    required String destPath,
    required Uint8List bytes,
  }) async {
    await SupabaseService.client.storage.from(bucket).uploadBinary(
          destPath,
          bytes,
          fileOptions: const FileOptions(upsert: true),
        );
  }

  /// Insert an upload job into `pending_uploads` (status 'pending') and
  /// return the upload id. Callers stamp this id as `_pending_upload_id`
  /// in the queued payload of the DB row that will reference the file's
  /// public URL, so the engine uploads the bytes BEFORE pushing that row.
  /// [localPath] is the staged file's path (from [stagePhoto]).
  static Future<String> enqueueUpload(
    AppDatabase db, {
    required String tenantId,
    required String localPath,
    required String bucket,
    required String destPath,
  }) async {
    final id = const Uuid().v4();
    await db.customInsert(
      'INSERT INTO pending_uploads '
      '(id, tenant_id, local_path, bucket, dest_path, op, status, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(id),
        Variable.withString(tenantId),
        Variable.withString(localPath),
        Variable.withString(bucket),
        Variable.withString(destPath),
        Variable.withString('upload'),
        Variable.withString('pending'),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
    return id;
  }

  /// Insert a storage-delete job into `pending_uploads` (status 'pending').
  static Future<void> enqueueDelete(
    AppDatabase db, {
    required String tenantId,
    required String bucket,
    required String destPath,
  }) async {
    await db.customInsert(
      'INSERT INTO pending_uploads '
      '(id, tenant_id, local_path, bucket, dest_path, op, status, created_at) '
      'VALUES (?, ?, NULL, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(const Uuid().v4()),
        Variable.withString(tenantId),
        Variable.withString(bucket),
        Variable.withString(destPath),
        Variable.withString('delete'),
        Variable.withString('pending'),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
  }

  /// The future public URL of a file at [destPath] in [bucket]. Pure local
  /// computation — no network. Only valid once the upload completes; that
  /// is exactly why DB rows carrying this URL are held behind the upload
  /// (see the ORDERING RULE above).
  static String publicUrl(String bucket, String destPath) =>
      SupabaseService.client.storage.from(bucket).getPublicUrl(destPath);
}

/// Web upload staging: there is no app-private filesystem a later
/// sync pass could re-read bytes from (the sync engine reads
/// `pending_uploads.local_path` with dart:io File on native), and
/// this phase deliberately adds no IndexedDB byte store. Staging
/// therefore reports "cannot stage" (null) and the caller uploads
/// the bytes directly, surfacing failure honestly instead of
/// claiming the photo was queued offline.
library;

import 'dart:typed_data';

/// Always null on web — see library doc.
Future<String?> stageUploadBytes({
  required String tenantId,
  required String fileName,
  required Uint8List bytes,
}) async =>
    null;

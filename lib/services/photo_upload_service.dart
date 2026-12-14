/// تصویر اپ لوڈ — Edge Function پہلے، آف لائن قطار بعد میں
/// Student/staff photo upload (sweep W2 #4).
///
/// Online path: the hardened `upload-image` Edge Function
/// (kind student_photo/staff_photo) validates JWT, membership,
/// permission, magic bytes and dimensions server-side, stores the
/// bytes in the PRIVATE bucket, writes `photo_url` = storage path
/// itself, and returns that path.
///
/// Fallback path (offline, record not synced to the server yet,
/// function unavailable, or photo over the function's 2 MiB cap):
/// the caller stages the bytes in `pending_uploads` exactly as
/// before, but stores the storage PATH in `photo_url` instead of
/// the old public URL (which never rendered from a private
/// bucket). Display signs the path either way (photo_url.dart).
///
/// A definitive server refusal (403 forbidden, 400 bad_image) is
/// NOT fallen back — routing around it through direct storage
/// would circumvent the permission/validation the function exists
/// to enforce.
library;

import 'dart:convert';

import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/observability/app_logger.dart';
import '../core/services/photo_url.dart';
import '../core/services/supabase_service.dart';

/// Outcome of the Edge Function attempt.
sealed class PhotoEdgeResult {
  const PhotoEdgeResult();
}

/// Stored server-side; [path] is the storage path to keep locally.
class PhotoEdgeStored extends PhotoEdgeResult {
  const PhotoEdgeStored(this.path);
  final String path;
}

/// Server definitively refused (permission / invalid image).
/// Caller must not fall back to direct storage.
class PhotoEdgeDenied extends PhotoEdgeResult {
  const PhotoEdgeDenied(this.reason);
  final String reason;
}

/// Edge path unavailable for a transient/structural reason —
/// caller stages the offline pending-upload instead.
class PhotoEdgeUnavailable extends PhotoEdgeResult {
  const PhotoEdgeUnavailable(this.reason);
  final String reason;
}

/// Try the `upload-image` Edge Function for one photo.
Future<PhotoEdgeResult> tryEdgePhotoUpload({
  required String tenantId,
  required PhotoKind kind,
  required String entityId,
  required XFile photo,
  SupabaseClient? client,
}) async {
  final List<int> bytes;
  try {
    bytes = await photo.readAsBytes();
  } catch (e) {
    AppLogger().warning('photo upload: cannot read picked file', error: e);
    return const PhotoEdgeDenied('unreadable_file');
  }
  if (bytes.isEmpty) return const PhotoEdgeDenied('empty_file');
  try {
    final res = await (client ?? SupabaseService.client).functions.invoke(
      'upload-image',
      body: {
        'tenant_id': tenantId,
        'kind': kind == PhotoKind.student ? 'student_photo' : 'staff_photo',
        'entity_id': entityId,
        'content_base64': base64Encode(bytes),
      },
    );
    final data = res.data;
    if (data is Map && data['ok'] == true) {
      final path = data['path'] as String?;
      if (path != null && path.isNotEmpty) return PhotoEdgeStored(path);
    }
    // 2xx with an unexpected shape: treat as unavailable, the
    // staged path still lands the photo.
    AppLogger().warning('photo upload: unexpected edge response: $data');
    return const PhotoEdgeUnavailable('bad_response');
  } on FunctionException catch (e) {
    final code = _edgeErrorCode(e);
    AppLogger()
        .warning('photo upload: edge rejected status=${e.status} code=$code');
    // Definitive refusals — never route around them.
    if (e.status == 401 ||
        e.status == 403 ||
        code == 'forbidden' ||
        code == 'bad_image' ||
        code == 'invalid_kind' ||
        code == 'invalid_input') {
      return PhotoEdgeDenied(code ?? 'http_${e.status}');
    }
    // entity_not_found (record not synced yet), too_large (over the
    // 2 MiB function cap), 404 function-not-deployed, 429, 5xx:
    // the staged pending-upload remains correct and offline-safe.
    return PhotoEdgeUnavailable(code ?? 'http_${e.status}');
  } catch (e) {
    // Network failure / offline: stage it.
    AppLogger().warning('photo upload: edge unreachable', error: e);
    return const PhotoEdgeUnavailable('unreachable');
  }
}

/// Extract `{error: code}` from a FunctionException (shape varies
/// by supabase_flutter version — defensive, mirrors role_ux).
String? _edgeErrorCode(FunctionException e) {
  try {
    final details = (e as dynamic).details;
    if (details is Map) {
      final code = details['error'];
      if (code is String && code.isNotEmpty) return code;
      final nested = details['data'];
      if (nested is Map && nested['error'] is String) {
        return nested['error'] as String;
      }
    }
    if (details is String && details.isNotEmpty) {
      final decoded = jsonDecode(details);
      if (decoded is Map && decoded['error'] is String) {
        return decoded['error'] as String;
      }
    }
  } catch (err) {
    AppLogger().warning('photo upload: error-code parse failed', error: err);
  }
  return null;
}

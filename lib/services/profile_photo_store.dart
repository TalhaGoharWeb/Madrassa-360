/// پروفائل تصویر ذخیرہ
/// Local profile-photo storage, bytes-based for web.
///
/// The profile/console screens used to persist the picked photo's
/// file PATH (`profile_photo_path`) and render it with Image.file —
/// meaningless in a browser, where an XFile has no usable path.
/// The photo bytes now live base64-encoded in SharedPreferences
/// (`profile_photo_bytes_b64`; localStorage on web) and render via
/// Image.memory/MemoryImage everywhere. Picks are already bounded
/// (imageQuality 70, maxWidth 1600 via pickGalleryImage), so the
/// stored value stays a few hundred KB.
///
/// Migration: a legacy path value is read once on native, migrated
/// to the bytes key, and the path key removed. On web the legacy
/// path is simply dropped (the file is on another device).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import 'profile_photo_legacy_stub.dart'
    if (dart.library.io) 'profile_photo_legacy_io.dart';

/// SharedPreferences key holding the base64 photo bytes.
const String kProfilePhotoBytesKey = 'profile_photo_bytes_b64';

/// Pre-web key holding a filesystem path (migrated away on load).
const String kLegacyProfilePhotoPathKey = 'profile_photo_path';

/// Load the stored profile photo bytes, migrating a legacy path
/// value when present. Null when no photo is stored/readable.
Future<Uint8List?> loadProfilePhotoBytes() async {
  final prefs = await SharedPreferences.getInstance();
  final encoded = prefs.getString(kProfilePhotoBytesKey);
  if (encoded != null && encoded.isNotEmpty) {
    try {
      final bytes = base64Decode(encoded);
      if (bytes.isNotEmpty) return bytes;
    } catch (_) {
      // Corrupt value — fall through to legacy/no photo.
    }
  }
  final legacyPath = prefs.getString(kLegacyProfilePhotoPathKey);
  if (legacyPath == null || legacyPath.isEmpty) return null;
  final bytes = await readLegacyProfilePhotoBytes(legacyPath);
  await prefs.remove(kLegacyProfilePhotoPathKey);
  if (bytes == null) return null;
  await saveProfilePhotoBytes(bytes);
  return bytes;
}

/// Persist [bytes] as the profile photo. Returns false when the
/// platform store refuses (e.g. browser localStorage quota) so the
/// caller can say so instead of claiming the photo saved.
Future<bool> saveProfilePhotoBytes(Uint8List bytes) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(
      kProfilePhotoBytesKey,
      base64Encode(bytes),
    );
    if (ok) await prefs.remove(kLegacyProfilePhotoPathKey);
    return ok;
  } catch (_) {
    return false;
  }
}

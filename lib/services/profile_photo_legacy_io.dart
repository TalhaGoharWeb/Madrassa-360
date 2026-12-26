/// Native legacy read: older builds stored the picked photo's file
/// PATH in SharedPreferences. Read those bytes once so the store can
/// migrate them to the bytes-based key (web has no such path).
library;

import 'dart:io';
import 'dart:typed_data';

Future<Uint8List?> readLegacyProfilePhotoBytes(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    return bytes.isEmpty ? null : bytes;
  } catch (_) {
    return null;
  }
}

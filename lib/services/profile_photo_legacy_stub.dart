/// Web: a legacy `profile_photo_path` value names a file on some
/// other device's filesystem — unreadable here. Returns null; the
/// profile simply shows its initial until a photo is picked again
/// (new picks store bytes, see profile_photo_store.dart).
library;

import 'dart:typed_data';

Future<Uint8List?> readLegacyProfilePhotoBytes(String path) async => null;

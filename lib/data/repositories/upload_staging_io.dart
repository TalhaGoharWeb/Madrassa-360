/// Native upload staging: copy the picked bytes into app-private
/// storage (`<appSupport>/Madrassa360/uploads/<tenantId>/<fileName>`)
/// so the sync engine can upload them later, offline-first. Same
/// layout the old `PendingUploadQueue.stageFile` File.copy produced;
/// bytes-based so no caller needs dart:io or an XFile path.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Write [bytes] to the staging path and return it.
Future<String?> stageUploadBytes({
  required String tenantId,
  required String fileName,
  required Uint8List bytes,
}) async {
  final supportDir = await getApplicationSupportDirectory();
  final dir = Directory(
    p.join(supportDir.path, 'Madrassa360', 'uploads', tenantId),
  );
  await dir.create(recursive: true);
  final staged = File(p.join(dir.path, fileName));
  await staged.writeAsBytes(bytes, flush: true);
  return staged.path;
}

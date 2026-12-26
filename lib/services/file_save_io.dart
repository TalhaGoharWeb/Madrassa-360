/// Native save: write bytes into the application documents
/// directory — the exact behaviour the audit/reports/certificates
/// screens had inline (path_provider + File) before the web phase.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// Write [bytes] to `<documents>/<fileName>`; returns the full path
/// so the UI can show WHERE it saved (WIN-M).
Future<String?> saveBytesToDocumentsImpl(
  String fileName,
  Uint8List bytes,
) async {
  final dir = await getApplicationDocumentsDirectory();
  final file = File('${dir.path}/$fileName');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

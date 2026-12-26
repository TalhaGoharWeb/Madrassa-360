/// Non-io fallback for [saveBytesToDocuments]: unreachable in
/// practice because the web branch of `file_save.dart` intercepts
/// kIsWeb before delegating here. Throws rather than pretending a
/// file was saved.
library;

import 'dart:typed_data';

Future<String?> saveBytesToDocumentsImpl(
  String fileName,
  Uint8List bytes,
) async {
  throw UnsupportedError(
    'saveBytesToDocuments: no documents directory on this platform',
  );
}

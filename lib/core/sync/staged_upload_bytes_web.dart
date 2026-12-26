/// Web staged-upload bytes.
///
/// There are no staged files on web. The one staged payload the web
/// build creates is a cloud backup copy, whose `local_path` is the
/// backup's stored-database name — its bytes are the exported SQLite
/// file. Anything else (e.g. a photo staged by a native build and
/// synced into this browser's database) honestly fails here and the
/// upload row is marked failed by the caller, never faked done.
library;

import 'dart:typed_data';

import '../platform/web_database_store.dart';

Future<Uint8List> readStagedUploadBytes(String localPath) async {
  final bytes = await exportStoredDatabase(localPath);
  if (bytes == null) {
    throw StateError(
      'staged upload "$localPath" is not a stored database in this '
      'browser; its bytes are unavailable on web',
    );
  }
  return bytes;
}

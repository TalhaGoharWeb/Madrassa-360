/// Native staged-upload bytes: read the staged file.
library;

import 'dart:io';
import 'dart:typed_data';

Future<Uint8List> readStagedUploadBytes(String localPath) =>
    File(localPath).readAsBytes();

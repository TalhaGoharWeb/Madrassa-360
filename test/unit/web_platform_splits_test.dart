/// Web phase worker A: conditional-import splits (data/core layer).
///
/// Native-side pins for the platform-neutral APIs the web
/// implementations mirror: parked-database naming (shared by native
/// files and web stored databases), transport-error classification,
/// and the web stored-database stub honestly refusing on native.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/backup/backup_platform.dart';
import 'package:madrasa_360/core/errors/transport_error.dart';
import 'package:madrasa_360/core/platform/web_database_store.dart';
import 'package:madrasa_360/data/local/database_provider.dart';

void main() {
  group('parked database naming (native file = web stored name)', () {
    test('quarantine name is sanitized, stamped, extension-free', () {
      final name = quarantineDatabaseBaseName(
        'user@example.com/../evil',
        DateTime.utc(2026, 12, 26, 13, 20, 39, 123),
      );
      expect(name, 'madrassa360-quarantine-userexam-20261226-132039-123');
      expect(name.contains('/'), isFalse);
      expect(name.contains('.'), isFalse);
    });

    test('short labels are zero-padded to 8 chars', () {
      expect(quarantineLabelSegment('ab'), 'ab000000');
      expect(quarantineLabelSegment('pre-restore'), 'pre-rest');
    });

    test('live database name is stable', () {
      expect(liveDatabaseName, 'madrassa360');
    });
  });

  group('transport error classification', () {
    test('socket and TLS failures classify; others do not', () {
      expect(
        classifyTransportError(const SocketException('down'))?.$1,
        'socket',
      );
      expect(
        classifyTransportError(const HandshakeException('bad cert'))?.$1,
        'tls',
      );
      expect(classifyTransportError(StateError('nope')), isNull);
    });
  });

  group('web stored-database API on native', () {
    test('refuses honestly instead of faking success', () async {
      expect(() => listStoredDatabases(), throwsUnsupportedError);
      expect(() => storedDatabaseExists('madrassa360'), throwsUnsupportedError);
      expect(() => deleteStoredDatabase('madrassa360'), throwsUnsupportedError);
    });

    test('asset URIs match the vendored web files', () {
      expect(sqlite3WasmUri.path, 'sqlite3.wasm');
      expect(driftWorkerUri.path, 'drift_worker.js');
    });
  });

  group('backup platform (native)', () {
    test('cloud copy is supported via the pending-uploads queue', () {
      expect(BackupPlatform.supportsCloudCopy, isTrue);
    });
  });
}

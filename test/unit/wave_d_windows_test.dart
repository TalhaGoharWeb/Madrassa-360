// Wave D (Windows area) regression tests — deep audit 2026-12-13 Area 6.
//
// WIN-H1: password-reset redirect is platform-conditional (custom
// scheme on desktop/iOS so the Windows protocol machinery is used,
// https App Link on Android/web).
// WIN-H3: locked-file deletion is retried and honestly reported —
// a file that cannot be deleted is never claimed wiped.

import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/local/database_provider.dart'
    show deleteFilesWithRetry;
import 'package:madrasa_360/data/repositories/auth_repository.dart'
    show passwordResetRedirectTo;

void main() {
  group('WIN-H1 passwordResetRedirectTo', () {
    test('Windows/desktop/iOS use the registered custom scheme', () {
      for (final platform in [
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.iOS,
      ]) {
        expect(
          passwordResetRedirectTo(platform: platform, isWeb: false),
          'io.supabase.madrasa360://login-callback',
          reason: '$platform must open the app, not a browser',
        );
      }
    });

    test('Android keeps the https App Link', () {
      expect(
        passwordResetRedirectTo(platform: TargetPlatform.android, isWeb: false),
        'https://madrassa360.com/auth/callback',
      );
    });

    test('web always https, whatever the host platform reports', () {
      for (final platform in TargetPlatform.values) {
        expect(
          passwordResetRedirectTo(platform: platform, isWeb: true),
          'https://madrassa360.com/auth/callback',
        );
      }
    });
  });

  group('WIN-H3 deleteFilesWithRetry', () {
    late Directory tmp;
    setUp(
      () async => tmp = await Directory.systemTemp.createTemp('wave_d_wipe'),
    );
    tearDown(() async => tmp.delete(recursive: true));

    test('transient lock clears on retry and is not reported', () async {
      final file = File('${tmp.path}/madrassa360.db');
      await file.writeAsString('rows');
      var calls = 0;
      final failed = await deleteFilesWithRetry(
        [file.path],
        delay: Duration.zero,
        deleteFile: (f) async {
          calls++;
          if (calls < 3) {
            throw const FileSystemException('locked (simulated)');
          }
          await File(f).delete();
        },
      );
      expect(calls, 3);
      expect(failed, isEmpty);
      expect(await file.exists(), isFalse);
    });

    test(
      'permanently locked file is reported, never claimed deleted',
      () async {
        final file = File('${tmp.path}/madrassa360.db-wal');
        await file.writeAsString('wal-rows');
        final failed = await deleteFilesWithRetry(
          [file.path],
          attempts: 3,
          delay: Duration.zero,
          deleteFile: (f) async =>
              throw const FileSystemException('locked (simulated)'),
        );
        expect(failed, [file.path]);
        expect(await file.exists(), isTrue);
      },
    );

    test('missing file counts as gone; real delete works', () async {
      final present = File('${tmp.path}/present.db');
      await present.writeAsString('x');
      final missing = File('${tmp.path}/missing.db');
      final failed = await deleteFilesWithRetry([
        present.path,
        missing.path,
      ], delay: Duration.zero);
      expect(failed, isEmpty);
      expect(await present.exists(), isFalse);
    });
  });
}

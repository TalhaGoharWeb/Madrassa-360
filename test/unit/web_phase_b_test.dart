// Web phase, worker B — repositories/providers/screens dart:io removal.
//
// Covers the pure seams introduced so the web build compiles and
// behaves honestly:
//   * password-reset redirect is origin-based on web;
//   * network-error predicates keep native dart:io classification
//     exact (the web stub classifies fetch failures by message —
//     not exercisable on the VM, where dart.library.io wins);
//   * profile photo storage is bytes-based with legacy-path
//     migration;
//   * upload staging writes bytes to the app-support layout the
//     sync engine re-reads (web returns null instead — also not
//     exercisable on the VM).

import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:madrasa_360/data/repositories/auth_repository.dart'
    show passwordResetRedirectTo;
import 'package:madrasa_360/data/repositories/network_error.dart';
import 'package:madrasa_360/data/repositories/storage_repository.dart';
import 'package:madrasa_360/services/profile_photo_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('passwordResetRedirectTo web origin', () {
    test('web returns to the serving origin', () {
      expect(
        passwordResetRedirectTo(
          platform: TargetPlatform.windows,
          isWeb: true,
          webOrigin: 'https://app.madrassa360.com',
        ),
        'https://app.madrassa360.com/auth/callback',
      );
      expect(
        passwordResetRedirectTo(
          platform: TargetPlatform.android,
          isWeb: true,
          webOrigin: 'http://localhost:8080',
        ),
        'http://localhost:8080/auth/callback',
      );
    });

    test('web without a usable origin falls back to production https', () {
      for (final origin in [null, '', '  ', 'not a url', 'ftp://x.example']) {
        expect(
          passwordResetRedirectTo(
            platform: TargetPlatform.linux,
            isWeb: true,
            webOrigin: origin,
          ),
          'https://madrassa360.com/auth/callback',
          reason: 'origin=$origin',
        );
      }
    });

    test('native ignores webOrigin', () {
      expect(
        passwordResetRedirectTo(
          platform: TargetPlatform.windows,
          isWeb: false,
          webOrigin: 'https://app.madrassa360.com',
        ),
        'io.supabase.madrasa360://login-callback',
      );
      expect(
        passwordResetRedirectTo(
          platform: TargetPlatform.android,
          isWeb: false,
          webOrigin: 'https://app.madrassa360.com',
        ),
        'https://madrassa360.com/auth/callback',
      );
    });
  });

  group('network error predicates (native)', () {
    test('socket errors classify as offline', () {
      expect(isSocketOfflineError(const SocketException('Failed host lookup')),
          isTrue);
      expect(isSocketOfflineError(Exception('boom')), isFalse);
      expect(isSocketOfflineError(const FormatException('x')), isFalse);
    });

    test('handshake is distinguished from other TLS errors', () {
      expect(isHandshakeError(const HandshakeException('x')), isTrue);
      expect(isTlsHandshakeError(const HandshakeException('x')), isTrue);
      expect(isHandshakeError(const TlsException('x')), isFalse);
      expect(isTlsHandshakeError(const TlsException('x')), isTrue);
      expect(isSocketOfflineError(const TlsException('x')), isFalse);
    });
  });

  group('profile photo store (bytes)', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('round-trips bytes through SharedPreferences', () async {
      final bytes = Uint8List.fromList([1, 2, 3, 250]);
      expect(await loadProfilePhotoBytes(), isNull);
      expect(await saveProfilePhotoBytes(bytes), isTrue);
      expect(await loadProfilePhotoBytes(), bytes);
    });

    test('migrates a legacy file path to the bytes key', () async {
      final tmp = await Directory.systemTemp.createTemp('profile_photo');
      addTearDown(() => tmp.delete(recursive: true));
      final file = File('${tmp.path}/photo.jpg');
      await file.writeAsBytes([9, 8, 7]);
      SharedPreferences.setMockInitialValues(
          {kLegacyProfilePhotoPathKey: file.path});

      expect(await loadProfilePhotoBytes(), [9, 8, 7]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kLegacyProfilePhotoPathKey), isNull);
      expect(prefs.getString(kProfilePhotoBytesKey), isNotNull);
      // Second load comes from the bytes key even if the file goes.
      await file.delete();
      expect(await loadProfilePhotoBytes(), [9, 8, 7]);
    });

    test('missing legacy file yields null and drops the path', () async {
      SharedPreferences.setMockInitialValues(
          {kLegacyProfilePhotoPathKey: '/no/such/photo.jpg'});
      expect(await loadProfilePhotoBytes(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kLegacyProfilePhotoPathKey), isNull);
    });
  });

  group('upload staging (native)', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('upload_staging');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tmp.path,
      );
    });
    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
      await tmp.delete(recursive: true);
    });

    test('stagePhoto writes bytes under Madrassa360/uploads/<tenant>',
        () async {
      final photo = XFile.fromData(Uint8List.fromList([5, 6, 7]),
          name: 's1.jpg', mimeType: 'image/jpeg');
      final staged =
          await PendingUploadQueue.stagePhoto('tenant-1', photo, 's1.jpg');
      expect(staged, '${tmp.path}/Madrassa360/uploads/tenant-1/s1.jpg');
      expect(await File(staged!).readAsBytes(), [5, 6, 7]);
    });
  });
}

/// Phase 9 — in-app update installer (unit).
///
/// Covers the honesty contract: only a direct https .apk link engages
/// the in-app path; downloads verify size + APK magic bytes; cancel and
/// failure delete the partial file; the MethodChannel contract matches
/// MainActivity.kt.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:madrasa_360/core/update/update_installer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('isDirectApkUrl', () {
    test('direct https apk link is accepted', () {
      expect(
        isDirectApkUrl(
            'https://github.com/TalhaGoharWeb/Madrassa-360/releases/download/v1.1.0/app-arm64-v8a-release.apk'),
        isTrue,
      );
      expect(isDirectApkUrl('https://example.com/app.APK'), isTrue);
      expect(isDirectApkUrl('https://example.com/app.apk?token=abc'), isTrue);
    });

    test('releases page / store link / http / junk fall back to browser', () {
      expect(
        isDirectApkUrl(
            'https://github.com/TalhaGoharWeb/Madrassa-360/releases'),
        isFalse,
      );
      expect(isDirectApkUrl('http://example.com/app.apk'), isFalse);
      expect(isDirectApkUrl('https://example.com/app.apk.html'), isFalse);
      expect(isDirectApkUrl(''), isFalse);
      expect(isDirectApkUrl(null), isFalse);
      expect(isDirectApkUrl('not a url'), isFalse);
    });
  });

  group('canInstallInApp', () {
    test('Android + direct apk = in-app; anything else = browser', () {
      final android = ApkUpdateInstaller(supportsInAppInstallOverride: true);
      final desktop = ApkUpdateInstaller(supportsInAppInstallOverride: false);
      expect(android.canInstallInApp('https://x.test/a.apk'), isTrue);
      expect(android.canInstallInApp('https://x.test/releases'), isFalse);
      expect(desktop.canInstallInApp('https://x.test/a.apk'), isFalse);
    });
  });

  group('downloadApk', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('update_test_');
    });
    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    ApkUpdateInstaller installerWith(http.Client client) => ApkUpdateInstaller(
          client: client,
          tempDirProvider: () async => tempDir.path,
          supportsInAppInstallOverride: true,
        );

    test('downloads, reports progress to 1.0, keeps the file', () async {
      final bytes = [0x50, 0x4B, ...List.filled(1022, 7)]; // 'PK' + filler
      final client = MockClient((_) async => http.Response.bytes(bytes, 200));
      final progress = <double?>[];
      final result = await installerWith(client).downloadApk(
        'https://x.test/app.apk',
        version: '1.1.0',
        onProgress: progress.add,
      );
      expect(result.outcome, ApkDownloadOutcome.downloaded);
      expect(result.filePath, isNotNull);
      final file = File(result.filePath!);
      expect(await file.exists(), isTrue);
      expect(await file.length(), bytes.length);
      expect(progress.last, 1.0);
    });

    test('HTTP error fails honestly and leaves no file', () async {
      final client = MockClient((_) async => http.Response('nope', 404));
      final result = await installerWith(client).downloadApk(
        'https://x.test/app.apk',
        version: '1.1.0',
      );
      expect(result.outcome, ApkDownloadOutcome.failed);
      expect(result.filePath, isNull);
      expect(await tempDir.list().isEmpty, isTrue);
    });

    test('HTML error page saved as .apk is rejected by magic check', () async {
      final client =
          MockClient((_) async => http.Response('<html>not found</html>', 200));
      final result = await installerWith(client).downloadApk(
        'https://x.test/app.apk',
        version: '1.1.0',
      );
      expect(result.outcome, ApkDownloadOutcome.failed);
      expect(await tempDir.list().isEmpty, isTrue);
    });

    test('truncated body (shorter than content-length) fails', () async {
      final client = MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          Stream.value([0x50, 0x4B, 1, 2, 3]),
          200,
          contentLength: 1000,
        );
      });
      final result = await installerWith(client).downloadApk(
        'https://x.test/app.apk',
        version: '1.1.0',
      );
      expect(result.outcome, ApkDownloadOutcome.failed);
      expect(await tempDir.list().isEmpty, isTrue);
    });

    test('cancellation stops the download and deletes the partial file',
        () async {
      final controller = StreamController<List<int>>();
      final client = MockClient.streaming((request, _) async {
        return http.StreamedResponse(controller.stream, 200,
            contentLength: 100000);
      });
      final cancellation = UpdateDownloadCancellation();
      final future = installerWith(client).downloadApk(
        'https://x.test/app.apk',
        version: '1.1.0',
        cancellation: cancellation,
      );
      controller.add([0x50, 0x4B, ...List.filled(100, 1)]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancellation.cancel();
      controller.add([1, 2, 3]);
      final result = await future;
      expect(result.outcome, ApkDownloadOutcome.cancelled);
      expect(await tempDir.list().isEmpty, isTrue);
      await controller.close();
    });
  });

  group('installer MethodChannel contract', () {
    const channel = MethodChannel(ApkUpdateInstaller.channelName);
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('canInstall / settings / install hit the native channel', () async {
      final installer = ApkUpdateInstaller(
        supportsInAppInstallOverride: true,
        channel: channel,
      );
      expect(await installer.canInstallPackages(), isTrue);
      expect(await installer.openInstallPermissionSettings(), isTrue);
      expect(await installer.launchInstaller('/tmp/app.apk'), isTrue);
      expect(
        calls.map((c) => c.method),
        ['canInstallPackages', 'openInstallPermissionSettings', 'installApk'],
      );
      expect((calls.last.arguments as Map)['path'], '/tmp/app.apk');
    });

    test('non-Android never touches the channel', () async {
      final installer = ApkUpdateInstaller(
        supportsInAppInstallOverride: false,
        channel: channel,
      );
      expect(await installer.canInstallPackages(), isFalse);
      expect(await installer.openInstallPermissionSettings(), isFalse);
      expect(await installer.launchInstaller('/tmp/app.apk'), isFalse);
      expect(calls, isEmpty);
    });
  });

  group('Android manifest wiring', () {
    test('REQUEST_INSTALL_PACKAGES + FileProvider are declared', () {
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android.permission.REQUEST_INSTALL_PACKAGES'));
      expect(manifest, contains('androidx.core.content.FileProvider'));
      expect(manifest, contains('@xml/file_paths'));
      final paths = File('android/app/src/main/res/xml/file_paths.xml')
          .readAsStringSync();
      expect(paths, contains('cache-path'));
      // The Dart channel name and the Kotlin handler must agree.
      final kotlin = File(
              'android/app/src/main/kotlin/com/madrasa360/madrasa_360/MainActivity.kt')
          .readAsStringSync();
      expect(kotlin, contains(ApkUpdateInstaller.channelName));
      expect(kotlin, contains('canRequestPackageInstalls'));
      expect(kotlin, contains('ACTION_MANAGE_UNKNOWN_APP_SOURCES'));
    });
  });
}

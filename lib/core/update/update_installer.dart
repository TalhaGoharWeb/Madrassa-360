/// ان ایپ اپ ڈیٹ ڈاؤن لوڈ و انسٹال
/// In-app update download + install (Android).
///
/// The update CHECK lives in `update_service.dart` (platform_config row).
/// This file owns the second half: when `download_url` is a DIRECT .apk
/// link and the platform is Android, the APK is downloaded inside the app
/// (with progress + cancellation) and handed to the system package
/// installer through a small MethodChannel implemented in MainActivity.
///
/// Deliberately NO new dependency: `http` and `path_provider` are already
/// direct dependencies, and the installer intent is ~40 lines of Kotlin.
/// (The popular `ota_update` / `install_plugin` packages would add a
/// native dependency for exactly this intent; not worth it.)
///
/// Honesty contract — every failure is a typed outcome, never a fake
/// success:
/// * download HTTP error / truncated body / non-APK bytes → failed
/// * user cancels → cancelled (partial file deleted)
/// * "install unknown apps" not granted → permissionDenied (the UI
///   guides the user to the system setting; it never loops)
/// * non-Android or non-.apk URL → the caller falls back to the browser.
///
/// Play Store note: REQUEST_INSTALL_PACKAGES is a restricted permission
/// on Google Play. This app ships as a direct APK (see
/// docs/DEPLOYMENT.md §6), where the permission is legitimate. If the
/// app ever goes to Play, Play's own in-app update flow must replace
/// this installer and the permission must be removed.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../observability/app_logger.dart';

/// True when [url] is an https link whose path ends in `.apk` — i.e. a
/// direct APK download the in-app installer can consume. A releases
/// PAGE (…/releases), a Play Store link, an http:// link or anything
/// unparseable returns false and the caller opens it in the browser.
bool isDirectApkUrl(String? url) {
  final raw = url?.trim() ?? '';
  if (raw.isEmpty) return false;
  final uri = Uri.tryParse(raw);
  if (uri == null || uri.scheme != 'https') return false;
  return uri.path.toLowerCase().endsWith('.apk');
}

/// Cooperative cancellation for an in-flight APK download.
class UpdateDownloadCancellation {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Outcome of [ApkUpdateInstaller.downloadApk].
enum ApkDownloadOutcome { downloaded, failed, cancelled }

class ApkDownloadResult {
  final ApkDownloadOutcome outcome;

  /// Absolute path of the downloaded APK (only when [outcome] is
  /// [ApkDownloadOutcome.downloaded]).
  final String? filePath;

  const ApkDownloadResult(this.outcome, {this.filePath});
}

/// Downloads an update APK and triggers the Android package installer.
///
/// All seams are injectable for tests: the HTTP client, the temp-dir
/// resolver, the platform decision and the MethodChannel.
class ApkUpdateInstaller {
  ApkUpdateInstaller({
    http.Client? client,
    Future<Directory> Function()? tempDirProvider,
    bool? supportsInAppInstallOverride,
    MethodChannel? channel,
  })  : _client = client ?? http.Client(),
        _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
        _supportsOverride = supportsInAppInstallOverride,
        _channel = channel ?? const MethodChannel(channelName);

  /// MethodChannel implemented in MainActivity.kt.
  static const String channelName = 'madrasa_360/update_installer';

  final http.Client _client;
  final Future<Directory> Function() _tempDirProvider;
  final bool? _supportsOverride;
  final MethodChannel _channel;

  /// In-app download+install exists only on Android. Everywhere else
  /// (Windows desktop, iOS, web) the update opens in the browser.
  bool get supportsInAppInstall =>
      _supportsOverride ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// True when this update can be downloaded + installed in-app:
  /// Android AND a direct .apk link. Otherwise browser fallback.
  bool canInstallInApp(String? downloadUrl) =>
      supportsInAppInstall && isDirectApkUrl(downloadUrl);

  /// Streams [url] to a temp file, reporting 0.0–1.0 progress when the
  /// server sends a content length (null progress = indeterminate).
  /// Never throws; the partial file is deleted on failure/cancel.
  Future<ApkDownloadResult> downloadApk(
    String url, {
    required String version,
    void Function(double? progress)? onProgress,
    UpdateDownloadCancellation? cancellation,
  }) async {
    File? file;
    try {
      final uri = Uri.parse(url.trim());
      final dir = await _tempDirProvider();
      final safeVersion = version.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '_');
      file = File('${dir.path}/madrasa360-update-$safeVersion.apk');
      if (await file.exists()) await file.delete();

      final request = http.Request('GET', uri);
      final response =
          await _client.send(request).timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        AppLogger().warning(
            'ApkUpdateInstaller: HTTP ${response.statusCode} for update APK');
        return const ApkDownloadResult(ApkDownloadOutcome.failed);
      }

      final total = response.contentLength;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in response.stream) {
          if (cancellation?.isCancelled ?? false) {
            await sink.close();
            await _deleteQuietly(file);
            return const ApkDownloadResult(ApkDownloadOutcome.cancelled);
          }
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(
            (total != null && total > 0) ? received / total : null,
          );
        }
        await sink.flush();
        await sink.close();
      } catch (e) {
        await sink.close().catchError((_) {});
        rethrow;
      }

      // Integrity sanity: a truncated body or an HTML error page saved
      // as ".apk" must fail HERE with an honest message, not inside the
      // system installer as a cryptic parse error. APKs are ZIP files,
      // so the first two bytes must be 'PK'.
      if (total != null && total > 0 && received != total) {
        AppLogger()
            .warning('ApkUpdateInstaller: truncated download $received/$total');
        await _deleteQuietly(file);
        return const ApkDownloadResult(ApkDownloadOutcome.failed);
      }
      final head = await file.openRead(0, 2).first;
      if (head.length < 2 || head[0] != 0x50 || head[1] != 0x4B) {
        AppLogger()
            .warning('ApkUpdateInstaller: downloaded file is not an APK');
        await _deleteQuietly(file);
        return const ApkDownloadResult(ApkDownloadOutcome.failed);
      }

      return ApkDownloadResult(ApkDownloadOutcome.downloaded,
          filePath: file.path);
    } catch (e) {
      AppLogger().warning('ApkUpdateInstaller.downloadApk failed', error: e);
      if (file != null) await _deleteQuietly(file);
      return const ApkDownloadResult(ApkDownloadOutcome.failed);
    }
  }

  /// Whether Android currently allows this app to install packages
  /// ("install unknown apps" grant). True on Android < 8 (no per-app
  /// grant exists there). Never throws.
  Future<bool> canInstallPackages() async {
    if (!supportsInAppInstall) return false;
    try {
      return await _channel.invokeMethod<bool>('canInstallPackages') ?? false;
    } catch (e) {
      AppLogger()
          .warning('ApkUpdateInstaller.canInstallPackages failed', error: e);
      return false;
    }
  }

  /// Opens the system "install unknown apps" settings page for this app
  /// so the user can grant the permission. Never throws.
  Future<bool> openInstallPermissionSettings() async {
    if (!supportsInAppInstall) return false;
    try {
      return await _channel
              .invokeMethod<bool>('openInstallPermissionSettings') ??
          false;
    } catch (e) {
      AppLogger().warning(
          'ApkUpdateInstaller.openInstallPermissionSettings failed',
          error: e);
      return false;
    }
  }

  /// Hands the downloaded APK to the system package installer. The user
  /// still confirms in the system UI — this only opens it. Never throws.
  Future<bool> launchInstaller(String filePath) async {
    if (!supportsInAppInstall) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'installApk',
            {'path': filePath},
          ) ??
          false;
    } catch (e) {
      AppLogger()
          .warning('ApkUpdateInstaller.launchInstaller failed', error: e);
      return false;
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best effort — a leftover temp file is harmless.
    }
  }
}

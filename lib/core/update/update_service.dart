/// آٹو اپ ڈیٹ چیک
/// Auto-update check: compares the installed build against the
/// `platform_config` row in Supabase and gates the app on forced updates.
///
/// WIRING (one line, done by the integrator in main.dart):
/// ```dart
/// runApp(ProviderScope(child: UpdateGate(child: const Madrasa360App())));
/// ```
/// [UpdateGate] must wrap the app ABOVE MaterialApp so a forced update can
/// replace the whole screen. It runs the check once per app start.
///
/// OFFLINE CONTRACT (hard requirement): any network/parse failure returns
/// [UpdateDecision.unknown] and the app continues normally — no error
/// dialogs, no blocking, no retry storms. Offline users are NEVER bricked
/// by the update check.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../design/m360_buttons.dart';
import '../design/m360_dialog.dart';
import '../design/m360_feedback.dart';
import '../observability/app_logger.dart';
import '../services/supabase_service.dart';
import 'app_version.dart';
import 'update_installer.dart';
import '../constants/app_colors.dart';
import '../constants/app_typography.dart';

// ─────────────────────────────────────────────
// Model
// ─────────────────────────────────────────────

/// Outcome of one update check.
enum UpdateDecision {
  /// Local build is current (or newer than the published latest).
  upToDate,

  /// A newer version exists; user may dismiss (once per version).
  optionalUpdate,

  /// Local build is older than `minimum_supported_version`; the app is
  /// replaced with a blocking screen until the user updates.
  forcedUpdate,

  /// Check could not complete (offline, timeout, bad row). Behave exactly
  /// like [upToDate]: continue silently.
  unknown,
}

class UpdateCheckResult {
  final UpdateDecision decision;
  final String? latestVersion;
  final String? minimumVersion;
  final String? downloadUrl;
  final String? notesEn;
  final String? notesUr;

  const UpdateCheckResult({
    required this.decision,
    this.latestVersion,
    this.minimumVersion,
    this.downloadUrl,
    this.notesEn,
    this.notesUr,
  });

  /// The notes in the app's primary language (Urdu first), with English fallback.
  String get notes => (notesUr?.trim().isNotEmpty ?? false)
      ? notesUr!.trim()
      : (notesEn?.trim() ?? '');

  bool get hasUpdate =>
      decision == UpdateDecision.optionalUpdate ||
      decision == UpdateDecision.forcedUpdate;
}

// ─────────────────────────────────────────────
// Semantic version comparison
// ─────────────────────────────────────────────

/// Compares two semver-ish strings ("1.0.0", "1.0.0+1", "1.2").
/// Returns -1 / 0 / 1. Missing segments are treated as 0 and
/// pre-release ("-…") is ignored, but the BUILD number ("+N") IS
/// compared (Wave G NEW-H2): "1.0.0+2" is newer than "1.0.0+1", and
/// "1.0.0+1" is newer than a bare "1.0.0" (missing build = 0). This
/// matters because releases may bump only the build. Never throws.
int compareSemver(String a, String b) {
  List<int> parts(String v) {
    final core = v.split('+').first.split('-').first;
    final segs = core.split('.');
    final buildPart = v.contains('+') ? v.split('+').last : '';
    // Build metadata may be "2" or "2.3"; compare its first numeric
    // segment, ignore the rest.
    final build = int.tryParse(buildPart.split('.').first.trim()) ?? 0;
    return [
      ...List<int>.generate(
        3,
        (i) => i < segs.length ? int.tryParse(segs[i].trim()) ?? 0 : 0,
      ),
      build,
    ];
  }

  final pa = parts(a);
  final pb = parts(b);
  for (var i = 0; i < pa.length; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return 0;
}

// ─────────────────────────────────────────────
// Per-platform download URL selection (Wave G NEW-H1)
// ─────────────────────────────────────────────

/// Platforms with their own `platform_config` download URL column
/// (migration 089). Everything else uses the legacy neutral fallback.
enum UpdatePlatform { android, windows, other }

/// The platform this build runs on. Web reports [UpdatePlatform.other]
/// even on an Android/Windows browser — a browser must never be sent
/// an installer meant for the native app.
UpdatePlatform currentUpdatePlatform() {
  if (kIsWeb) return UpdatePlatform.other;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => UpdatePlatform.android,
    TargetPlatform.windows => UpdatePlatform.windows,
    _ => UpdatePlatform.other,
  };
}

/// File extensions that only make sense on one platform. A URL ending
/// in one of these must never be offered on another platform — the
/// forced-update gate plus a wrong-platform installer bricks the user
/// (NEW-H1). Extensions not listed (e.g. a releases PAGE) are neutral.
const Map<String, UpdatePlatform> _installerExtensions = {
  '.apk': UpdatePlatform.android,
  '.aab': UpdatePlatform.android,
  '.exe': UpdatePlatform.windows,
  '.msi': UpdatePlatform.windows,
  // Known foreign installers: wrong for both android and windows.
  '.dmg': UpdatePlatform.other,
  '.pkg': UpdatePlatform.other,
  '.deb': UpdatePlatform.other,
  '.rpm': UpdatePlatform.other,
  '.appimage': UpdatePlatform.other,
};

/// True when [url] is an https URL usable on [platform]: https only
/// (no intent:/market:/javascript: schemes from a compromised row),
/// and not an installer built for a different platform.
bool isUsableDownloadUrl(String? url, UpdatePlatform platform) {
  final raw = url?.trim() ?? '';
  if (raw.isEmpty) return false;
  final uri = Uri.tryParse(raw);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
  final path = uri.path.toLowerCase();
  for (final entry in _installerExtensions.entries) {
    if (path.endsWith(entry.key)) return entry.value == platform;
  }
  return true; // neutral (releases page etc.) — safe on any platform
}

/// Picks the download URL for [platform] from a `platform_config` row:
/// the platform's own column first (migration 089), then the legacy
/// single `download_url` — but ONLY when that URL is actually usable
/// on this platform. Returns null when nothing usable exists; callers
/// must show an honest "no link for this device yet" state instead of
/// sending the user to another platform's installer.
String? selectPlatformDownloadUrl({
  required UpdatePlatform platform,
  String? androidUrl,
  String? windowsUrl,
  String? legacyUrl,
}) {
  final own = switch (platform) {
    UpdatePlatform.android => androidUrl,
    UpdatePlatform.windows => windowsUrl,
    UpdatePlatform.other => null,
  };
  if (isUsableDownloadUrl(own, platform)) return own!.trim();
  if (isUsableDownloadUrl(legacyUrl, platform)) return legacyUrl!.trim();
  return null;
}

// ─────────────────────────────────────────────
// Service
// ─────────────────────────────────────────────

/// Reads `platform_config` (anon-readable, so this works pre-login) and
/// decides whether the installed build needs an update.
///
/// Every failure mode — no network, timeout, missing row, malformed
/// version — collapses to [UpdateDecision.unknown].
class UpdateService {
  final SupabaseClient? _clientOverride;
  final UpdatePlatform? _platformOverride;

  /// [client] and [platform] are injectable for tests. The client is
  /// resolved lazily so constructing the service before
  /// Supabase.initialize (or in a test fake that overrides
  /// [checkForUpdate]) never touches the global client.
  UpdateService({SupabaseClient? client, UpdatePlatform? platform})
      : _clientOverride = client,
        _platformOverride = platform;

  UpdatePlatform get _platform => _platformOverride ?? currentUpdatePlatform();

  /// Fetches the config row. Tries the per-platform columns
  /// (migration 089) first; if the database has not applied 089 yet
  /// the select errors, so retry with the legacy columns only — the
  /// update check must keep working across the migration window.
  Future<Map<String, dynamic>?> _fetchRow() async {
    const base = 'latest_version, minimum_supported_version, download_url, '
        'release_notes, release_notes_urdu';
    try {
      return await _client
          .from('platform_config')
          .select('$base, download_url_android, download_url_windows')
          .eq('key', 'default')
          .maybeSingle()
          .timeout(const Duration(seconds: 10));
    } on PostgrestException {
      return _client
          .from('platform_config')
          .select(base)
          .eq('key', 'default')
          .maybeSingle()
          .timeout(const Duration(seconds: 10));
    }
  }

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  /// Runs one update check. Never throws.
  Future<UpdateCheckResult> checkForUpdate() async {
    try {
      final row = await _fetchRow();

      if (row == null) {
        return const UpdateCheckResult(decision: UpdateDecision.unknown);
      }

      final latest = (row['latest_version'] as String?)?.trim() ?? '';
      final minimum =
          (row['minimum_supported_version'] as String?)?.trim() ?? '';
      if (latest.isEmpty || minimum.isEmpty) {
        return const UpdateCheckResult(decision: UpdateDecision.unknown);
      }

      final local = await readLocalAppVersion();

      if (compareSemver(local, latest) >= 0) {
        return const UpdateCheckResult(decision: UpdateDecision.upToDate);
      }

      final forced = compareSemver(local, minimum) < 0;
      return UpdateCheckResult(
        decision: forced
            ? UpdateDecision.forcedUpdate
            : UpdateDecision.optionalUpdate,
        latestVersion: latest,
        minimumVersion: minimum,
        // Per-platform URL (089); legacy column only as a guarded
        // fallback — never another platform's installer (NEW-H1).
        downloadUrl: selectPlatformDownloadUrl(
          platform: _platform,
          androidUrl: row['download_url_android'] as String?,
          windowsUrl: row['download_url_windows'] as String?,
          legacyUrl: row['download_url'] as String?,
        ),
        notesEn: row['release_notes'] as String?,
        notesUr: row['release_notes_urdu'] as String?,
      );
    } catch (e) {
      AppLogger().warning('UpdateService.checkForUpdate failed', error: e);
      // Offline, timeout, auth hiccup, malformed row — all become "unknown".
      return const UpdateCheckResult(decision: UpdateDecision.unknown);
    }
  }

  /// Opens the download URL in the system browser. Returns false when the
  /// URL is missing/invalid or the launch failed. Never throws.
  Future<bool> openDownload(UpdateCheckResult result) async {
    try {
      final raw = result.downloadUrl;
      if (raw == null || raw.trim().isEmpty) return false;
      final uri = Uri.tryParse(raw.trim());
      // https only: a compromised config row must not be able to
      // launch intent:/market:/javascript: URIs on every device.
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
        return false;
      }
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      AppLogger().warning('UpdateService.openDownload failed', error: e);
      return false;
    }
  }
}

// ─────────────────────────────────────────────
// Providers
// ─────────────────────────────────────────────

/// Riverpod-friendly accessor for [UpdateService].
final updateServiceProvider = Provider<UpdateService>((ref) {
  return UpdateService();
});

/// Riverpod-friendly accessor for the in-app APK downloader/installer.
/// Tests override this with a fake (platform + channel seams live on
/// [ApkUpdateInstaller] itself).
final updateInstallerProvider = Provider<ApkUpdateInstaller>((ref) {
  return ApkUpdateInstaller();
});

/// Runs the update check once per app start. Consumers (see [UpdateGate])
/// should treat [UpdateDecision.unknown] exactly like [UpdateDecision.upToDate].
final updateCheckProvider = FutureProvider<UpdateCheckResult>((ref) async {
  return ref.watch(updateServiceProvider).checkForUpdate();
});

// ─────────────────────────────────────────────
// UpdateGate widget
// ─────────────────────────────────────────────

/// Wraps the app and enforces the update policy exactly once per start:
/// * [UpdateDecision.forcedUpdate] → replaces the whole app with a
///   blocking, non-dismissible screen (no back button, no skip).
/// * [UpdateDecision.optionalUpdate] → shows a dismissible dialog ONCE per
///   version (dismissal persisted in SharedPreferences).
/// * [UpdateDecision.upToDate] / [UpdateDecision.unknown] → renders [child]
///   untouched.
class UpdateGate extends ConsumerStatefulWidget {
  final Widget child;

  const UpdateGate({super.key, required this.child});

  @override
  ConsumerState<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends ConsumerState<UpdateGate> {
  static const _dismissedVersionKey = 'update_dismissed_version';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _runCheck());
  }

  Future<void> _runCheck() async {
    UpdateCheckResult result;
    try {
      result = await ref.read(updateCheckProvider.future);
    } catch (e) {
      AppLogger().warning('_UpdateGateState._runCheck failed', error: e);
      return; // Defensive: provider itself must never break startup.
    }
    if (!mounted) return;

    switch (result.decision) {
      case UpdateDecision.forcedUpdate:
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => ForcedUpdateScreen(result: result),
          ),
        );
      case UpdateDecision.optionalUpdate:
        await _maybeShowOptionalDialog(result);
      case UpdateDecision.upToDate:
      case UpdateDecision.unknown:
        break; // Render the app normally; stay silent.
    }
  }

  Future<void> _maybeShowOptionalDialog(UpdateCheckResult result) async {
    final prefs = await SharedPreferences.getInstance();
    final dismissed = prefs.getString(_dismissedVersionKey);
    final latest = result.latestVersion ?? '';
    if (dismissed == latest || latest.isEmpty || !mounted) return;

    await showUpdateAvailableDialog(context, result);
    // Remember the dismissal even if the dialog was dismissed by tapping
    // outside — the user has seen this version.
    await prefs.setString(_dismissedVersionKey, latest);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ─────────────────────────────────────────────
// Shared update action (download + install / browser fallback)
// ─────────────────────────────────────────────

enum _UpdateActionState {
  idle,
  downloading,
  permissionNeeded,
  failed,
  installerLaunched,
}

/// The one update action used by the optional dialog, the forced screen
/// and the manual profile check.
///
/// * Direct .apk URL on Android → download in-app with progress +
///   cancel, then hand the file to the system package installer. If
///   "install unknown apps" is not granted, the user is guided to the
///   system setting (never looped) and can retry the install step
///   without re-downloading.
/// * Anything else (releases page, Play link, Windows/iOS/web) → the
///   download URL opens in the browser, exactly as before phase 9.
/// * Every failure is an honest Urdu message with a browser fallback —
///   never a fake success.
class UpdateActionArea extends ConsumerStatefulWidget {
  final UpdateCheckResult result;

  /// Called after the browser fallback opened successfully (the optional
  /// dialog closes itself; the forced screen stays).
  final VoidCallback? onBrowserOpened;

  const UpdateActionArea({
    super.key,
    required this.result,
    this.onBrowserOpened,
  });

  @override
  ConsumerState<UpdateActionArea> createState() => _UpdateActionAreaState();
}

class _UpdateActionAreaState extends ConsumerState<UpdateActionArea> {
  _UpdateActionState _state = _UpdateActionState.idle;
  double? _progress;
  String? _downloadedPath;
  UpdateDownloadCancellation? _cancellation;

  @override
  void dispose() {
    _cancellation?.cancel();
    super.dispose();
  }

  Future<void> _openBrowser() async {
    final ok =
        await ref.read(updateServiceProvider).openDownload(widget.result);
    if (!mounted) return;
    if (ok) {
      widget.onBrowserOpened?.call();
    } else {
      showM360SnackBar(
        context,
        'ڈاؤن لوڈ لنک نہیں کھل سکا / Could not open download link',
        isError: true,
      );
    }
  }

  Future<void> _startUpdate() async {
    final installer = ref.read(updateInstallerProvider);
    if (!installer.canInstallInApp(widget.result.downloadUrl)) {
      await _openBrowser();
      return;
    }
    final cancellation = UpdateDownloadCancellation();
    setState(() {
      _state = _UpdateActionState.downloading;
      _progress = null;
      _cancellation = cancellation;
    });
    final download = await installer.downloadApk(
      widget.result.downloadUrl!,
      version: widget.result.latestVersion ?? 'update',
      cancellation: cancellation,
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );
    if (!mounted) return;
    switch (download.outcome) {
      case ApkDownloadOutcome.cancelled:
        setState(() => _state = _UpdateActionState.idle);
      case ApkDownloadOutcome.failed:
        setState(() => _state = _UpdateActionState.failed);
      case ApkDownloadOutcome.downloaded:
        _downloadedPath = download.filePath;
        await _installDownloaded();
    }
  }

  Future<void> _installDownloaded() async {
    final installer = ref.read(updateInstallerProvider);
    final path = _downloadedPath;
    if (path == null) {
      setState(() => _state = _UpdateActionState.failed);
      return;
    }
    if (!await installer.canInstallPackages()) {
      if (mounted) {
        setState(() => _state = _UpdateActionState.permissionNeeded);
      }
      return;
    }
    final launched = await installer.launchInstaller(path);
    if (!mounted) return;
    setState(() => _state = launched
        ? _UpdateActionState.installerLaunched
        : _UpdateActionState.failed);
  }

  @override
  Widget build(BuildContext context) {
    // No usable URL for THIS platform (NEW-H1): say so honestly in
    // Urdu instead of offering another platform's installer or a
    // button that can only fail. The forced screen stays blocking —
    // minimum_supported_version was raised deliberately — but it must
    // not send the user to a dead/wrong download.
    final url = widget.result.downloadUrl;
    if (_state == _UpdateActionState.idle &&
        (url == null || url.trim().isEmpty)) {
      return Text(
        'اس آلے کے لیے اپ ڈیٹ کا ڈاؤن لوڈ لنک ابھی دستیاب نہیں ہے۔ '
        'براہ کرم منتظم سے رابطہ کریں یا کچھ دیر بعد دوبارہ کوشش کریں۔',
        textAlign: TextAlign.center,
        style: AppTypography.bodyMedium,
      );
    }
    switch (_state) {
      case _UpdateActionState.idle:
        return FilledButton.icon(
          icon: const Icon(Icons.download),
          label:
              Text('اپ ڈیٹ کریں / Update', style: AppTypography.labelNastaliq),
          onPressed: _startUpdate,
        );
      case _UpdateActionState.downloading:
        final pct = _progress == null
            ? null
            : '${(_progress! * 100).clamp(0, 100).toStringAsFixed(0)}%';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 8),
            Text(
              pct == null
                  ? 'اپ ڈیٹ ڈاؤن لوڈ ہو رہی ہے…'
                  : 'اپ ڈیٹ ڈاؤن لوڈ ہو رہی ہے… $pct',
              textAlign: TextAlign.center,
              style: AppTypography.labelNastaliq,
            ),
            TextButton(
              onPressed: () => _cancellation?.cancel(),
              child: Text('منسوخ کریں', style: AppTypography.labelNastaliq),
            ),
          ],
        );
      case _UpdateActionState.permissionNeeded:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'ڈاؤن لوڈ مکمل ہو گیا۔ انسٹال کرنے کے لیے اس ایپ کو '
              '«نامعلوم ایپس انسٹال کریں» کی اجازت درکار ہے۔ '
              'ترتیبات میں اجازت دے کر واپس آئیں، پھر «انسٹال کریں» دبائیں۔',
              style: AppTypography.bodyMedium,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              icon: const Icon(Icons.settings_outlined),
              label: Text('اجازت کی ترتیبات کھولیں',
                  style: AppTypography.labelNastaliq),
              onPressed: () => ref
                  .read(updateInstallerProvider)
                  .openInstallPermissionSettings(),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.install_mobile_outlined),
              label: Text('انسٹال کریں', style: AppTypography.labelNastaliq),
              onPressed: _installDownloaded,
            ),
            TextButton(
              onPressed: _openBrowser,
              child: Text('براؤزر میں ڈاؤن لوڈ کریں',
                  style: AppTypography.labelNastaliq),
            ),
          ],
        );
      case _UpdateActionState.failed:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'اپ ڈیٹ ڈاؤن لوڈ یا انسٹال نہیں ہو سکی۔ '
              'انٹرنیٹ کنکشن چیک کر کے دوبارہ کوشش کریں، '
              'یا براؤزر سے ڈاؤن لوڈ کریں۔',
              style: AppTypography.bodyMedium,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              icon: const Icon(Icons.refresh),
              label:
                  Text('دوبارہ کوشش کریں', style: AppTypography.labelNastaliq),
              onPressed: _startUpdate,
            ),
            TextButton(
              onPressed: _openBrowser,
              child: Text('براؤزر میں ڈاؤن لوڈ کریں',
                  style: AppTypography.labelNastaliq),
            ),
          ],
        );
      case _UpdateActionState.installerLaunched:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'انسٹالر کھل گیا ہے — وہاں «انسٹال» کی تصدیق کریں۔ '
              'انسٹال مکمل ہونے پر ایپ نئے ورژن میں کھلے گی۔',
              style: AppTypography.bodyMedium,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.install_mobile_outlined),
              label: Text('انسٹالر دوبارہ کھولیں',
                  style: AppTypography.labelNastaliq),
              onPressed: _installDownloaded,
            ),
          ],
        );
    }
  }
}

/// Shows the update-available dialog (used by the startup gate for
/// optional updates and by the manual profile check for any update).
Future<void> showUpdateAvailableDialog(
  BuildContext context,
  UpdateCheckResult result,
) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _OptionalUpdateDialog(result: result),
  );
}

/// Manual «اپ ڈیٹ چیک کریں» (Profile → Account). Unlike the startup
/// gate this NEVER stays silent: up-to-date, update-available and
/// check-failed are three distinct, honest outcomes — a failed check
/// is never reported as "up to date".
Future<void> runManualUpdateCheck(BuildContext context, WidgetRef ref) async {
  final result = await ref.read(updateServiceProvider).checkForUpdate();
  if (!context.mounted) return;
  switch (result.decision) {
    case UpdateDecision.upToDate:
      showM360SnackBar(context, 'آپ تازہ ترین ورژن استعمال کر رہے ہیں');
    case UpdateDecision.unknown:
      showM360SnackBar(
        context,
        'اپ ڈیٹ چیک نہیں ہو سکا — انٹرنیٹ کنکشن چیک کر کے دوبارہ کوشش کریں',
        isError: true,
      );
    case UpdateDecision.optionalUpdate:
    case UpdateDecision.forcedUpdate:
      await showUpdateAvailableDialog(context, result);
  }
}

// ─────────────────────────────────────────────
// Optional-update dialog (dismissible)
// ─────────────────────────────────────────────

class _OptionalUpdateDialog extends ConsumerWidget {
  final UpdateCheckResult result;

  const _OptionalUpdateDialog({required this.result});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Wave H: themed M360Dialog (was raw AlertDialog) and the
    // version line in Urdu like the rest of the dialog.
    return Directionality(
      textDirection: TextDirection.rtl,
      child: M360Dialog(
        title: 'نئی اپ ڈیٹ دستیاب ہے',
        icon: Icons.system_update_outlined,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'نیا ورژن ${result.latestVersion} دستیاب ہے۔',
              textDirection: TextDirection.rtl,
              style: AppTypography.bodyMedium,
            ),
            if (result.notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(result.notes),
            ],
            const SizedBox(height: 16),
            UpdateActionArea(
              result: result,
              onBrowserOpened: () => Navigator.of(context).pop(),
            ),
          ],
        ),
        actions: [
          M360TertiaryButton(
            label: 'بعد میں',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// Forced-update screen (blocking, non-dismissible)
// ─────────────────────────────────────────────

/// Full-screen gate shown when the installed build is older than
/// `minimum_supported_version`. There is deliberately NO dismiss, NO back
/// navigation, and NO way to reach the app behind it.
class ForcedUpdateScreen extends ConsumerWidget {
  final UpdateCheckResult result;

  const ForcedUpdateScreen({super.key, required this.result});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopScope(
      canPop: false, // Back button / gesture cannot escape this screen.
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(32),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(Icons.system_update,
                          size: 72, color: context.fg(AppColors.accent)),
                      const SizedBox(height: 24),
                      Text(
                        'اپ ڈیٹ ضروری ہے',
                        textAlign: TextAlign.center,
                        style: Theme.of(context)
                            .textTheme
                            .headlineSmall
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Update required to continue',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'آپ کا ورژن (${result.minimumVersion} سے پرانا) اب تعاون یافتہ نہیں۔ '
                        'جاری رکھنے کے لیے تازہ ترین ورژن ڈاؤن لوڈ کریں۔',
                        textAlign: TextAlign.center,
                      ),
                      Text(
                        'Your version is no longer supported. '
                        'Download version ${result.latestVersion} to continue.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (result.notes.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            border: Border.all(
                                color: Theme.of(context).dividerColor),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(result.notes),
                        ),
                      ],
                      const SizedBox(height: 24),
                      UpdateActionArea(result: result),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/theme/app_theme.dart';
import 'core/constants/app_colors.dart';
import 'core/constants/app_strings.dart';
import 'core/errors/honest_error_widget.dart';
import 'core/observability/app_logger.dart';
import 'core/observability/health_metrics.dart';
import 'core/platform/exit_confirmation.dart';
import 'core/platform/window_chrome.dart';
import 'core/update/app_version.dart';
import 'core/update/update_service.dart';
import 'core/services/storage_service.dart';
import 'core/services/supabase_service.dart';
import 'core/services/tenant_context.dart';
import 'core/sync/sync_providers.dart';
import 'core/widgets/master_admin_guard.dart';
import 'data/local/app_database.dart';
import 'presentation/screens/crash_screen.dart';
import 'providers/theme_provider.dart';
import 'providers/tenant_branding_provider.dart';
import 'providers/tenant_branding_cache.dart';
import 'providers/auth_provider.dart';
import 'presentation/screens/auth/auth_gate.dart';
import 'presentation/screens/master_admin/master_admin_shell.dart';

/// مدرسہ  360 — ایپ انٹری پوائنٹ
/// Madrasa 360 — Main Entry Point
///
/// Multi-tenant: institution identity (name, logo, contact, colours) is
/// loaded per-tenant at runtime from Supabase via tenantBrandingProvider —
/// no per-client source edits needed.
/// Supabase credentials:
///   assets/.env  (copy from assets/.env.example)
///
/// Features:
/// - RTL (Right-to-Left) Support for Urdu
/// - Nafees Nastaleeq Urdu font (all text)
/// - Riverpod State Management
/// - Material 3 Design
/// - Supabase Backend + Offline Cache
///
/// Crash handling: the whole bootstrap runs inside [runZonedGuarded].
/// [FlutterError.onError] logs framework errors to the rotating file log;
/// uncaught async errors are persisted as crash reports under
/// the app-support Madrassa360/logs/crashes/ folder (Windows:
/// %APPDATA%\Madrassa 360\Madrassa 360\Madrassa360\logs\crashes\).
/// Containment (deep audit 2026-12-13, CODE Low): an uncaught async
/// error AFTER the app is running is logged and contained — it must
/// not nuke the whole app (and any unsaved register/fee entry on
/// screen) to a crash screen. [CrashScreen] is only for bootstrap
/// failure, when there is no usable app to preserve.

// Derived from the single compiled-in fallback (Wave G NEW-H2: one
// fewer hand-synced copy; tool/check_versions.py guards the chain).
const String kAppVersion = kFallbackAppVersion;

/// True once the real app widget tree is on screen. Zone/platform
/// errors before that are bootstrap failures (crash screen); after
/// that they are contained + logged, never app-nuking.
bool _appRunning = false;

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // A broken subtree must never render as Flutter's flat grey
    // release-mode error box (owner-filmed on the dashboard,
    // 13 Dec 2026). Show a bounded Urdu error card instead.
    installHonestErrorWidget();

    // File logging FIRST — everything below can log. Log dir:
    // app-support Madrassa360/logs (Windows: under %APPDATA%), never Program Files.
    await AppLogger().init(version: kAppVersion);

    // Health metrics: count this session as crash-free iff the previous
    // session exited cleanly. Best-effort; never throws.
    await HealthMetrics.instance.markSessionStarted();
    // Best-effort clean-exit marker for the NEXT session's crash-free count.
    // (Desktop: fires on window close; mobile: not guaranteed — documented
    // as a proxy, not a crash reporter.)
    WidgetsBinding.instance.addObserver(_CleanExitObserver());

    // Framework errors → file log (redacted). The framework renders
    // ErrorWidget for the broken subtree; the app keeps running.
    // Platform-channel / engine errors: same containment rule.
    WidgetsBinding.instance.platformDispatcher.onError =
        (Object error, StackTrace stack) {
      unawaited(AppLogger().logCrash('platform', error, stack));
      return _appRunning; // handled once running; fatal in bootstrap
    };

    FlutterError.onError = (FlutterErrorDetails details) {
      AppLogger().error(
        'Flutter framework error: ${details.exceptionAsString()}',
        stackTrace: details.stack,
        context: {'library': details.library ?? 'unknown'},
      );
    };

    try {
      await _bootstrap();
    } catch (e, st) {
      await AppLogger().logCrash('bootstrap', e, st);
      runApp(CrashScreen(
        onRestart: restartApp,
        details: _shortError(e),
      ));
      return;
    }
    _runMainApp();
  }, (Object error, StackTrace stack) {
    // Uncaught async error that escaped every local handler.
    // (SyncEngine's fire-and-forget calls catch+log their own errors, so
    // reaching here means something genuinely unexpected.)
    unawaited(AppLogger().logCrash('uncaught-async', error, stack));
    if (_appRunning) {
      // Contained: the app, its navigation and any half-typed form
      // survive; the crash report is on disk for diagnosis. The
      // broken subtree (if any) already renders the honest Urdu
      // error card via ErrorWidget.builder.
      AppLogger().error(
        'uncaught async error contained (app kept running)',
        error: error,
        stackTrace: stack,
      );
      return;
    }
    runApp(CrashScreen(
      onRestart: restartApp,
      details: _shortError(error),
    ));
  });
}

/// One-time startup: storage → Supabase → local DB → system chrome.
Future<AppDatabase> _bootstrap() async {
  // Initialize local storage
  await StorageService.init();

  // Initialize Supabase (idempotent — safe on soft restart)
  await SupabaseService.init();

  // Phase 5: the offline-first sync engine starts via Riverpod
  // (syncEngineProvider is watched in Madrasa360App below). The legacy
  // SharedPreferences queue (OfflineSyncService) is retired — local writes
  // go to Drift + sync_queue, pushed by SyncEngine.
  //
  // Phase 5 (worker 2): open the local Drift database. This is the single
  // instance shared by the whole app; sync_providers.dart consumes
  // appDatabaseProvider (also worker 2's) from here.
  final db = await openDatabase();

  // Set preferred orientations (Portrait only for now)
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // Set system UI overlay style
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.white,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );

  return db;
}

/// Phoenix-style soft restart: close the DB, re-run bootstrap, re-invoke
/// runApp with a fresh widget tree — no process kill needed.
Future<void> restartApp() async {
  AppLogger().info('soft restart requested');
  try {
    await closeDatabase();
  } catch (e) {
    AppLogger().warning('closeDatabase during restart failed', error: e);
  }
  // Session boundary marker so the log shows the restart clearly.
  AppLogger().info('── soft restart: new session ──');
  try {
    await _bootstrap();
  } catch (e, st) {
    await AppLogger().logCrash('bootstrap-restart', e, st);
    runApp(CrashScreen(
      onRestart: restartApp,
      details: _shortError(e),
    ));
    return;
  }
  _runMainApp();
}

void _runMainApp() {
  _appRunning = true;
  runApp(
    // Wrap with ProviderScope for Riverpod. The local DB instance is
    // injected here so every repository / the sync engine shares it.
    ProviderScope(
      overrides: [
        // NOTE: appDatabaseProvider reads the module singleton from
        // database_provider.dart directly (SEC-H12: the logout wipe replaces
        // the instance, and invalidation picks the fresh one up) — no
        // override needed here. Tests override it with an in-memory DB.
        // Seed the local profile display name synchronously from
        // SharedPreferences (StorageService.init ran in _bootstrap).
        // The profile screen keeps this provider in sync on save.
        localProfileNameProvider.overrideWith(
          (ref) => StorageService.getString(kLocalProfileNameKey) ?? '',
        ),
        // Seed the theme mode the same way (phase 7): the saved mode
        // applies from the first frame — never a light flash before dark.
        themeModeProvider.overrideWith(
          (ref) =>
              AppThemeMode.fromStorage(StorageService.getString(kThemeModeKey)),
        ),
      ],
      // UpdateGate must sit inside ProviderScope (it is a ConsumerStatefulWidget).
      child: const UpdateGate(child: Madrasa360App()),
    ),
  );
}

/// Redacted, truncated one-liner for the crash screen's details box.
String _shortError(Object e) {
  final s = '${AppLogger.redact('$e')}';
  // WIN-M downgrade guard: its Urdu refusal ("update the app, your
  // data was not changed") must reach the user whole, not truncated.
  if (e is DatabaseDowngradeException) return s;
  return s.length > 240 ? '${s.substring(0, 240)}…' : s;
}

/// Best-effort clean-exit marker so the next session can count this one as
/// crash-free. Not a crash reporter — a proxy, as documented in HealthMetrics.
class _CleanExitObserver extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(HealthMetrics.instance.markCleanShutdown());
    }
  }
}

/// مدرسہ 360 ایپ
/// Main Application Widget
///
/// A [ConsumerStatefulWidget] with a [WidgetsBindingObserver] (REG-P3-043):
/// on app-resume it nudges the sync engine ([SyncEngine.notifyAppResumed])
/// so a payment collected on another device (or queued work) syncs
/// promptly instead of waiting for the next timer tick.
class Madrasa360App extends ConsumerStatefulWidget {
  const Madrasa360App({super.key});

  @override
  ConsumerState<Madrasa360App> createState() => _Madrasa360AppState();
}

class _Madrasa360AppState extends ConsumerState<Madrasa360App>
    with WidgetsBindingObserver {
  /// Last effective brightness the system chrome was styled for, so the
  /// overlay style is only re-applied when the theme actually flips.
  bool? _chromeDark;

  /// PERF (rebuild granularity): memoised tenant themes. The root
  /// Consumer also rebuilds on sync-engine / theme-mode changes;
  /// rebuilding ThemeData each time propagated a "new theme" through
  /// the whole tree. Same branding instance → identical ThemeData
  /// instances → MaterialApp diffs to a no-op below the root.
  Object? _themedBranding;
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  /// Root navigator, so the window-close confirmation (phase 12) can
  /// show its dialog above whichever shell/route is current.
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  /// Window-close interception (Windows X / Alt+F4, macOS quit): asks
  /// «ایپ بند کریں؟» first, exactly like Android back at a shell root.
  /// Registered once for the process; both shells share the
  /// [ExitConfirmation] latch, so dialogs never stack.
  late final AppLifecycleListener _exitListener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _exitListener = AppLifecycleListener(
      onExitRequested: () =>
          ExitConfirmation.handleExitRequest(_navigatorKey.currentContext),
    );
  }

  @override
  void dispose() {
    _exitListener.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    // System theme flipped while running: rebuild so _applySystemChrome
    // (status bars + Windows title bar) follows when mode is "system".
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // REG-P3-043: resume → sync now. Null engine (logged out / no
    // tenant) is a no-op; notifyAppResumed itself guards _started.
    if (state == AppLifecycleState.resumed) {
      ref.read(syncEngineProvider)?.notifyAppResumed();
    }
  }

  /// Keeps the Android status / navigation bars in step with the
  /// effective theme (phase 7): dark bars in dark mode, light bars in
  /// light mode. `_bootstrap` sets the light style once at startup; this
  /// re-applies it only when the effective brightness flips, so the
  /// platform channel is not hit on every rebuild.
  void _applySystemChrome(AppThemeMode mode) {
    final isDark = switch (mode) {
      AppThemeMode.dark => true,
      AppThemeMode.light => false,
      AppThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark,
    };
    if (_chromeDark == isDark) return;
    _chromeDark = isDark;
    // Windows title bar follows the in-app theme too (phase 12).
    WindowChrome.syncTitleBarDark(isDark);
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        systemNavigationBarColor:
            isDark ? AppColors.darkBackground : Colors.white,
        systemNavigationBarIconBrightness:
            isDark ? Brightness.light : Brightness.dark,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Phase 4: the whole app's accent colours and dark mode follow the
    // active tenant's branding (tenant_settings). Logged out / still
    // resolving → the neutral product theme.
    return Consumer(
      builder: (context, ref, _) {
        // Keep the file logger's tenant tag in sync with the active
        // tenant (org id only — never user PII).
        ref.listen<String?>(currentTenantIdProvider, (_, next) {
          AppLogger().setTenantId(next);
        });
        // Phase 5: start the per-tenant sync engine (idempotent; recreated
        // automatically on tenant switch by syncEngineProvider).
        // (REG-P3-043: the resume hook lives in this state's
        // didChangeAppLifecycleState above, not here.)
        ref.watch(syncEngineProvider);
        // Keep the offline report cache warm: whenever tenant branding
        // resolves from the network, persist it (+ logo bytes) so
        // certificates, receipts, papers and other documents generate
        // fully offline with the madrassa's name and logo.
        ref.watch(tenantBrandingCacheSyncProvider);
        final branding = ref.watch(tenantBrandingProvider).valueOrNull;
        // Phase 7: theme mode (System / Light / Dark) from the persisted
        // setting; both themes take the tenant branding (REG-P2-001's
        // "no dark theme" is retired — the dark theme is real now).
        final mode = ref.watch(themeModeProvider);
        if (!identical(branding, _themedBranding) || _lightTheme == null) {
          _themedBranding = branding;
          _lightTheme = branding == null
              ? AppTheme.lightTheme
              : AppTheme.lightTheme.withTenantBranding(branding);
          _darkTheme = branding == null
              ? AppTheme.darkTheme
              : AppTheme.darkTheme.withTenantBranding(branding);
        }
        final lightTheme = _lightTheme!;
        final darkTheme = _darkTheme!;
        _applySystemChrome(mode);
        return MaterialApp(
          navigatorKey: _navigatorKey,
          // App Info
          title: AppStrings.appName,
          debugShowCheckedModeBanner: false,

          // Theme — tenant-driven accents, light + dark.
          theme: lightTheme,
          darkTheme: darkTheme,
          themeMode: mode.themeMode,

          // ⭐ FORCE RTL (Right-to-Left) for Urdu
          locale: const Locale('ur', 'PK'),

          // Localization Delegates
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],

          // Supported Locales
          supportedLocales: const [
            Locale('ur', 'PK'), // Urdu - Pakistan (Primary)
            Locale('en', 'US'), // English - US (Fallback)
          ],

          // Force RTL Text Direction. On desktop, also enable text
          // selection everywhere (phase 12): PC users expect to select
          // and copy receipt numbers, phone numbers and IDs, with the
          // right-click copy menu. Phone behaviour is unchanged.
          builder: (context, child) {
            final isDesktop = !kIsWeb &&
                (defaultTargetPlatform == TargetPlatform.windows ||
                    defaultTargetPlatform == TargetPlatform.macOS ||
                    defaultTargetPlatform == TargetPlatform.linux);
            return Directionality(
              textDirection: TextDirection.rtl,
              child: isDesktop ? SelectionArea(child: child!) : child!,
            );
          },

          // Home Screen — the auth gate restores any persisted session
          // (honoring "remember me") and routes to the app or login.
          home: const AuthGate(),

          // Named routes — '/master' is the platform-operator console, gated by
          // MasterAdminGuard (platform_admins lookup; fails closed).
          routes: {
            '/master': (_) => const MasterAdminGuard(
                  child: MasterAdminShell(),
                ),
          },
        );
      },
    );
  }
}

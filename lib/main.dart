import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/theme/app_theme.dart';
import 'core/constants/app_colors.dart';
import 'core/constants/app_typography.dart';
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
// Web: clean path URLs (/auth/callback, not /#/auth/callback) so the
// Supabase recovery redirect lands on a real route. Native builds
// compile the no-op stub — flutter_web_plugins never enters them.
import 'url_strategy_stub.dart'
    if (dart.library.js_interop) 'url_strategy_web.dart';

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
    // Web only (no-op stub on native): path URLs before anything
    // reads the route, and capture the auth-callback parameters
    // BEFORE Supabase.initialize() exchanges the PKCE code and strips
    // them from the URL (clearAuthUrlParameters). The callback route
    // needs to know a code/error was present to route honestly —
    // the SDK's PASSWORD_RECOVERY event fires during initialize(),
    // before AuthNotifier exists to hear it (see AuthCallbackScreen).
    configureUrlStrategy();
    _captureAuthCallbackParams();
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

  // Set preferred orientations (Portrait only for now). Native only:
  // a desktop browser tab must never be orientation-locked, and the
  // shell already adapts to width (rail >= 1100, drawer below).
  if (!kIsWeb) {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
  }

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
  ///
  /// Native only: Flutter web never fires onExitRequested (a browser
  /// tab close cannot be intercepted this way), so registering it on
  /// web would be dead code pretending to guard the exit. The
  /// browser's own back/close behaviour stands; unsynced work is
  /// protected by the sync queue persisting in the local database,
  /// not by an exit dialog.
  AppLifecycleListener? _exitListener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb) {
      _exitListener = AppLifecycleListener(
        onExitRequested: () =>
            ExitConfirmation.handleExitRequest(_navigatorKey.currentContext),
      );
    }
  }

  @override
  void dispose() {
    _exitListener?.dispose();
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
          //
          // Web gets SelectionArea at EVERY width, not only desktop
          // widths (>= kDesktopBreakpoint): text selection is native
          // browser behaviour, and toggling the wrapper when the
          // window crosses the breakpoint would remount the whole
          // subtree and lose half-typed forms. Ctrl+K / Cmd+K search
          // (app_shell CallbackShortcuts) is platform-agnostic and
          // already works in the browser; window chrome
          // (WindowChrome.syncTitleBarDark) is kIsWeb-gated inside.
          builder: (context, child) {
            final isNativeDesktop = !kIsWeb &&
                (defaultTargetPlatform == TargetPlatform.windows ||
                    defaultTargetPlatform == TargetPlatform.macOS ||
                    defaultTargetPlatform == TargetPlatform.linux);
            return Directionality(
              textDirection: TextDirection.rtl,
              child: (kIsWeb || isNativeDesktop)
                  ? SelectionArea(child: child!)
                  : child!,
            );
          },

          // Home Screen — the auth gate restores any persisted session
          // (honoring "remember me") and routes to the app or login.
          home: const AuthGate(),

          // Named routes — '/master' is the platform-operator console, gated by
          // MasterAdminGuard (platform_admins lookup; fails closed).
          // '/auth/callback' is the Supabase password-recovery landing
          // route (web path URL; also harmless if ever pushed native).
          routes: {
            '/master': (_) => const MasterAdminGuard(
                  child: MasterAdminShell(),
                ),
            AuthCallbackScreen.routeName: (_) => const AuthCallbackScreen(),
          },

          // Cold start on a deep link: '/auth/callback?code=…' must
          // open ONLY the callback screen. The default initial-route
          // splitting would also try to build '/auth' underneath it.
          // Every other initial route keeps the default behaviour
          // (home, or '/master' stacked on home).
          onGenerateInitialRoutes: (initialRoute) {
            final path = Uri.parse(initialRoute).path;
            if (path == AuthCallbackScreen.routeName) {
              return [
                MaterialPageRoute<void>(
                  settings: const RouteSettings(
                    name: AuthCallbackScreen.routeName,
                  ),
                  builder: (_) => const AuthCallbackScreen(),
                ),
              ];
            }
            return [
              MaterialPageRoute<void>(
                settings: const RouteSettings(name: '/'),
                builder: (_) => const AuthGate(),
              ),
              if (path == '/master')
                MaterialPageRoute<void>(
                  settings: const RouteSettings(name: '/master'),
                  builder: (_) => const MasterAdminGuard(
                    child: MasterAdminShell(),
                  ),
                ),
            ];
          },

          // Unknown deep link (typo'd or stale bookmark): land on the
          // auth gate instead of Flutter's unknown-route error. The
          // gate routes to login or the shell as appropriate.
          onUnknownRoute: (_) => MaterialPageRoute<void>(
            settings: const RouteSettings(name: '/'),
            builder: (_) => const AuthGate(),
          ),
        );
      },
    );
  }
}

/// ─────────────────────────────────────────────────────────────────
/// Web auth callback (/auth/callback) — password-recovery landing.
///
/// How the flow actually runs on web (supabase_flutter 2.18.4):
/// `Supabase.initialize()` inside `_bootstrap()` sees
/// `detectSessionInUri: true`, reads the initial URL, and awaits
/// `getSessionFromUrl`, which exchanges the PKCE `?code=` for a
/// session and then strips the auth parameters from the address bar.
/// That all happens BEFORE `runApp`, so by the time this screen
/// builds, the exchange is already settled — but the
/// PASSWORD_RECOVERY event fired before AuthNotifier existed to hear
/// it, and an exchange failure was reported only on that same
/// unlistened stream. This screen therefore decides from facts, not
/// events: the parameters captured pre-bootstrap
/// ([_captureAuthCallbackParams]) plus whether a session exists now.
///
/// PKCE caveat the error copy must be honest about: the code verifier
/// lives in the browser that REQUESTED the reset. Opening the e-mail
/// link in a different browser/device cannot exchange the code
/// ("Code verifier could not be found in local storage") — the user
/// must request a fresh link from the browser they will open it in.
/// ─────────────────────────────────────────────────────────────────

/// Auth parameters seen on the initial URL, captured before
/// Supabase.initialize() consumes and clears them.
class AuthCallbackParams {
  const AuthCallbackParams({required this.hadCode, required this.hadError});

  /// A PKCE `code` was present. In this app only password-recovery
  /// links carry one (no OAuth, magic-link, or sign-up confirmation
  /// flows exist), so code + session ⇒ recovery session.
  final bool hadCode;

  /// Supabase redirected back with `error` / `error_code` /
  /// `error_description` (expired or already-used link).
  final bool hadError;

  static const none = AuthCallbackParams(hadCode: false, hadError: false);
}

/// Parses callback parameters from [uri] (query or fragment — the SDK
/// accepts both). Pure; unit-tested.
@visibleForTesting
AuthCallbackParams parseAuthCallbackParams(Uri uri) {
  final fragment = uri.fragment.isEmpty
      ? const <String, String>{}
      : Uri.splitQueryString(uri.fragment);
  bool has(String key) =>
      uri.queryParameters.containsKey(key) || fragment.containsKey(key);
  return AuthCallbackParams(
    hadCode: has('code') || has('access_token'),
    hadError: has('error') || has('error_code') || has('error_description'),
  );
}

/// What the callback screen should do, decided from settled facts.
enum AuthCallbackOutcome {
  /// Recovery session established: force set-new-password via AuthGate.
  recovery,

  /// Nothing to recover (direct visit, or already signed in): AuthGate
  /// routes to login/shell as usual.
  goHome,

  /// A code/error arrived but no session resulted: the link expired,
  /// was already used, or was opened in a different browser than the
  /// one that requested it. Show the honest Urdu error, never a
  /// silent bounce to login.
  linkFailed,
}

/// Pure decision; unit-tested.
@visibleForTesting
AuthCallbackOutcome resolveAuthCallback({
  required AuthCallbackParams params,
  required bool hasSession,
}) {
  if (params.hadError) return AuthCallbackOutcome.linkFailed;
  if (params.hadCode) {
    return hasSession
        ? AuthCallbackOutcome.recovery
        : AuthCallbackOutcome.linkFailed;
  }
  return AuthCallbackOutcome.goHome;
}

AuthCallbackParams _authCallbackParams = AuthCallbackParams.none;

/// Records the initial URL's auth parameters. Web only — native deep
/// links arrive through the SDK's link stream while the app runs, and
/// AuthNotifier hears those events normally.
void _captureAuthCallbackParams() {
  if (!kIsWeb) return;
  try {
    _authCallbackParams = parseAuthCallbackParams(Uri.base);
  } catch (_) {
    // A malformed initial URL must never block startup; the callback
    // screen falls back to goHome and AuthGate routes normally.
    _authCallbackParams = AuthCallbackParams.none;
  }
}

/// Landing screen for `/auth/callback`. Settles immediately (the SDK
/// exchange already finished during bootstrap): recovery → AuthGate
/// with recovery mode on (set-new-password), failed link → honest
/// Urdu error with a way back to login, anything else → AuthGate.
class AuthCallbackScreen extends ConsumerStatefulWidget {
  const AuthCallbackScreen({
    super.key,
    this.params,
    this.hasSessionOverride,
  });

  static const String routeName = '/auth/callback';

  /// Test seam: defaults to the parameters captured at startup.
  final AuthCallbackParams? params;

  /// Test seam: defaults to the live Supabase session check.
  final bool? hasSessionOverride;

  @override
  ConsumerState<AuthCallbackScreen> createState() => _AuthCallbackScreenState();
}

class _AuthCallbackScreenState extends ConsumerState<AuthCallbackScreen> {
  bool _linkFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _settle());
  }

  bool get _hasSession {
    if (widget.hasSessionOverride != null) return widget.hasSessionOverride!;
    try {
      return SupabaseService.isSignedIn;
    } catch (_) {
      // Supabase not initialised (should not happen past bootstrap):
      // report no session so a code-bearing link fails honestly
      // instead of crashing here.
      return false;
    }
  }

  void _settle() {
    if (!mounted) return;
    final outcome = resolveAuthCallback(
      params: widget.params ?? _authCallbackParams,
      hasSession: _hasSession,
    );
    switch (outcome) {
      case AuthCallbackOutcome.recovery:
        // The PASSWORD_RECOVERY event fired during initialize(),
        // before AuthNotifier subscribed — set the same flag it would
        // have set, then let AuthGate show set-new-password.
        ref.read(passwordRecoveryModeProvider.notifier).state = true;
        _goHome();
      case AuthCallbackOutcome.goHome:
        _goHome();
      case AuthCallbackOutcome.linkFailed:
        AppLogger().warning(
          'auth callback link failed (expired/used/different browser)',
        );
        setState(() => _linkFailed = true);
    }
  }

  void _goHome() {
    Navigator.of(context).pushNamedAndRemoveUntil('/', (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.primary,
      // Scrollable: Nastaleeq line heights make the error copy tall,
      // and a short landscape browser window must not overflow it.
      body: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: _linkFailed ? _buildFailed() : _buildWaiting(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWaiting() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const CircularProgressIndicator(color: AppColors.goldLight),
        const SizedBox(height: 24),
        Text(
          'تصدیق ہو رہی ہے…',
          style: AppTypography.titleMedium.copyWith(color: AppColors.surface),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildFailed() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.link_off,
          size: 56,
          color: AppColors.goldLight,
        ),
        const SizedBox(height: 24),
        Text(
          'یہ لنک کام نہیں کر رہا',
          style: AppTypography.titleLarge.copyWith(color: AppColors.surface),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        Text(
          'لنک کی مدت ختم ہو گئی ہے، پہلے استعمال ہو چکا ہے، یا یہ اس '
          'براؤزر میں کھولا گیا ہے جس سے پاس ورڈ ری سیٹ کی درخواست نہیں '
          'کی گئی تھی۔ لاگ ان صفحے سے «پاس ورڈ بھول گئے؟» کے ذریعے نیا '
          'لنک منگوائیں اور اسے اسی براؤزر میں کھولیں۔',
          style: AppTypography.bodyLarge.copyWith(color: AppColors.surface),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 32),
        FilledButton(
          onPressed: _goHome,
          child: const Text('لاگ ان صفحے پر جائیں'),
        ),
      ],
    );
  }
}

/// مدرسہ 360 — مرکزی نیویگیشن شیل (AppShell)
///
/// The responsive navigation scaffold that hosts the whole post-login app:
///
/// * Desktop (width ≥ 1100): persistent RIGHT-side [AppNavRail].
/// * Tablet (600–1099): navigation via drawer (same rail content).
/// * Mobile (< 600): [MobileNavBar] bottom navigation + drawer.
///
/// The top app bar always shows WHERE the user is: a breadcrumb
/// (group › destination) in Nastaleeq, a back affordance on non-root
/// destinations, a global command-search trigger (Ctrl+K), the tenant
/// chip, a notifications bell (badge = unread count), and the user
/// profile chip.
///
/// Wiring: [AuthGate] renders [AppShell] after login. [AppShell] does not
/// replace the role router — the "ڈیش بورڈ" destination's builder IS
/// [RoleHomeScreen], so every role keeps its existing dashboard. No
/// business logic is changed here.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart'
    show unreadNotificationsCountProvider;
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart'
    show tenantMembershipsProvider;
import 'package:madrasa_360/core/sync/conflict_review_screen.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:madrasa_360/presentation/screens/auth/logout_guard.dart';
import 'package:madrasa_360/presentation/screens/auth/session_loss_navigator.dart';
import 'package:madrasa_360/presentation/screens/auth/tenant_picker_screen.dart'
    show TenantPickerScreen;

import '../../core/observability/app_logger.dart';
import '../../core/platform/exit_confirmation.dart';
import 'app_nav_rail.dart';
import 'command_palette.dart';
import 'mobile_nav.dart';
import 'nav_destinations.dart';
import 'shell_nav.dart';

/// Desktop breakpoint: persistent rail at ≥ 1100px logical width.
const double kDesktopBreakpoint = 1100;

/// Mobile breakpoint: bottom navigation below 600px logical width.
const double kMobileBreakpoint = 600;

/// Pseudo-destination id for the logout action (intercepted by [_select]).
const String kLogoutDestinationId = 'logout';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final PageStorageBucket _bucket = PageStorageBucket();

  /// Currently selected destination id. Defaults to the dashboard; the
  /// build method falls back to the first visible destination if the
  /// stored id is not visible to the current user.
  String _selectedId = 'dashboard';

  /// Guards against stacking the command palette (Ctrl+K while open).
  bool _searchOpen = false;

  /// In-shell back history (REG-P3-016): destination ids visited before
  /// the current one, most recent last. The app-bar chevron pops this
  /// stack instead of always jumping to the dashboard.
  final List<String> _history = [];

  /// Last palette-request counter value already acted on (REG-P4-006).
  int _lastPaletteRequest = 0;

  Future<void> _select(String id) async {
    if (id == kLogoutDestinationId) {
      _confirmLogout();
      return;
    }
    if (id == _selectedId) return;
    // UI-H4: destination switch disposes the current screen — ask
    // before dropping unsaved edits registered by attendance/namaz.
    if (!await M360DirtyRegistry.confirmLeave(context)) return;
    if (!mounted || id == _selectedId) return;
    setState(() {
      _history.add(_selectedId);
      if (_history.length > 20) _history.removeAt(0);
      _selectedId = id;
    });
  }

  /// Pops one in-shell history entry, skipping destinations the user
  /// can no longer see; falls back to the dashboard when the history
  /// is empty or holds nothing visible.
  Future<void> _goBack(Set<String> visibleIds) async {
    // UI-H4: same dirty-edit guard as destination switching.
    if (!await M360DirtyRegistry.confirmLeave(context)) return;
    if (!mounted) return;
    setState(() {
      while (_history.isNotEmpty) {
        final id = _history.removeLast();
        if (visibleIds.contains(id)) {
          _selectedId = id;
          return;
        }
      }
      _selectedId = 'dashboard';
    });
  }

  Future<void> _confirmLogout() async {
    // SYNC-C1: plain confirm when everything is synced; Urdu warning
    // with the unsynced count (sync now / logout anyway / cancel)
    // when offline work would be destroyed by the logout wipe.
    final loggedOut = await guardedLogout(context, ref);
    // CODE-H1: logout ends the session, so the shell must leave the
    // screen — SessionLossNavigator navigates to login when the auth
    // state flips. This is only the fallback for the (defensive) case
    // where logout reported success but the state never flipped; on
    // cancel (loggedOut false) the user stays exactly where they are.
    if (loggedOut && mounted && ref.read(authProvider).isAuthenticated) {
      navigateToLogin(context);
    }
  }

  void _openSearch(List<NavDestination> visible) {
    if (_searchOpen) return;
    _searchOpen = true;
    CommandPalette.show(
      context,
      visibleDestinations: visible,
      onSelectDestination: _select,
    ).whenComplete(() {
      _searchOpen = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final permissions = ref.watch(userPermissionsProvider);
    final roleKeys = ref.watch(activeRoleKeysProvider);

    // Hub-driven navigation requests (e.g. the finance hub's tab bar
    // switching between destinations). Consumed once, on the next frame.
    final navRequest = ref.watch(shellNavRequestProvider);
    if (navRequest != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(shellNavRequestProvider.notifier).state = null;
        if (navRequest != _selectedId &&
            findDestination(navRequest) != null &&
            navRequest != kLogoutDestinationId) {
          _select(navRequest);
        }
      });
    }

    // Permission-filtered flat destination list for this user.
    final visible = [
      for (final d in kAllDestinations)
        if (d.isVisible(permissions, roleKeys)) d,
    ];
    if (visible.isEmpty) {
      // Failsafe: never a blank shell (mirrors role_home's "never blank"
      // contract). This path is unreachable in practice because the
      // dashboard destination has no permission requirements.
      return SessionLossNavigator(
        child: Scaffold(
            body: Center(
                child: Text('رسائی دستیاب نہیں',
                    style: AppTypography.titleSmall))),
      );
    }

    final active = visible.any((d) => d.id == _selectedId)
        ? _selectedId
        : visible.first.id;
    final destination = findDestination(active)!;
    final group = findGroupOf(active);

    // Palette requests (REG-P4-006): a dashboard search entry asks the
    // shell to open the command palette. Consumed once per bump.
    final paletteRequest = ref.watch(shellPaletteRequestProvider);
    if (paletteRequest != _lastPaletteRequest) {
      _lastPaletteRequest = paletteRequest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openSearch(visible);
      });
    }

    // CODE-H1: session loss (logout/expiry) must leave this shell for
    // the login screen — see SessionLossNavigator.
    return SessionLossNavigator(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final isDesktop = width >= kDesktopBreakpoint;
          final isMobile = width < kMobileBreakpoint;

          final drawer = Drawer(
            child: Builder(
              builder: (drawerContext) => AppNavRail(
                selectedId: active,
                onSelect: _select,
                inDrawer: true,
                onCloseDrawer: () => Navigator.of(drawerContext).pop(),
              ),
            ),
          );

          final body = Row(
            children: [
              // RTL: the first child of a Row renders on the RIGHT in the
              // app's forced-RTL Directionality — the rail sits on the right.
              if (isDesktop) AppNavRail(selectedId: active, onSelect: _select),
              Expanded(
                child: Column(
                  children: [
                    _ShellAppBar(
                      groupLabel: group?.labelUr,
                      destinationLabel: destination.labelUr,
                      destinationId: active,
                      onSelect: _select,
                      onBack: _history.isNotEmpty
                          ? () => _goBack(visible.map((d) => d.id).toSet())
                          : null,
                      backLabel: _history.isEmpty
                          ? null
                          : findDestination(_history.last)?.labelUr,
                      onOpenSearch: () => _openSearch(visible),
                    ),
                    // REG-P1-004 / REG-P2-035: sync pause banners (re-login /
                    // server maintenance) sit above every destination so a
                    // paused queue is never silent.
                    const _SyncPauseBanners(),
                    Expanded(
                      child: PageStorage(
                        bucket: _bucket,
                        child: KeyedSubtree(
                          key: PageStorageKey<String>('dest-$active'),
                          child: destination.builder(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyK, control: true):
                  () => _openSearch(visible),
              const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
                  _openSearch(visible),
            },
            child: PopScope(
              canPop: false,
              // Phase 5: system back asks before closing the app. The
              // in-shell history (REG-P3-016) pops first; the dialog only
              // appears at the shell root, with nothing left to go back
              // to. Confirming exits via SystemNavigator.pop().
              onPopInvokedWithResult: (didPop, result) async {
                if (didPop) return;
                if (_history.isNotEmpty) {
                  _goBack(visible.map((d) => d.id).toSet());
                  return;
                }
                // Shared with the Windows window-close path (phase 12):
                // one latch, so dialogs never stack and confirming here
                // does not re-ask when the platform exit request arrives.
                final confirmed = await ExitConfirmation.confirm(context);
                if (confirmed && context.mounted) SystemNavigator.pop();
              },
              child: Scaffold(
                key: _scaffoldKey,
                // Desktop uses the persistent rail; smaller screens use the drawer.
                drawer: isDesktop ? null : drawer,
                body: SafeArea(child: body),
                bottomNavigationBar: isMobile
                    ? MobileNavBar(
                        selectedId: active,
                        onSelect: _select,
                        onMore: () => _scaffoldKey.currentState?.openDrawer(),
                      )
                    : null,
              ),
            ),
          );
        },
      ),
    );
  }
}

// ── Top app bar ─────────────────────────────────────────────────────────────

/// App bar with back affordance (in-shell history), breadcrumb title
/// (group › destination), global search trigger (Ctrl+K), tenant chip,
/// notifications bell, and user profile chip.
class _ShellAppBar extends ConsumerWidget {
  const _ShellAppBar({
    required this.groupLabel,
    required this.destinationLabel,
    required this.destinationId,
    required this.onSelect,
    required this.onOpenSearch,
    this.onBack,
    this.backLabel,
  });

  final String? groupLabel;
  final String destinationLabel;
  final String destinationId;
  final ValueChanged<String> onSelect;
  final VoidCallback onOpenSearch;

  /// Pops the in-shell history (REG-P3-016); null when there is no
  /// history to go back to — the chevron hides instead of jumping to
  /// the dashboard.
  final VoidCallback? onBack;

  /// Urdu label of the history entry [onBack] returns to (for the
  /// chevron tooltip); null when [onBack] is null.
  final String? backLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Compact app bar below 600px: the full tenant chip + search pill +
    // profile chip do not fit in 360px, so search collapses to an icon,
    // the tenant name shortens, and the profile chip keeps only the avatar.
    final compact = MediaQuery.sizeOf(context).width < 600;
    // Back affordance — pops the in-shell history (REG-P3-016).
    // Hidden when there is no history: the shell starts on the
    // dashboard, so a chevron there would be a dead control.
    final backButton = onBack == null
        ? null
        : IconButton(
            tooltip: backLabel == null ? 'واپس' : 'واپس: $backLabel',
            onPressed: onBack,
            // arrow_back auto-mirrors in RTL (points right).
            icon: const Icon(Icons.arrow_back, color: AppColors.surface),
          );
    final titleColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (groupLabel != null)
          Text(
            groupLabel!,
            style: AppTypography.labelSmall.copyWith(
              color: AppColors.surface.withValues(alpha: 0.85),
            ),
            // Both title lines are single-line ellipsis: without a cap
            // the group label wrapped mid-word ("حاضر" / "ی") at 360px.
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        // Wave H3: the destination name wraps to two lines rather
        // than ellipsizing at 360dp/scale 2.0 (the bar grows; the
        // group breadcrumb above stays single-line ellipsis).
        Text(
          destinationLabel,
          style: AppTypography.appBarTitle.copyWith(fontSize: 22),
          maxLines: 2,
          softWrap: true,
        ),
      ],
    );
    return Material(
      color: AppColors.primary,
      elevation: 2,
      child: Padding(
        padding:
            const EdgeInsets.symmetric(horizontal: M360Spacing.xs, vertical: 6),
        child: compact
            // Compact (< 600px): the single row squeezes the title to
            // ~0dp at 360px — back + tenant chip + four 48px buttons
            // already exceed the width — so the group label wrapped
            // mid-word and the destination truncated to a fragment
            // ("حا…"). Two rows instead: the title keeps its own
            // full-width row; every control stays visible and tappable,
            // nothing is hidden to make room.
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      if (backButton != null) backButton,
                      Expanded(child: titleColumn),
                      _ProfileChip(onSelect: onSelect, compact: true),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      _TenantChip(compact: true),
                      const Expanded(child: SizedBox()),
                      _SearchTrigger(onOpen: onOpenSearch, compact: true),
                      _SyncStatusButton(),
                      _NotificationsBell(onSelect: onSelect),
                    ],
                  ),
                ],
              )
            : Row(
                children: [
                  if (backButton != null) backButton,
                  _TenantChip(compact: compact),
                  Expanded(child: titleColumn),
                  _SearchTrigger(onOpen: onOpenSearch, compact: compact),
                  _SyncStatusButton(),
                  _NotificationsBell(onSelect: onSelect),
                  _ProfileChip(onSelect: onSelect, compact: compact),
                ],
              ),
      ),
    );
  }
}

// ── Global search trigger (Ctrl+K) ──────────────────────────────────────────

class _SearchTrigger extends StatelessWidget {
  const _SearchTrigger({required this.onOpen, this.compact = false});

  final VoidCallback onOpen;

  /// At <600px the pill does not fit — collapse to an icon-only button.
  /// [M360IconButton] already provides the 48px target, Urdu tooltip, and
  /// button semantics.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    // REG-P4-002: 'Ctrl+K' is a keyboard shortcut — hide the hint on
    // touch-first platforms (iOS/Android), where no keyboard exists.
    // (An Android tablet with a keyboard loses the hint; the palette
    // still opens from the search pill, so nothing is unreachable.)
    final isTouch = defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    final searchLabel = isTouch ? 'تلاش' : 'تلاش (Ctrl+K)';
    if (compact) {
      return M360IconButton(
        icon: Icons.search,
        tooltip: searchLabel,
        color: AppColors.surface,
        onPressed: onOpen,
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: M360Spacing.xxs),
      // Semantics + Tooltip: a screen reader must announce this as a
      // button with a purpose (the visible «تلاش» text alone is vague).
      // The Container's minHeight guarantees the 48px touch target.
      child: Semantics(
        button: true,
        label: searchLabel,
        child: Tooltip(
          message: searchLabel,
          child: InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(20),
            child: Container(
              constraints: const BoxConstraints(
                minHeight: M360TouchTarget.minHeight,
              ),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(
                  horizontal: M360Spacing.sm, vertical: M360Spacing.xs),
              decoration: BoxDecoration(
                color: AppColors.surface.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.search, color: AppColors.surface, size: 20),
                  const SizedBox(width: 6),
                  Text(
                    'تلاش',
                    style: AppTypography.labelNastaliq.copyWith(
                      fontSize: 15,
                      color: AppColors.surface,
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (!isTouch)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.surface.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'Ctrl+K',
                        style: TextStyle(
                          color: AppColors.surface,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                        textDirection: TextDirection.ltr,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Tenant chip (institution logo/name; switcher when multi-tenant) ─────────

class _TenantChip extends ConsumerWidget {
  const _TenantChip({this.compact = false});

  /// At <600px the name shortens and the swap affordance hides — the chip
  /// stays tappable (switcher) with full semantics.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memberships = ref.watch(tenantMembershipsProvider).valueOrNull ?? [];
    final branding = ref.watch(tenantBrandingProvider).valueOrNull;
    final name = branding?.displayName() ?? 'مدرسہ';
    final multi = memberships.length > 1;

    return Padding(
      padding: const EdgeInsets.only(left: M360Spacing.xs),
      // Semantics + Tooltip + 48px minimum height: the chip must announce
      // as a button («ادارہ تبدیل کریں») and be a full touch target.
      child: Semantics(
        button: true,
        label: multi ? 'ادارہ تبدیل کریں' : 'موجودہ ادارہ',
        child: Tooltip(
          message: multi ? 'ادارہ تبدیل کریں' : name,
          child: InkWell(
            onTap: multi
                ? () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const TenantPickerScreen(),
                      ),
                    );
                  }
                : null,
            borderRadius: BorderRadius.circular(20),
            child: Container(
              constraints: const BoxConstraints(
                minHeight: M360TouchTarget.minHeight,
              ),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.surface.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.account_balance_outlined,
                      color: AppColors.surface, size: 18),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: compact ? 72 : 120),
                    child: Text(
                      name,
                      style: AppTypography.labelNastaliq.copyWith(
                        fontSize: 15,
                        color: AppColors.surface,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (multi && !compact) ...[
                    const SizedBox(width: 4),
                    const Icon(Icons.swap_horiz,
                        color: AppColors.surface, size: 16),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Notifications bell with unread badge ────────────────────────────────────

class _NotificationsBell extends ConsumerWidget {
  const _NotificationsBell({required this.onSelect});

  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread = ref.watch(unreadNotificationsCountProvider).valueOrNull ?? 0;
    // Bell navigates inside the shell (no duplicate pushed screen).
    return IconButton(
      tooltip: 'اطلاعات',
      onPressed: () => onSelect('notifications'),
      icon: Badge(
        isLabelVisible: unread > 0,
        label: Text('$unread'),
        backgroundColor: AppColors.error,
        child:
            const Icon(Icons.notifications_outlined, color: AppColors.surface),
      ),
    );
  }
}

// ── Sync status button with conflict / dead-letter badge ───────────────

/// REG-P1-003 — the reachable entry point for the sync conflict review
/// screen. Phase 7 extends it into the offline/sync badge:
///
/// * Icon by real state: offline → [Icons.cloud_off]; pending queue
///   rows → [Icons.sync]; otherwise [Icons.cloud_done_outlined].
/// * Badge = pending queue rows when > 0, else the unresolved
///   `sync_conflicts` + dead letters (REG-P1-003 behaviour preserved);
///   hidden at zero.
/// * Tooltip carries the state + last completed sync time.
/// * The button is always visible; tapping opens [ConflictReviewScreen].
///
/// The icon stays white (the app-bar icon language — a red icon on the
/// teal bar would be unreadable); the cloud shape + tooltip carry the
/// offline state.
class _SyncStatusButton extends ConsumerWidget {
  const _SyncStatusButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider);
    final conflicts = ref.watch(syncConflictsProvider).valueOrNull ?? const [];
    final deadLetters =
        ref.watch(syncDeadLettersProvider).valueOrNull ?? const [];
    final reviewCount = conflicts.length + deadLetters.length;
    final badgeCount =
        status.pendingCount > 0 ? status.pendingCount : reviewCount;
    final String lastSync = status.lastSyncAt == null
        ? ''
        : ' — آخری سنک ${_clockTime(status.lastSyncAt!)}';
    final IconData icon;
    final String tooltip;
    if (!status.isOnline) {
      icon = Icons.cloud_off;
      tooltip = status.pendingCount > 0
          ? 'آف لائن — ${status.pendingCount} زیر التواء'
          : 'آف لائن$lastSync';
    } else if (status.pendingCount > 0) {
      icon = Icons.sync;
      tooltip = '${status.pendingCount} زیر التواء — ہم آہنگ ہو رہا ہے';
    } else if (status.pullBacklog) {
      // Wave G (NEW-H2): first-sync history still arriving via the
      // backlog re-wake — never claim fully synced yet.
      icon = Icons.sync;
      tooltip = pullBacklogUrdu;
    } else {
      icon = Icons.cloud_done_outlined;
      tooltip = 'ہم آہنگ$lastSync';
    }
    return IconButton(
      tooltip: tooltip,
      onPressed: () {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const ConflictReviewScreen(),
          ),
        );
      },
      icon: Badge(
        isLabelVisible: badgeCount > 0,
        label: Text('$badgeCount'),
        backgroundColor: AppColors.error,
        child: Icon(icon, color: AppColors.surface),
      ),
    );
  }
}

/// HH:mm clock time for the sync tooltip (no intl dependency).
String _clockTime(DateTime dt) =>
    '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

// ── Sync pause banners ──────────────────────────────────────────────────

/// REG-P1-004 / REG-P2-035 — banners shown above every destination while
/// sync is paused, so a paused queue is never silent.
///
/// * Session expired (401/403): "dobara login karein" — the button first
///   tries a token refresh; on success it calls
///   `engine.clearAuthPaused()` and sync resumes; on failure (refresh
///   token dead) it signs out to the login screen.
/// * Server outdated (missing `sync_apply_idempotent`, migration 050):
///   maintenance message with a retry button that calls
///   `engine.clearServerOutdated()`; if the RPC is still missing the
///   engine re-pauses and the banner returns — the retry never pretends
///   success.
class _SyncPauseBanners extends ConsumerWidget {
  const _SyncPauseBanners();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authRequired =
        ref.watch(syncAuthRequiredProvider).valueOrNull ?? false;
    final serverOutdated =
        ref.watch(syncServerOutdatedProvider).valueOrNull ?? false;
    if (!authRequired && !serverOutdated) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (authRequired)
          _SyncBanner(
            icon: Icons.lock_outline,
            background: AppColors.error,
            message: 'سیشن ختم ہو گیا — سنک رکا ہوا ہے۔ دوبارہ لاگ ان کریں '
                'تاکہ سنک دوبارہ شروع ہو۔',
            actionLabel: 'دوبارہ لاگ ان کریں',
            onAction: () => _reauth(context, ref),
          ),
        if (serverOutdated)
          _SyncBanner(
            icon: Icons.construction_outlined,
            background: AppColors.warning,
            message: 'سرور اپ ڈیٹ درکار ہے — سنک عارضی طور پر رکا ہوا ہے۔ '
                'اپ ڈیٹ کے بعد دوبارہ کوشش کریں۔',
            actionLabel: 'دوبارہ کوشش کریں',
            onAction: () => ref.read(syncEngineProvider)?.clearServerOutdated(),
          ),
      ],
    );
  }

  /// Re-authenticate, then resume the paused queue. Refresh first (the
  /// common case — a transient 401); if the refresh token is dead, sign
  /// out so the user lands on the login screen, where a fresh sign-in
  /// recreates the engine with a live session.
  Future<void> _reauth(BuildContext context, WidgetRef ref) async {
    final engine = ref.read(syncEngineProvider);
    final auth = ref.read(authProvider.notifier);
    final repo = ref.read(authRepositoryProvider);
    try {
      await repo.refreshSession();
    } catch (e) {
      AppLogger().warning('_SyncPauseBanners._reauth failed', error: e);
      // SYNC-C1: a dead refresh token is session expiry, not an
      // explicit logout — land on the login screen WITHOUT wiping
      // the local database or its unsynced queue.
      await auth.signOutWithoutWipe();
      // CODE-H1: SessionLossNavigator reacts to the auth-state flip;
      // fallback only if the state somehow never flipped.
      if (context.mounted && ref.read(authProvider).isAuthenticated) {
        navigateToLogin(context);
      }
      return;
    }
    engine?.clearAuthPaused();
  }
}

class _SyncBanner extends StatelessWidget {
  const _SyncBanner({
    required this.icon,
    required this.background,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final IconData icon;
  final Color background;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    // Layout: message row on top, action on its own row below. A side-by-side
    // button overflows at 360px — the Nastaleeq action label is wide and the
    // message would be squeezed to a sliver (verified by widget test).
    return Material(
      color: background,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: M360Spacing.sm, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: M360Spacing.xxs),
                  child: Icon(icon, color: AppColors.surface),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    message,
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.surface, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                onPressed: onAction,
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.surface,
                  foregroundColor: context.fg(background),
                ),
                child: Text(actionLabel, style: AppTypography.labelNastaliq),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── User profile chip ───────────────────────────────────────────────────────

class _ProfileChip extends ConsumerWidget {
  const _ProfileChip({required this.onSelect, this.compact = false});

  final ValueChanged<String> onSelect;

  /// At <600px only the avatar shows — the name/role column does not fit.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roleKeys = ref.watch(activeRoleKeysProvider);
    final roleService = ref.watch(roleServiceProvider);

    // Display name contract: the name the user set in the profile screen
    // wins; the Supabase profile name is next; an email address is never
    // shown as a name ('مہمان' when nothing real is known).
    final name = ref.watch(displayNameProvider('مہمان'));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: M360Spacing.xxs),
      // Semantics + Tooltip + 48px minimum height: announces as a button
      // («پروفائل») and meets the touch-target minimum.
      child: Semantics(
        button: true,
        label: 'پروفائل',
        child: Tooltip(
          message: 'پروفائل',
          child: InkWell(
            onTap: () => onSelect('profile'),
            borderRadius: BorderRadius.circular(20),
            child: Container(
              constraints: const BoxConstraints(
                minHeight: M360TouchTarget.minHeight,
              ),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(
                  horizontal: M360Spacing.xs, vertical: M360Spacing.xxs),
              decoration: BoxDecoration(
                color: AppColors.surface.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: AppColors.surface.withValues(alpha: 0.25),
                    child: Text(
                      name.isNotEmpty ? name.characters.first : 'م',
                      style: AppTypography.labelNastaliq.copyWith(
                        fontSize: 15,
                        color: AppColors.surface,
                      ),
                    ),
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 6),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 90),
                          child: Text(
                            name,
                            style: AppTypography.labelNastaliq.copyWith(
                              fontSize: 15,
                              color: AppColors.surface,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        FutureBuilder<String>(
                          future: roleKeys.isEmpty
                              ? Future.value('مہمان')
                              : roleService.roleUrduLabel(roleKeys.first),
                          builder: (context, snap) => Text(
                            snap.data ?? '…',
                            style: AppTypography.labelSmall.copyWith(
                              color: AppColors.surface.withValues(alpha: 0.85),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

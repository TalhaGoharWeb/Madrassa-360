/// کتب خانہ ڈیش بورڈ — §14 (Phase 7b)
/// Library dashboard (librarian).
///
/// * Stats: کل کتب، جاری شدہ، واپسی باقی — all from real queries
///   ([libraryOverviewProvider]).
/// * Quick actions: کتب، کتاب جاری کریں، کتاب واپس لیں، تلاش کریں،
///   رپورٹ — issue/return actions reuse the real LibraryScreen.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/services/role_service.dart';
import '../../widgets/dashboard/alert_card.dart';
import '../../widgets/dashboard/dashboard_scaffold.dart';
import '../../widgets/dashboard/day_timeline.dart';
import '../../widgets/dashboard/quick_actions.dart';
import '../common/dashboard_guide_screen.dart';
import '../../widgets/dashboard/dashboard_stat_card.dart';
import '../../../core/design/m360.dart';
import '../../shell/shell_nav.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/dashboard_data_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../admin/library_screen.dart';

class LibraryDashboardScreen extends ConsumerWidget {
  const LibraryDashboardScreen({super.key});

  /// Phase 5: pull-to-refresh reloads the dashboard data from the
  /// server; the indicator settles when the reload finishes. Errors are
  /// swallowed here because the dashboard renders its own AsyncValue
  /// error states.
  static Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(libraryOverviewProvider);
    ref.invalidate(tenantModulesProvider);
    try {
      await Future.wait([
        ref.read(libraryOverviewProvider.future),
        ref.read(tenantModulesProvider.future),
      ]);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Display name contract: local profile edit wins; never an email.
    final userName = ref.watch(displayNameProvider('لائبریرین'));

    final roleService = ref.watch(roleServiceProvider);
    final roleKeys = ref.watch(activeRoleKeysProvider);

    // REG-P2-009: fail closed while the tenant module set is still
    // loading — a null set means "unknown", never "everything enabled".
    // Module-gated tiles stay hidden until the set resolves.
    final enabledModules = ref.watch(tenantModulesProvider).valueOrNull;
    bool moduleOk(String module) =>
        enabledModules != null && enabledModules.contains(module);

    bool can(String permission) => ref.watch(hasPermissionProvider(permission));

    return FutureBuilder<String>(
      future: roleKeys.isEmpty
          ? Future.value('')
          : roleService.roleUrduLabel(roleKeys.first),
      builder: (context, snap) => DashboardScaffold(
        greeting: 'السلام علیکم ورحمۃ اللہ',
        userName: userName,
        onRefresh: () => _refresh(ref),
        roleLabel: snap.data?.isEmpty == true ? null : snap.data,
        actions: const [DashboardGuideButton(roleKey: 'librarian')],
        schedule: const DayTimeline(),
        stats: _LibraryStats(can: can, moduleOk: moduleOk),
        alertsTitle: 'اہم امور',
        alerts: _LibraryAlerts(can: can, moduleOk: moduleOk),
        quickActionsTitle: 'فوری عمل',
        quickActions: _LibraryQuickActions(can: can, moduleOk: moduleOk),
      ),
    );
  }
}

/// Library stat cards — every number from real book/issue rows.
class _LibraryStats extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _LibraryStats({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!can(AppPermissions.viewLibrary) || !moduleOk('library')) {
      return const SizedBox.shrink();
    }

    final overviewAsync = ref.watch(libraryOverviewProvider);
    final overview = overviewAsync.valueOrNull;
    final placeholder = overviewAsync.hasError ? '—' : '…';

    void go(Widget screen) => pushM360Page(context, screen);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        M360SectionHeader(title: 'کتب خانے کا جائزہ'),
        // One uniform grid (M360StatGrid): the old two plain Rows sized
        // each card to its own content — and the third card sat alone in
        // a full-width Row. The grid gives all three the same cell size
        // and centres a lone last card.
        M360StatGrid(
          children: [
            DashboardStatCard(
              icon: Icons.menu_book_outlined,
              label: 'کل کتب',
              value: overview == null ? placeholder : '${overview.totalBooks}',
              color: AppColors.primary,
              subtitle: overview != null && overview.totalBooks == 0
                  ? 'ابھی کوئی کتاب درج نہیں'
                  : null,
              onTap: () => go(const LibraryScreen()),
            ),
            DashboardStatCard(
              icon: Icons.outbox_outlined,
              label: 'جاری شدہ',
              value: overview == null ? placeholder : '${overview.issued}',
              color: AppColors.info,
              onTap: () => go(const LibraryScreen()),
            ),
            DashboardStatCard(
              icon: Icons.assignment_return_outlined,
              label: 'واپسی باقی',
              value: overview == null ? placeholder : '${overview.overdue}',
              color: (overview?.overdue ?? 0) > 0
                  ? AppColors.warning
                  : AppColors.success,
              subtitle: overview == null
                  ? null
                  : overview.overdue == 0
                      ? 'کوئی تاخیر نہیں'
                      : 'تاخیر سے واپسی',
              onTap: (overview?.overdue ?? 0) > 0
                  ? () => go(const LibraryScreen())
                  : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// Library alerts — each with an action.
class _LibraryAlerts extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _LibraryAlerts({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!can(AppPermissions.viewLibrary) || !moduleOk('library')) {
      return const SizedBox.shrink();
    }

    void go(Widget screen) => pushM360Page(context, screen);

    final overview = ref.watch(libraryOverviewProvider).valueOrNull;
    if (overview == null || overview.overdue == 0) {
      return const SizedBox.shrink();
    }

    return Column(
      children: [
        AlertCard(
          icon: Icons.assignment_return_outlined,
          message: overview.overdue == 1
              ? '1 کتاب کی واپسی میں تاخیر ہے'
              : '${overview.overdue} کتابوں کی واپسی میں تاخیر ہے',
          actionLabel: 'دیکھیں',
          onAction: () => go(const LibraryScreen()),
        ),
      ],
    );
  }
}

/// Library quick actions — each gated on its own permission.
class _LibraryQuickActions extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _LibraryQuickActions({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!can(AppPermissions.viewLibrary) || !moduleOk('library')) {
      return const SizedBox.shrink();
    }

    void go(Widget screen) => pushM360Page(context, screen);

    final canManage = can(AppPermissions.manageLibrary);

    final items = [
      QuickActionItem(
        icon: Icons.menu_book_outlined,
        label: 'کتب',
        onTap: () => go(const LibraryScreen()),
      ),
      if (canManage)
        QuickActionItem(
          icon: Icons.outbox_outlined,
          label: 'کتاب جاری کریں',
          color: AppColors.accent,
          onTap: () => go(const LibraryScreen()),
        ),
      if (canManage)
        QuickActionItem(
          icon: Icons.inbox_outlined,
          label: 'کتاب واپس لیں',
          onTap: () => go(const LibraryScreen()),
        ),
      QuickActionItem(
        icon: Icons.search_outlined,
        label: 'تلاش کریں',
        onTap: () => go(const LibraryScreen()),
      ),
      if (can(AppPermissions.viewReports))
        QuickActionItem(
          icon: Icons.bar_chart_outlined,
          label: 'رپورٹ',
          onTap: () => requestShellNav(ref, 'finance_reports'),
        ),
    ];

    if (items.isEmpty) return const SizedBox.shrink();
    return QuickActionGrid(items: items);
  }
}

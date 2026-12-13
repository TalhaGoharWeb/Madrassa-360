/// مالیات ڈیش بورڈ — §§10–11 (Phase 7b)
/// Accountant dashboard (accountant, nazim_maliyat).
///
/// "آج کا مالی خلاصہ": آج کی وصولی، آج کے اخراجات، بقایا فیس، نقد رقم —
/// every number from real queries ([todayCollectionProvider],
/// [financeOverviewProvider], [feeSummaryProvider]) and every one guarded
/// by its own permission. Plain Urdu only: آمدن/خرچ/وصولی/ادائیگی/حساب/
/// بقایا — no Debit/Credit/Ledger/Journal anywhere. The detailed
/// accounting screen lives behind "تفصیلی حسابات".

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/services/role_service.dart';
import '../../../core/utils/money_format.dart';
import '../../widgets/dashboard/alert_card.dart';
import '../../widgets/dashboard/dashboard_scaffold.dart';
import '../../widgets/dashboard/schedule_slot.dart';
import '../../widgets/dashboard/quick_actions.dart';
import '../common/dashboard_guide_screen.dart';
import '../../widgets/dashboard/dashboard_stat_card.dart';
import '../../../core/design/m360.dart';
import '../../shell/shell_nav.dart';
import '../../widgets/dashboard/today_tasks.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/day_schedule_provider.dart';
import '../../../providers/dashboard_data_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../admin/fee_management_screen.dart';
import '../finance/finance_hub_screen.dart';

class AccountantDashboardScreen extends ConsumerStatefulWidget {
  const AccountantDashboardScreen({super.key});

  @override
  ConsumerState<AccountantDashboardScreen> createState() =>
      _AccountantDashboardScreenState();
}

class _AccountantDashboardScreenState
    extends ConsumerState<AccountantDashboardScreen> {
  final List<bool> _done = [false, false, false];

  /// Phase 5: pull-to-refresh reloads the dashboard data from the
  /// server; the indicator settles when the reload finishes. Errors are
  /// swallowed here because the dashboard renders its own AsyncValue
  /// error states.
  Future<void> _refresh() async {
    ref.invalidate(feeAggregateProvider);
    ref.invalidate(feeSummaryProvider);
    ref.invalidate(financeOverviewProvider);
    ref.invalidate(todayCollectionProvider);
    ref.invalidate(tenantModulesProvider);
    try {
      await Future.wait([
        ref.read(feeSummaryProvider.future),
        ref.read(financeOverviewProvider.future),
        ref.read(todayCollectionProvider.future),
        ref.read(tenantModulesProvider.future),
      ]);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    // Display name contract: local profile edit wins; never an email.
    final userName = ref.watch(displayNameProvider('محاسب'));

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
        onRefresh: _refresh,
        roleLabel: snap.data?.isEmpty == true ? null : snap.data,
        actions: const [DashboardGuideButton(roleKey: 'accountant')],
        schedule: ScheduleSlot(scheduleProvider: accountantDayScheduleProvider),
        stats: _FinanceSummary(can: can, moduleOk: moduleOk),
        alertsTitle: 'اہم امور',
        alerts: _FinanceAlerts(can: can, moduleOk: moduleOk),
        quickActionsTitle: 'فوری عمل',
        quickActions: _FinanceQuickActions(can: can, moduleOk: moduleOk),
        todayTasks: _FinanceTasks(
          can: can,
          moduleOk: moduleOk,
          done: _done,
          onToggle: (i, v) => setState(() => _done[i] = v),
        ),
      ),
    );
  }
}

/// "آج کا مالی خلاصہ" — four live cards, each permission-guarded.
class _FinanceSummary extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _FinanceSummary({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collectionAsync = ref.watch(todayCollectionProvider);
    final todayCollection = collectionAsync.valueOrNull;
    final overviewAsync = ref.watch(financeOverviewProvider);
    final overview = overviewAsync.valueOrNull;
    final feeSummaryAsync = ref.watch(feeSummaryProvider);
    final feeSummary = feeSummaryAsync.valueOrNull;
    String ph(AsyncValue<Object?> a) => a.hasError ? '—' : '…';

    final canSeeFees =
        (can(AppPermissions.viewFees) || can(AppPermissions.collectFees)) &&
            moduleOk('fees');
    final canSeeFinance = can(AppPermissions.viewFinance);

    void go(Widget screen) => pushM360Page(context, screen);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        M360SectionHeader(title: 'آج کا مالی خلاصہ'),
        // One uniform grid (M360StatGrid): the old two plain Rows sized
        // each card to its own content, so the subtitle cards rendered
        // taller than their row-mates. The grid gives all four the same
        // cell size; the permission `if`s stay on the cards themselves.
        M360StatGrid(
          children: [
            if (canSeeFees)
              DashboardStatCard(
                icon: Icons.payments_outlined,
                label: 'آج کی وصولی',
                value: todayCollection == null
                    ? ph(collectionAsync)
                    : formatPK(todayCollection),
                color: AppColors.success,
                subtitle: todayCollection == 0 ? 'ابھی کوئی وصولی نہیں' : null,
                onTap: () => go(const FeeManagementScreen()),
              ),
            if (canSeeFinance)
              DashboardStatCard(
                icon: Icons.shopping_cart_outlined,
                label: 'آج کے اخراجات',
                value: overview == null
                    ? ph(overviewAsync)
                    : formatPK(overview.todayExpenses),
                color: AppColors.warning,
                subtitle: overview != null && overview.todayExpenses == 0
                    ? 'ابھی کوئی خرچ نہیں'
                    : null,
                onTap: () =>
                    requestShellNav(ref, FinanceSection.expenses.destinationId),
              ),
            if (canSeeFees)
              DashboardStatCard(
                icon: Icons.hourglass_empty_outlined,
                label: 'بقایا فیس',
                value: feeSummary == null
                    ? ph(feeSummaryAsync)
                    : formatPK(feeSummary.totalDue),
                color: AppColors.error,
                subtitle: feeSummary == null
                    ? null
                    : feeSummary.pendingCount > 0
                        ? '${feeSummary.pendingCount} طلبہ کی باقی'
                        : 'کوئی بقایا نہیں',
                onTap: (feeSummary != null && feeSummary.pendingCount > 0)
                    ? () => go(const FeeManagementScreen())
                    : null,
              ),
            if (canSeeFinance)
              DashboardStatCard(
                icon: Icons.account_balance_wallet_outlined,
                label: 'نقد رقم',
                value: overview == null
                    ? ph(overviewAsync)
                    : formatPK(overview.cashBalance),
                color: AppColors.primary,
                onTap: () =>
                    requestShellNav(ref, FinanceSection.ledger.destinationId),
              ),
          ],
        ),
      ],
    );
  }
}

/// Finance alerts — each with an action.
class _FinanceAlerts extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _FinanceAlerts({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = <Widget>[];

    void go(Widget screen) => pushM360Page(context, screen);

    if ((can(AppPermissions.viewFees) || can(AppPermissions.collectFees)) &&
        moduleOk('fees')) {
      final summary = ref.watch(feeSummaryProvider).valueOrNull;
      if (summary != null && summary.pendingCount > 0) {
        alerts.add(AlertCard(
          icon: Icons.hourglass_empty_outlined,
          message: '${summary.pendingCount} طلبہ کی فیس باقی ہے '
              '(${formatPK(summary.totalDue)})',
          actionLabel: 'وصول کریں',
          onAction: () => go(const FeeManagementScreen()),
        ));
      }
    }

    if (can(AppPermissions.viewFinance)) {
      final overview = ref.watch(financeOverviewProvider).valueOrNull;
      if (overview != null && overview.todayExpenses > 0) {
        alerts.add(AlertCard(
          icon: Icons.shopping_cart_outlined,
          message: 'آج ${formatPK(overview.todayExpenses)} خرچ ہوئے',
          actionLabel: 'دیکھیں',
          onAction: () =>
              requestShellNav(ref, FinanceSection.expenses.destinationId),
          severity: AlertSeverity.info,
        ));
      }
    }

    if (alerts.isEmpty) return const SizedBox.shrink();
    return Column(children: alerts);
  }
}

/// Finance quick actions in plain Urdu — the detailed accounting screen
/// sits behind "تفصیلی حسابات" (§10).
class _FinanceQuickActions extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _FinanceQuickActions({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(Widget screen) => pushM360Page(context, screen);

    final items = [
      if (can(AppPermissions.collectFees) && moduleOk('fees'))
        QuickActionItem(
          icon: Icons.payments_outlined,
          label: 'فیس وصول کریں',
          color: AppColors.accent,
          onTap: () => go(const FeeManagementScreen()),
        ),
      if (can(AppPermissions.collectFees) && moduleOk('fees'))
        QuickActionItem(
          icon: Icons.receipt_outlined,
          label: 'رسید بنائیں',
          onTap: () => go(const FeeManagementScreen()),
        ),
      if (can(AppPermissions.createFinance))
        QuickActionItem(
          icon: Icons.remove_circle_outline,
          label: 'خرچ درج کریں',
          onTap: () =>
              requestShellNav(ref, FinanceSection.expenses.destinationId),
        ),
      if (can(AppPermissions.createFinance))
        QuickActionItem(
          icon: Icons.add_circle_outline,
          label: 'آمدن درج کریں',
          onTap: () =>
              requestShellNav(ref, FinanceSection.ledger.destinationId),
        ),
      if (can(AppPermissions.viewFinance))
        QuickActionItem(
          icon: Icons.account_balance_wallet_outlined,
          label: 'حساب دیکھیں',
          onTap: () =>
              requestShellNav(ref, FinanceSection.ledger.destinationId),
        ),
      if (can(AppPermissions.viewReports))
        QuickActionItem(
          icon: Icons.bar_chart_outlined,
          label: 'مالی رپورٹ',
          onTap: () => requestShellNav(ref, 'finance_reports'),
        ),
      if (can(AppPermissions.viewFinance))
        QuickActionItem(
          icon: Icons.account_balance_outlined,
          label: 'تفصیلی حسابات',
          onTap: () =>
              requestShellNav(ref, FinanceSection.ledger.destinationId),
        ),
    ];

    if (items.isEmpty) return const SizedBox.shrink();
    return QuickActionGrid(items: items);
  }
}

/// "میرا آج کا کام" for the accountant.
class _FinanceTasks extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;
  final List<bool> done;
  final void Function(int, bool) onToggle;

  const _FinanceTasks({
    required this.can,
    required this.moduleOk,
    required this.done,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(Widget screen) => pushM360Page(context, screen);

    final todayCollection = ref.watch(todayCollectionProvider).valueOrNull;
    final overview = ref.watch(financeOverviewProvider).valueOrNull;
    final feeSummary = ref.watch(feeSummaryProvider).valueOrNull;

    final entries = <({TodayTask task, VoidCallback? action, int slot})>[];

    if (can(AppPermissions.collectFees) && moduleOk('fees')) {
      entries.add((
        task: TodayTask(
          label: 'آج کی وصولی مکمل کریں',
          subtitle: todayCollection == null
              ? null
              : todayCollection > 0
                  ? '${formatPK(todayCollection)} وصول ہو چکے'
                  : 'ابھی کوئی وصولی نہیں',
          done: false,
        ),
        action: () => go(const FeeManagementScreen()),
        slot: 0,
      ));
    }
    if (can(AppPermissions.createFinance)) {
      entries.add((
        task: TodayTask(
          label: 'آج کے اخراجات درج کریں',
          subtitle: overview == null
              ? null
              : overview.todayExpenses > 0
                  ? '${formatPK(overview.todayExpenses)} درج ہیں'
                  : 'ابھی کوئی خرچ درج نہیں',
          done: false,
        ),
        action: () =>
            requestShellNav(ref, FinanceSection.expenses.destinationId),
        slot: 1,
      ));
    }
    if (can(AppPermissions.viewFees) && moduleOk('fees')) {
      entries.add((
        task: TodayTask(
          label: 'بقایا فیس کا جائزہ لیں',
          subtitle: feeSummary == null
              ? null
              : '${formatPK(feeSummary.totalDue)} باقی',
          done: false,
        ),
        action: () => go(const FeeManagementScreen()),
        slot: 2,
      ));
    }

    if (entries.isEmpty) return const SizedBox.shrink();
    return TodayTasks(
      tasks: [
        for (final e in entries)
          e.task.copyWith(
            done: e.slot == 0
                ? ((todayCollection ?? 0) > 0 || done[e.slot])
                : e.slot == 1
                    ? ((overview?.todayExpenses ?? 0) > 0 || done[e.slot])
                    : done[e.slot],
          ),
      ],
      onToggle: (i, v) => onToggle(entries[i].slot, v),
      rowActions: [for (final e in entries) e.action],
    );
  }
}

/// دارالاقامہ ڈیش بورڈ — §13 (Phase 7b)
/// Hostel dashboard (nazim_darul_iqama, warden, hostel_manager).
///
/// Phase 15b: real hostel data (migration 076) — rooms, residents
/// and occupancy from hostelRoomsProvider; quick action opens the
/// hostel screen (rooms, allocations, night roll-call).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/services/role_service.dart';
import '../../widgets/dashboard/dashboard_scaffold.dart';
import '../../widgets/dashboard/day_timeline.dart';
import '../../widgets/dashboard/quick_actions.dart';
import '../common/dashboard_guide_screen.dart';
import '../../widgets/dashboard/dashboard_stat_card.dart';
import '../../../core/design/m360.dart';
import '../../shell/shell_nav.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../teacher/attendance_screen.dart';
import '../hostel/hostel_screen.dart';
import '../../../providers/hostel_provider.dart';

class HostelDashboardScreen extends ConsumerWidget {
  const HostelDashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Display name contract: local profile edit wins; never an email.
    final userName = ref.watch(displayNameProvider('وارڈن'));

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
        roleLabel: snap.data?.isEmpty == true ? null : snap.data,
        actions: const [DashboardGuideButton(roleKey: 'hostel')],
        schedule: const DayTimeline(),
        stats: _HostelStats(can: can, moduleOk: moduleOk),
        quickActionsTitle: 'فوری عمل',
        quickActions: _HostelQuickActions(can: can, moduleOk: moduleOk),
      ),
    );
  }
}

/// Hostel stat cards — real occupancy (Phase 15b).
class _HostelStats extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _HostelStats({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!can(AppPermissions.viewHostel) || !moduleOk('hostel')) {
      return const SizedBox.shrink();
    }
    final rooms = ref.watch(hostelRoomsProvider).valueOrNull;
    final residents = rooms?.fold<int>(0, (sum, r) => sum + r.occupied);
    final capacity = rooms?.fold<int>(0, (sum, r) => sum + r.room.capacity);
    String v(int? n) => n == null ? '—' : '$n';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        M360SectionHeader(title: 'دارالاقامہ کا جائزہ'),
        M360StatGrid(
          children: [
            DashboardStatCard(
              icon: Icons.people_outline,
              label: 'رہائشی طلبہ',
              value: v(residents),
              color: Theme.of(context).colorScheme.primary,
            ),
            DashboardStatCard(
              icon: Icons.bed_outlined,
              label: 'کمرے',
              value: v(rooms?.length),
              color: Theme.of(context).colorScheme.primary,
            ),
            DashboardStatCard(
              icon: Icons.check_circle_outline,
              label: 'کل گنجائش',
              value: v(capacity),
              color: Theme.of(context).colorScheme.primary,
            ),
            DashboardStatCard(
              icon: Icons.event_available_outlined,
              label: 'خالی جگہ',
              value: (residents == null || capacity == null)
                  ? '—'
                  : '${capacity - residents}',
              color: Theme.of(context).colorScheme.primary,
            ),
          ],
        ),
      ],
    );
  }
}

/// Hostel quick actions (Phase 15b): دارالاقامہ opens the real
/// hostel screen; حاضری and رپورٹ reuse real screens.
class _HostelQuickActions extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _HostelQuickActions({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!can(AppPermissions.viewHostel) || !moduleOk('hostel')) {
      return const SizedBox.shrink();
    }

    void go(Widget screen) => pushM360Page(context, screen);

    final items = [
      QuickActionItem(
        icon: Icons.bed_outlined,
        label: 'دارالاقامہ',
        onTap: () => go(const HostelScreen()),
      ),
      if (can(AppPermissions.viewAttendance) ||
          can(AppPermissions.markAttendance))
        QuickActionItem(
          icon: Icons.fact_check_outlined,
          label: 'حاضری',
          onTap: () => go(const AttendanceScreen()),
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

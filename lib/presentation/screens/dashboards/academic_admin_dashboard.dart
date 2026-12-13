/// تعلیمی نظام ڈیش بورڈ — §12 (Phase 7b)
/// Academic admin dashboard (nazim_taleem, nazim_hifz).
///
/// * Stats: درجات، اساتذہ، طلبہ، آج حاضری، زیرِ تکمیل نتائج — all from
///   real queries ([academicOverviewProvider]).
/// * Quick actions: استاد مقرر کریں، جماعت بنائیں،
///   امتحان بنائیں (step-by-step wizard)، نتائج دیکھیں — each gated on
///   its own permission. (نصاب has no data source yet, so the action is
///   omitted rather than shown as a placeholder.)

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
import '../../../providers/auth_provider.dart';
import '../../../providers/dashboard_data_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../admin/darja_screen.dart';
import '../admin/staff_list_screen.dart';
import '../admin/student_list_screen.dart';
import '../teacher/attendance_screen.dart';
import '../teacher/results_screen.dart';
import 'exam_wizard_screen.dart';

class AcademicAdminDashboardScreen extends ConsumerWidget {
  const AcademicAdminDashboardScreen({super.key});

  /// Phase 5: pull-to-refresh reloads the dashboard data from the
  /// server; the indicator settles when the reload finishes. Errors are
  /// swallowed here because the dashboard renders its own AsyncValue
  /// error states.
  static Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(academicOverviewProvider);
    ref.invalidate(tenantModulesProvider);
    try {
      await Future.wait([
        ref.read(academicOverviewProvider.future),
        ref.read(tenantModulesProvider.future),
      ]);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Display name contract: local profile edit wins; never an email.
    final userName = ref.watch(displayNameProvider('ناظم تعلیم'));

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
        actions: const [DashboardGuideButton(roleKey: 'academic_admin')],
        schedule: const DayTimeline(),
        stats: _AcademicStats(can: can, moduleOk: moduleOk),
        alertsTitle: 'اہم امور',
        alerts: _AcademicAlerts(can: can, moduleOk: moduleOk),
        quickActionsTitle: 'فوری عمل',
        quickActions: _AcademicQuickActions(can: can, moduleOk: moduleOk),
      ),
    );
  }
}

/// Academic stat cards — every number from real queries.
class _AcademicStats extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _AcademicStats({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // UI medium (fake zeros): loading/error must not render as a real
    // zero — '…' while loading, '—' on error, numbers only when loaded.
    final overviewAsync = ref.watch(academicOverviewProvider);
    final overview = overviewAsync.valueOrNull;
    final placeholder = overviewAsync.hasError ? '—' : '…';

    final canSeeDarjas =
        can(AppPermissions.viewDarjas) && moduleOk('academics');
    final canSeeTeachers = can(AppPermissions.viewTeachers);
    final canSeeStudents = can(AppPermissions.viewStudents);
    final canSeeAttendance = can(AppPermissions.viewAttendance) ||
        can(AppPermissions.markAttendance);
    final canSeeResults =
        can(AppPermissions.viewResults) || can(AppPermissions.enterResults);

    void go(Widget screen) => pushM360Page(context, screen);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        M360SectionHeader(title: 'تعلیمی جائزہ'),
        // One uniform grid (M360StatGrid): the old hand-built Rows sized
        // each card to its own content, so the subtitle cards rendered
        // taller than their row-mates — and the fifth card sat alone in
        // a full-width Row. The grid gives all five the same cell size
        // and centres a lone last card; the permission `if`s stay on the
        // cards themselves.
        M360StatGrid(
          children: [
            if (canSeeDarjas)
              DashboardStatCard(
                icon: Icons.school_outlined,
                label: 'درجات',
                value: overview == null ? placeholder : '${overview.darjas}',
                color: AppColors.primary,
                onTap: () => go(const DarjaScreen()),
              ),
            if (canSeeTeachers)
              DashboardStatCard(
                icon: Icons.person_outline,
                label: 'اساتذہ',
                value: overview == null
                    ? placeholder
                    : overview.countsUnavailable
                        ? '—'
                        : '${overview.teachers}',
                color: AppColors.info,
                onTap: () => go(const StaffListScreen()),
              ),
            if (canSeeStudents)
              DashboardStatCard(
                icon: Icons.people_outline,
                label: 'طلبہ',
                value: overview == null
                    ? placeholder
                    : overview.countsUnavailable
                        ? '—'
                        : '${overview.students}',
                color: AppColors.primary,
                onTap: () => go(const StudentListScreen()),
              ),
            if (canSeeAttendance)
              DashboardStatCard(
                icon: Icons.fact_check_outlined,
                label: 'آج حاضری',
                value: overview?.attendancePct == null
                    ? (overview == null ? placeholder : '—')
                    : '${overview!.attendancePct!.round()}٪',
                color: AppColors.present,
                subtitle: overview != null && overview.attendancePct == null
                    ? 'ابھی شروع نہیں ہوئی'
                    : null,
                onTap: overview?.attendancePct == null
                    ? () => go(const AttendanceScreen())
                    : null,
              ),
            if (canSeeResults)
              DashboardStatCard(
                icon: Icons.assessment_outlined,
                label: 'زیرِ تکمیل نتائج',
                value: overview == null
                    ? placeholder
                    : '${overview.pendingResults}',
                color: (overview?.pendingResults ?? 0) > 0
                    ? AppColors.warning
                    : AppColors.success,
                subtitle: overview == null
                    ? null
                    : overview.pendingResults == 0
                        ? 'سب نتائج درج ہیں'
                        : 'امتحانات کے نتائج باقی',
                onTap: (overview?.pendingResults ?? 0) > 0
                    ? () => go(const ResultsScreen())
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}

/// Academic alerts — each with an action.
class _AcademicAlerts extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _AcademicAlerts({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = <Widget>[];

    void go(Widget screen) => pushM360Page(context, screen);

    final overview = ref.watch(academicOverviewProvider).valueOrNull;

    if ((can(AppPermissions.viewResults) || can(AppPermissions.enterResults)) &&
        overview != null &&
        overview.pendingResults > 0) {
      alerts.add(AlertCard(
        icon: Icons.assessment_outlined,
        message: overview.pendingResults == 1
            ? '1 امتحان کے نتائج درج نہیں ہوئے'
            : '${overview.pendingResults} امتحانات کے نتائج درج نہیں ہوئے',
        actionLabel: 'درج کریں',
        onAction: () => go(const ResultsScreen()),
      ));
    }

    if ((can(AppPermissions.viewAttendance) ||
            can(AppPermissions.markAttendance)) &&
        overview != null &&
        overview.attendancePct == null) {
      alerts.add(AlertCard(
        icon: Icons.fact_check_outlined,
        message: 'آج کی حاضری ابھی شروع نہیں ہوئی',
        actionLabel: 'حاضری لگائیں',
        onAction: () => go(const AttendanceScreen()),
        severity: AlertSeverity.info,
      ));
    }

    if (alerts.isEmpty) return const SizedBox.shrink();
    return Column(children: alerts);
  }
}

/// Academic quick actions — each gated on its own permission.
class _AcademicQuickActions extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _AcademicQuickActions({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(Widget screen) => pushM360Page(context, screen);

    final items = [
      if (can(AppPermissions.createTeachers))
        QuickActionItem(
          icon: Icons.group_add_outlined,
          label: 'استاد مقرر کریں',
          onTap: () => go(const StaffListScreen()),
        ),
      if (can(AppPermissions.manageDarjas) && moduleOk('academics'))
        QuickActionItem(
          icon: Icons.school_outlined,
          label: 'جماعت بنائیں',
          onTap: () => go(const DarjaScreen()),
        ),
      if (can(AppPermissions.createExams))
        QuickActionItem(
          icon: Icons.assignment_outlined,
          label: 'امتحان بنائیں',
          color: AppColors.accent,
          onTap: () => go(const ExamWizardScreen()),
        ),
      if (can(AppPermissions.viewResults))
        QuickActionItem(
          icon: Icons.assessment_outlined,
          label: 'نتائج دیکھیں',
          onTap: () => go(const ResultsScreen()),
        ),
    ];

    if (items.isEmpty) return const SizedBox.shrink();
    return QuickActionGrid(items: items);
  }
}

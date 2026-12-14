/// پرنسپل / مہتمم ڈیش بورڈ — ٹاسک اورینٹڈ کمانڈ سینٹر (redesign v2).
///
/// Replaces the stat-card-wallpaper layout with a task-oriented command
/// centre:
///
/// * Greeting header (from [DashboardScaffold]): السلام علیکم + user name +
///   role + today's date in Urdu (Gregorian + Hijri — rendered by the
///   scaffold itself).
/// * App-bar search entry + a tappable "تلاش کریں..." field opening
///   the shell command palette (REG-P4-006: the [GlobalSearchPage]
///   duplicate was removed — search has one surface now).
/// * "آج کا انتظامی خلاصہ": five tappable key metrics (کل طلبہ، آج کی
///   حاضری، آج کی فیس وصولی، بقایا فیس، فعال کلاسز) — each card jumps to
///   the relevant workflow screen.
/// * "آج کیا کرنا ہے؟": data-driven task list; every task carries a
///   primary CTA button jumping straight into the workflow. An "all done"
///   state renders when nothing is pending.
/// * Data sections, rendered ONLY when their provider exists:
///   آج کی حاضری کا خلاصہ، زیر التواء فیس، حالیہ داخلے، اہم اعلانات،
///   آنے والے امتحانات + a collapsed "مدرسے کے شعبے" nav block.
/// * Mobile-first: single column on mobile, 2-column grid on desktop.
///
/// Presentation layer only: every number comes from existing providers —
/// [dashboardStatsProvider], [feeSummaryProvider], [feeAggregateProvider],
/// [todayCollectionProvider], [examsWithoutResultsProvider],
/// [newAdmissionsProvider], [allExamsProvider], [announcementListProvider],
/// [safeDarjaListProvider]. No new backend calls, no mock data; permission
/// and module gating ([hasPermissionProvider], [tenantModulesProvider])
/// preserved from the previous design.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/services/role_service.dart';
import '../../../data/models/fee.dart';
import '../../widgets/dashboard/alert_card.dart';
import '../../widgets/dashboard/dashboard_scaffold.dart';
import '../../widgets/dashboard/dashboard_section.dart';
import '../../widgets/dashboard/schedule_slot.dart';
import '../../widgets/dashboard/dashboard_stat_card.dart';
import '../../../core/design/m360.dart';
import '../../../core/utils/money_format.dart';
import '../../../core/utils/meta_join.dart';
import '../../shell/shell_nav.dart';
import '../../viewmodels/finance/financial_views.dart';
import '../../../providers/admin_dashboard_provider.dart';
import '../../../providers/announcement_provider.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/day_schedule_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../../providers/dashboard_data_provider.dart';
import '../../../providers/result_provider.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../admin/darja_screen.dart';
import '../admin/fee_management_screen.dart';
import '../finance/finance_hub_screen.dart';
import '../admin/library_screen.dart';
import '../admin/staff_list_screen.dart';
import '../admin/student_list_screen.dart';
import '../settings/user_management_hub.dart';
import '../common/announcements_screen.dart';
import '../common/dashboard_guide_screen.dart';
import '../teacher/attendance_screen.dart';
import '../teacher/results_screen.dart';
import 'exam_dashboard.dart';
import 'exam_wizard_screen.dart';

class PrincipalDashboardScreen extends ConsumerWidget {
  const PrincipalDashboardScreen({super.key});

  /// Phase 5: pull-to-refresh reloads the dashboard data from the
  /// server. Plain providers are invalidated only; FutureProviders are
  /// also awaited so the indicator settles when the reload finishes.
  /// Errors are swallowed here because the dashboard renders its own
  /// AsyncValue error states.
  static Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(dashboardStatsProvider);
    ref.invalidate(feeSummaryProvider);
    ref.invalidate(todayCollectionProvider);
    ref.invalidate(examsWithoutResultsProvider);
    ref.invalidate(newAdmissionsProvider);
    ref.invalidate(feeAggregateProvider);
    ref.invalidate(outstandingFeesWindowProvider);
    ref.invalidate(outstandingFeesProvider);
    ref.invalidate(allExamsProvider);
    ref.invalidate(tenantModulesProvider);
    ref.invalidate(announcementListProvider);
    try {
      await Future.wait([
        ref.read(dashboardStatsProvider.future),
        ref.read(feeSummaryProvider.future),
        ref.read(todayCollectionProvider.future),
        ref.read(examsWithoutResultsProvider.future),
        ref.read(newAdmissionsProvider.future),
        ref.read(feeAggregateProvider.future),
        ref.read(allExamsProvider.future),
        ref.read(tenantModulesProvider.future),
      ]);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Display name contract: local profile edit wins; never an email.
    final userName = ref.watch(displayNameProvider('مہتمم'));

    final roleService = ref.watch(roleServiceProvider);
    final roleKeys = ref.watch(activeRoleKeysProvider);

    // REG-P2-009: fail closed while the tenant module set is still
    // loading. A null set means "unknown", never "everything enabled":
    // module-gated tiles stay hidden until the set resolves (a loaded
    // empty set hides them too). While loading, the two widgets below
    // show a skeleton instead of an empty/denied state, so the UI never
    // claims "no access" for a module that simply hasn't resolved yet.
    final modulesAsync = ref.watch(tenantModulesProvider);
    final modulesLoading = modulesAsync.isLoading;
    final enabledModules = modulesAsync.valueOrNull;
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
        actions: [
          IconButton(
            tooltip: 'تلاش کریں',
            icon: const Icon(Icons.search_outlined),
            onPressed: () => _openSearch(ref),
          ),
          const DashboardGuideButton(roleKey: 'principal'),
        ],
        schedule: ScheduleSlot(scheduleProvider: principalDayScheduleProvider),
        stats: _KeyMetrics(
            can: can, moduleOk: moduleOk, modulesLoading: modulesLoading),
        alertsTitle: 'آج کیا کرنا ہے؟',
        alerts: _TodayTasks(
            can: can, moduleOk: moduleOk, modulesLoading: modulesLoading),
        sections: [
          _ResponsiveSections(can: can, moduleOk: moduleOk),
          _DepartmentsSection(can: can, moduleOk: moduleOk),
        ],
      ),
    );
  }

  /// Opens the shell command palette (REG-P4-006).
  static void _openSearch(WidgetRef ref) {
    requestShellPalette(ref);
  }
}

// ─────────────────────────────────────────────
// "آج کا انتظامی خلاصہ" — tappable key metrics
// ─────────────────────────────────────────────

/// Five live metrics, each card deep-linking to its workflow screen.
/// Single column stack + tappable search entry on top; metrics render as
/// a 2-column grid on mobile, a 5-across row on desktop.
class _KeyMetrics extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  /// True while the tenant module set is still loading: the empty state
  /// below becomes a skeleton instead of "رسائی نہیں" (REG-P2-009).
  final bool modulesLoading;

  const _KeyMetrics({
    required this.can,
    required this.moduleOk,
    required this.modulesLoading,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(dashboardStatsProvider).valueOrNull ??
        const DashboardStats.zero();
    final statsLoading = ref.watch(dashboardStatsProvider).isLoading;
    final feeSummary = ref.watch(feeSummaryProvider).valueOrNull;
    final collectionAsync = ref.watch(todayCollectionProvider);
    final todayCollection = collectionAsync.valueOrNull;

    final canSeeStudents = can(AppPermissions.viewStudents);
    final canSeeAttendance = can(AppPermissions.viewAttendance) ||
        can(AppPermissions.markAttendance);
    final canSeeFees =
        (can(AppPermissions.viewFees) || can(AppPermissions.collectFees)) &&
            moduleOk('fees');
    final canSeeDarjas =
        can(AppPermissions.viewDarjas) && moduleOk('academics');

    void go(Widget screen) => pushM360Page(context, screen);

    final marked = stats.todayPresent + stats.todayAbsent + stats.todayLeave;
    final attendancePct =
        marked == 0 ? null : (stats.todayPresent * 100 / marked);

    final cards = <Widget>[
      if (canSeeStudents)
        DashboardStatCard(
          icon: Icons.people_outline,
          label: 'کل طلبہ',
          value: statsLoading
              ? '…'
              : stats.countsUnavailable
                  ? '—'
                  : '${stats.totalStudents}',
          color: AppColors.primary,
          onTap: () => go(const StudentListScreen()),
        ),
      if (canSeeAttendance)
        DashboardStatCard(
          icon: Icons.fact_check_outlined,
          label: 'آج کی حاضری',
          value: attendancePct == null ? '—' : '${attendancePct.round()}٪',
          color: AppColors.present,
          subtitle: attendancePct == null ? 'ابھی شروع نہیں ہوئی' : null,
          onTap: () => go(const AttendanceScreen()),
        ),
      if (canSeeFees)
        DashboardStatCard(
          icon: Icons.payments_outlined,
          label: 'آج کی فیس وصولی',
          value: todayCollection == null
              ? (collectionAsync.hasError ? '—' : '…')
              : formatPK(todayCollection),
          color: AppColors.success,
          onTap: () => go(const FeeManagementScreen()),
        ),
      if (canSeeFees)
        DashboardStatCard(
          icon: Icons.account_balance_wallet_outlined,
          label: 'بقایا فیس',
          value: feeSummary == null ? '…' : formatPK(feeSummary.totalDue),
          color: AppColors.warning,
          subtitle:
              feeSummary == null ? null : '${feeSummary.pendingCount} بقایاجات',
          onTap: () => go(const FeeManagementScreen()),
        ),
      if (canSeeDarjas)
        DashboardStatCard(
          icon: Icons.school_outlined,
          label: 'فعال کلاسز',
          value: statsLoading
              ? '…'
              : stats.countsUnavailable
                  ? '—'
                  : '${stats.totalClasses}',
          color: AppColors.info,
          onTap: () => go(const DarjaScreen()),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Tappable search entry (app-bar search icon mirrors this).
        _SearchEntry(onTap: () => PrincipalDashboardScreen._openSearch(ref)),
        const SizedBox(height: 16),
        const M360SectionHeader(
          title: 'آج کا انتظامی خلاصہ',
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 8),
        if (cards.isEmpty)
          modulesLoading
              ? const M360LoadingState(itemCount: 3)
              : const M360EmptyState(
                  icon: Icons.visibility_off_outlined,
                  title: 'رسائی نہیں',
                  description: 'اس حصے کو دیکھنے کی اجازت نہیں ہے',
                ),
        if (cards.isNotEmpty)
          // One uniform grid (M360StatGrid): the old hand-chunked rows
          // sized each row to its own tallest card, so rows came out
          // uneven whenever only one row had a subtitle card. The grid
          // gives all cards the same cell size (2 per row below 600dp,
          // 3 above); the permission `if`s stay on the cards list.
          M360StatGrid(children: cards),
      ],
    );
  }
}

/// Tappable fake search field: "تلاش کریں..." — opens the command palette.
class _SearchEntry extends StatelessWidget {
  final VoidCallback onTap;

  const _SearchEntry({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
              horizontal: M360Spacing.md, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: Theme.of(context).dividerColor.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              Icon(Icons.search_outlined,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'تلاش کریں...',
                  style: AppTypography.labelNastaliq.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.normal,
                  ),
                ),
              ),
              Text(
                'طلبہ • اساتذہ • درجات • فیس',
                style: AppTypography.labelSmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// "آج کیا کرنا ہے؟" — data-driven task list
// ─────────────────────────────────────────────

/// Tasks with live counts, each with a primary CTA into the workflow.
/// Renders an honest "all done" state when nothing is pending.
class _TodayTasks extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  /// True while the tenant module set is still loading: the empty state
  /// below becomes a skeleton instead of "سب امور مکمل" (REG-P2-009).
  final bool modulesLoading;

  const _TodayTasks({
    required this.can,
    required this.moduleOk,
    required this.modulesLoading,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = <Widget>[];

    void go(Widget screen) => pushM360Page(context, screen);

    // 1 — حاضری مکمل کریں (remaining = enrolled − marked today).
    if (can(AppPermissions.viewAttendance) ||
        can(AppPermissions.markAttendance)) {
      final stats = ref.watch(dashboardStatsProvider).valueOrNull;
      if (stats != null && stats.totalStudents > 0) {
        final marked =
            stats.todayPresent + stats.todayAbsent + stats.todayLeave;
        final remaining = stats.totalStudents - marked;
        if (remaining > 0) {
          tasks.add(AlertCard(
            icon: Icons.fact_check_outlined,
            message: marked == 0
                ? 'آج کی حاضری ابھی شروع نہیں ہوئی'
                : '$remaining طلبہ کی حاضری باقی ہے',
            actionLabel: 'حاضری لگائیں',
            onAction: () => go(const AttendanceScreen()),
          ));
        }
      }
    }

    // 2 — فیس وصول کریں (pending dues).
    if ((can(AppPermissions.viewFees) || can(AppPermissions.collectFees)) &&
        moduleOk('fees')) {
      final summary = ref.watch(feeSummaryProvider).valueOrNull;
      if (summary != null && summary.pendingCount > 0) {
        tasks.add(AlertCard(
          icon: Icons.payments_outlined,
          message:
              '${summary.pendingCount} بقایاجات — ${formatPK(summary.totalDue)} وصول کرنا ہے',
          actionLabel: 'فیس وصول کریں',
          onAction: () => go(const FeeManagementScreen()),
        ));
      }
    }

    // 3 — نتائج درج کریں (exams with zero result rows).
    if (can(AppPermissions.viewResults) || can(AppPermissions.enterResults)) {
      final pending = ref.watch(examsWithoutResultsProvider).valueOrNull;
      if (pending != null && pending.isNotEmpty) {
        tasks.add(
          AlertCard(
            icon: Icons.assessment_outlined,
            message: pending.length == 1
                ? '«${isolateLatin(pending.first.name)}» کے نتائج درج نہیں ہوئے'
                : '${pending.length} امتحانات کے نتائج درج نہیں ہوئے',
            actionLabel: 'درج کریں',
            onAction: () => go(const ResultsScreen()),
            severity: AlertSeverity.info,
          ),
        );
      }
    }

    // 4 — اعلان کریں (recent announcements exist → review/post; this is a
    // standing CTA, no fake count attached).
    if (can(AppPermissions.sendNotifications)) {
      final announcements = ref.watch(announcementListProvider);
      final recent = announcements.where((a) {
        final cutoff = DateTime.now().subtract(const Duration(days: 7));
        return a.createdAt != null && a.createdAt!.isAfter(cutoff);
      }).length;
      if (recent > 0) {
        tasks.add(AlertCard(
          icon: Icons.campaign_outlined,
          message: 'پچھلے 7 دنوں میں $recent نئے اعلانات شائع ہوئے',
          actionLabel: 'اعلانات دیکھیں',
          onAction: () => go(const AnnouncementsScreen()),
          severity: AlertSeverity.info,
        ));
      }
    }

    if (tasks.isEmpty) {
      // REG-P2-009: while modules are still loading, an empty task list
      // proves nothing — show a skeleton, never "all done".
      if (modulesLoading) return const M360LoadingState(itemCount: 3);
      return const M360EmptyState(
        icon: Icons.check_circle_outline,
        title: 'سب امور مکمل',
        description: 'کوئی زیر التواء کام نہیں',
      );
    }
    return Column(children: tasks);
  }
}

// ─────────────────────────────────────────────
// Data sections (responsive 1-col / 2-col)
// ─────────────────────────────────────────────

/// Wraps the five data sections: single column on mobile, 2-column grid
/// on desktop.
class _ResponsiveSections extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _ResponsiveSections({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sections = <Widget>[
      if (can(AppPermissions.viewAttendance) ||
          can(AppPermissions.markAttendance))
        const _AttendanceSummarySection(),
      if ((can(AppPermissions.viewFees) || can(AppPermissions.collectFees)) &&
          moduleOk('fees'))
        const _PendingFeesSection(),
      if (can(AppPermissions.createStudents) ||
          can(AppPermissions.viewStudents))
        const _RecentAdmissionsSection(),
      if (can(AppPermissions.viewAnnouncements)) const _AnnouncementsSection(),
      if (can(AppPermissions.viewExams)) const _UpcomingExamsSection(),
    ];

    if (sections.isEmpty) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 720) {
          // Desktop: two masonry-style columns (manual split, not a
          // fixed-extent grid — sections have variable content heights).
          final left = <Widget>[];
          final right = <Widget>[];
          for (var i = 0; i < sections.length; i++) {
            (i.isEven ? left : right).add(sections[i]);
          }
          Widget column(List<Widget> items) => Expanded(
                child: Column(
                  children: [
                    for (var i = 0; i < items.length; i++) ...[
                      if (i > 0) const SizedBox(height: 12),
                      items[i],
                    ],
                  ],
                ),
              );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              column(left),
              const SizedBox(width: 12),
              column(right),
            ],
          );
        }
        return Column(
          children: [
            for (var i = 0; i < sections.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              sections[i],
            ],
          ],
        );
      },
    );
  }
}

/// Section card shell: [M360Card] + [M360SectionHeader] with an optional
/// "view all" action.
class _SectionCard extends StatelessWidget {
  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Widget child;

  const _SectionCard({
    required this.title,
    required this.child,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return M360Card(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          M360SectionHeader(
            title: title,
            actionLabel: actionLabel,
            onAction: onAction,
            padding: EdgeInsets.zero,
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

/// آج کی حاضری کا خلاصہ — present/absent/leave + coverage bar.
class _AttendanceSummarySection extends ConsumerWidget {
  const _AttendanceSummarySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(dashboardStatsProvider);

    void go() => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AttendanceScreen()),
        );

    return _SectionCard(
      title: 'آج کی حاضری کا خلاصہ',
      actionLabel: 'حاضری',
      onAction: go,
      child: async.when(
        loading: () => const M360LoadingState(itemCount: 3),
        error: (e, _) => M360ErrorState(
          message: 'ڈیٹا لوڈ نہیں ہو سکا',
          onRetry: () {
            ref.invalidate(dashboardStatsProvider);
          },
        ),
        data: (stats) {
          final marked =
              stats.todayPresent + stats.todayAbsent + stats.todayLeave;
          if (stats.countsUnavailable || stats.attendanceUnavailable) {
            return M360ErrorState(
              message: 'حاضری کا ڈیٹا لوڈ نہیں ہو سکا',
              onRetry: () {
                ref.invalidate(dashboardStatsProvider);
              },
            );
          }
          if (stats.totalStudents == 0) {
            return const M360EmptyState(
              icon: Icons.people_outline,
              title: 'کوئی طالب علم نہیں',
              description: 'ابھی کوئی طالب علم درج نہیں ہے',
            );
          }
          final pct = marked == 0
              ? 0.0
              : (stats.todayPresent / stats.totalStudents).clamp(0.0, 1.0);
          return Column(
            children: [
              Row(
                children: [
                  _MiniCount(
                    label: 'حاضر',
                    count: stats.todayPresent,
                    color: AppColors.present,
                  ),
                  const SizedBox(width: 6),
                  _MiniCount(
                    label: 'غیر حاضر',
                    count: stats.todayAbsent,
                    color: AppColors.error,
                  ),
                  const SizedBox(width: 6),
                  _MiniCount(
                    label: 'چھٹی',
                    count: stats.todayLeave,
                    color: AppColors.leave,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: pct,
                  minHeight: 8,
                  backgroundColor: AppColors.divider.withValues(alpha: 0.4),
                  valueColor: AlwaysStoppedAnimation<Color>(
                      context.fg(AppColors.present)),
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  marked == 0
                      ? 'ابھی حاضری شروع نہیں ہوئی'
                      : '$marked از ${stats.totalStudents} طلبہ کی حاضری لگ چکی',
                  style: AppTypography.bodySmall,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MiniCount extends StatelessWidget {
  final String label;
  final int count;
  final Color color;

  const _MiniCount({
    required this.label,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      // No outer margin: inter-tile spacing is provided by the parent Row,
      // so the tiles align flush with full-width elements above/below.
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: M360Spacing.xs),
        decoration: BoxDecoration(
          color: context.fg(color.withValues(alpha: 0.1)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            Text(
              '$count',
              style: AppTypography.customBody(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: context.fg(color),
              ),
            ),
            Text(label, style: AppTypography.labelSmall),
          ],
        ),
      ),
    );
  }
}

/// زیر التواء فیس — pending dues + top unpaid rows.
/// PERF-C1: numbers come from the shared dashboard aggregate
/// (dashboardStatsProvider.pendingFees / topPendingFees) — this
/// section previously watched the entire fee history to show
/// three rows.
class _PendingFeesSection extends ConsumerWidget {
  const _PendingFeesSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(dashboardStatsProvider);

    void go() => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const FeeManagementScreen()),
        );

    return _SectionCard(
      title: 'زیر التواء فیس',
      actionLabel: 'فیس',
      onAction: go,
      child: async.when(
        loading: () => const M360LoadingState(itemCount: 3),
        error: (e, _) => M360ErrorState(
          message: 'ڈیٹا لوڈ نہیں ہو سکا',
          onRetry: () {
            ref.invalidate(dashboardStatsProvider);
          },
        ),
        data: (stats) {
          if (stats.feesUnavailable) {
            return M360ErrorState(
              message: 'ڈیٹا لوڈ نہیں ہو سکا',
              onRetry: () {
                ref.invalidate(feeAggregateProvider);
                ref.invalidate(dashboardStatsProvider);
              },
            );
          }
          if (stats.pendingFeeCount == 0) {
            return const M360EmptyState(
              icon: Icons.check_circle_outline,
              title: 'کوئی بقایا نہیں',
              description: 'تمام فیس ادا شدہ ہے',
            );
          }
          return Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${stats.pendingFeeCount} بقایاجات',
                      style: AppTypography.labelNastaliq,
                    ),
                  ),
                  Text(
                    formatPK(stats.pendingFees),
                    style: AppTypography.customBody(
                      fontWeight: FontWeight.bold,
                      color: context.fg(AppColors.warning),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final fee in stats.topPendingFees)
                _FeeRow(
                  studentName: fee.studentName,
                  month: fee.month,
                  remaining: fee.remaining,
                  status: fee.status,
                ),
              if (stats.pendingFeeCount > stats.topPendingFees.length)
                Padding(
                  padding: const EdgeInsets.only(top: M360Spacing.xxs),
                  child: Text(
                    'اور ${stats.pendingFeeCount - stats.topPendingFees.length} بقایاجات…',
                    style: AppTypography.labelSmall,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _FeeRow extends StatelessWidget {
  final String studentName;
  final String month;
  final double remaining;
  final FeeStatus status;

  const _FeeRow({
    required this.studentName,
    required this.month,
    required this.remaining,
    required this.status,
  });

  /// Maps the fee domain status to the canonical chip status.
  M360FeeStatus get _chipStatus => switch (status) {
        FeeStatus.paid => M360FeeStatus.paid,
        FeeStatus.partial => M360FeeStatus.partial,
        FeeStatus.pending => M360FeeStatus.due,
        FeeStatus.pastDue => M360FeeStatus.overdue,
      };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  studentName,
                  style: AppTypography.customBody(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  monthLabelUrdu(month),
                  style: AppTypography.labelSmall,
                ),
              ],
            ),
          ),
          M360StatusChip.fee(fee: _chipStatus),
          const SizedBox(width: 8),
          Text(
            formatPK(remaining),
            style: AppTypography.customBody(
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

/// حالیہ داخلے — students admitted in the last 7 days
/// ([newAdmissionsProvider]).
class _RecentAdmissionsSection extends ConsumerWidget {
  const _RecentAdmissionsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(newAdmissionsProvider);

    void go() => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const StudentListScreen()),
        );

    return _SectionCard(
      title: 'حالیہ داخلے',
      actionLabel: 'طلبہ',
      onAction: go,
      child: async.when(
        loading: () => const M360LoadingState(itemCount: 3),
        error: (e, _) => M360ErrorState(
          message: 'ڈیٹا لوڈ نہیں ہو سکا',
          onRetry: () => ref.refresh(newAdmissionsProvider.future),
        ),
        data: (students) {
          if (students.isEmpty) {
            return const M360EmptyState(
              icon: Icons.person_add_outlined,
              title: 'کوئی نیا داخلہ نہیں',
              description: 'پچھلے 7 دنوں میں کوئی داخلہ نہیں ہوا',
            );
          }
          return Column(
            children: [
              for (final s in students.take(4))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor:
                        context.fg(AppColors.primary.withValues(alpha: 0.12)),
                    child: Text(
                      s.name.isNotEmpty ? s.name.characters.first : '?',
                      style: AppTypography.customBody(
                        fontWeight: FontWeight.bold,
                        color: context.fg(AppColors.primary),
                      ),
                    ),
                  ),
                  title: Text(
                    s.name,
                    style: AppTypography.labelNastaliq.copyWith(fontSize: 15),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    joinMeta([
                      s.darjaName,
                      if (s.rollNo.isNotEmpty)
                        'رول نمبر ${isolateLatin(s.rollNo)}',
                    ]),
                    style: AppTypography.labelSmall,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// اہم اعلانات — pinned first, then newest.
class _AnnouncementsSection extends ConsumerWidget {
  const _AnnouncementsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final announcements = ref.watch(announcementListProvider);

    void go() => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AnnouncementsScreen()),
        );

    final sorted = [...announcements]..sort((a, b) {
        if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
        final at = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bt = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bt.compareTo(at);
      });

    return _SectionCard(
      title: 'اہم اعلانات',
      actionLabel: 'سب دیکھیں',
      onAction: go,
      child: sorted.isEmpty
          ? const M360EmptyState(
              icon: Icons.campaign_outlined,
              title: 'کوئی اعلان نہیں',
              description: 'ابھی کوئی اعلان شائع نہیں ہوا',
            )
          : Column(
              children: [
                for (final a in sorted.take(4))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      a.isPinned
                          ? Icons.push_pin_outlined
                          : Icons.campaign_outlined,
                      color: a.isPinned
                          ? context.fg(AppColors.warning)
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                      size: 20,
                    ),
                    title: Text(
                      a.title,
                      style: AppTypography.labelNastaliq.copyWith(fontSize: 15),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: a.createdAt == null
                        ? null
                        : Text(
                            _timeAgo(a.createdAt!),
                            style: AppTypography.labelSmall,
                          ),
                    onTap: go,
                  ),
              ],
            ),
    );
  }
}

/// آنے والے امتحانات — exams with exam_date ≥ today, soonest first.
class _UpcomingExamsSection extends ConsumerWidget {
  const _UpcomingExamsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(allExamsProvider);

    void go() => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ExamDashboardScreen()),
        );

    return _SectionCard(
      title: 'آنے والے امتحانات',
      actionLabel: 'امتحانات',
      onAction: go,
      child: async.when(
        loading: () => const M360LoadingState(itemCount: 3),
        error: (e, _) => M360ErrorState(
          message: 'ڈیٹا لوڈ نہیں ہو سکا',
          onRetry: () => ref.refresh(allExamsProvider.future),
        ),
        data: (exams) {
          final now = DateTime.now();
          final today = DateTime(now.year, now.month, now.day);
          final upcoming = exams
              .map((e) => (exam: e, date: DateTime.tryParse(e.examDate)))
              .where((r) => r.date != null && !r.date!.isBefore(today))
              .toList()
            ..sort((a, b) => a.date!.compareTo(b.date!));
          if (upcoming.isEmpty) {
            return const M360EmptyState(
              icon: Icons.assignment_outlined,
              title: 'کوئی امتحان شیڈول نہیں',
              description: 'آنے والے امتحانات کی فہرست خالی ہے',
            );
          }
          return Column(
            children: [
              for (final r in upcoming.take(4))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.event_outlined,
                    color: context.fg(AppColors.info),
                    size: 20,
                  ),
                  title: Text(
                    r.exam.name,
                    style: AppTypography.labelNastaliq.copyWith(fontSize: 15),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    _examDateLabel(r.date!),
                    style: AppTypography.labelSmall,
                  ),
                  onTap: go,
                ),
            ],
          );
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────
// Collapsed nav: "مدرسے کے شعبے"
// ─────────────────────────────────────────────

/// Permission-gated navigation tiles (existing DashboardSection widgets).
/// Kept collapsed so the command centre stays focused; deep-links into
/// every module the role may access.
class _DepartmentsSection extends ConsumerWidget {
  final bool Function(String) can;
  final bool Function(String) moduleOk;

  const _DepartmentsSection({required this.can, required this.moduleOk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(Widget screen) => pushM360Page(context, screen);

    final tiles = [
      if (can(AppPermissions.viewStudents))
        SectionTile(
          icon: Icons.people_outline,
          label: 'طلبہ',
          onTap: () => go(const StudentListScreen()),
        ),
      if (can(AppPermissions.viewTeachers))
        SectionTile(
          icon: Icons.person_outline,
          label: 'اساتذہ',
          onTap: () => go(const StaffListScreen()),
        ),
      if (can(AppPermissions.viewDarjas) && moduleOk('academics'))
        SectionTile(
          icon: Icons.school_outlined,
          label: 'درجات',
          onTap: () => go(const DarjaScreen()),
        ),
      if (can(AppPermissions.viewExams))
        SectionTile(
          icon: Icons.assignment_outlined,
          label: 'امتحانات',
          onTap: () => go(const ExamDashboardScreen()),
        ),
      if (can(AppPermissions.viewResults))
        SectionTile(
          icon: Icons.assessment_outlined,
          label: 'نتائج',
          onTap: () => go(const ResultsScreen()),
        ),
      if (can(AppPermissions.viewFees) && moduleOk('fees'))
        SectionTile(
          icon: Icons.payments_outlined,
          label: 'فیس',
          onTap: () => go(const FeeManagementScreen()),
        ),
      if (can(AppPermissions.viewFinance))
        SectionTile(
          icon: Icons.account_balance_outlined,
          label: 'مالی حساب',
          onTap: () =>
              requestShellNav(ref, FinanceSection.dashboard.destinationId),
        ),
      if (can(AppPermissions.viewReports))
        SectionTile(
          icon: Icons.bar_chart_outlined,
          label: 'رپورٹس',
          onTap: () => requestShellNav(ref, 'finance_reports'),
        ),
      if (can(AppPermissions.viewStaff))
        SectionTile(
          icon: Icons.badge_outlined,
          label: 'عملہ',
          onTap: () => go(const StaffListScreen()),
        ),
      if (can(AppPermissions.viewUsers))
        SectionTile(
          icon: Icons.manage_accounts_outlined,
          label: 'صارفین',
          onTap: () => go(const UserManagementHubScreen()),
        ),
      if (can(AppPermissions.createExams))
        SectionTile(
          icon: Icons.add_box_outlined,
          label: 'امتحان بنائیں',
          onTap: () => go(const ExamWizardScreen()),
        ),
      if (can(AppPermissions.viewLibrary) && moduleOk('library'))
        SectionTile(
          icon: Icons.local_library_outlined,
          label: 'کتب خانہ',
          onTap: () => go(const LibraryScreen()),
        ),
    ];

    if (tiles.isEmpty) return const SizedBox.shrink();
    return DashboardSection(
      title: 'مدرسے کے شعبے',
      icon: Icons.dashboard_outlined,
      initiallyExpanded: false,
      tiles: tiles,
    );
  }
}

// ─────────────────────────────────────────────
// Helpers
// ─────────────────────────────────────────────

/// Relative Urdu timestamp for announcements.
String _timeAgo(DateTime at) {
  final diff = DateTime.now().difference(at);
  if (diff.inMinutes < 1) return 'ابھی';
  if (diff.inMinutes < 60) return '${diff.inMinutes} منٹ پہلے';
  if (diff.inHours < 24) {
    return diff.inHours == 1 ? '1 گھنٹہ پہلے' : '${diff.inHours} گھنٹے پہلے';
  }
  final now = DateTime.now();
  final yesterday = now.subtract(const Duration(days: 1));
  if (at.year == yesterday.year &&
      at.month == yesterday.month &&
      at.day == yesterday.day) {
    return 'کل';
  }
  return '${at.day}/${at.month}/${at.year}';
}

/// Exam date label: 'آج' | 'کل' | 'n دن بعد' | 'dd/MM/yyyy'.
String _examDateLabel(DateTime date) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final diff = date.difference(today).inDays;
  if (diff == 0) return 'آج';
  if (diff == 1) return 'کل';
  if (diff < 30) return '$diff دن بعد';
  return '${date.day}/${date.month}/${date.year}';
}

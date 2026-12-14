/// کردار کے مطابق ہوم — روٹر
/// Role-aware home router (Phases 7a + 7b).
///
/// [RoleHomeScreen] is the post-login destination (wired to
/// [AuthRoute.home]): it resolves the user's PRIMARY role in the active
/// tenant through [RoleService] and returns the matching dashboard:
///
///   clerk (daftar_dar)                        → ClerkDashboard (دفتر)
///   accountant / nazim_maliyat                → AccountantDashboard (مالیات)
///   academic admin (nazim_taleem, nazim_hifz)  → AcademicAdminDashboard
///   hostel (nazim_darul_iqama, warden,        → HostelDashboard (دارالاقامہ)
///     hostel_manager)
///   librarian                                 → LibraryDashboard (کتب خانہ)
///   exam staff (mumtahin)                     → ExamDashboard (امتحانات)
///   principal-level authority (permission-derived) → PrincipalDashboard
///   teacher-family role keys                      → TeacherDashboard (single shell)
///   parent / student role keys                     → GenericDashboard
///       (parents additionally get the portal section below — their
///       children's attendance + results, Wave 4 REG-P2-031)
///   any other staff role                           → PrincipalDashboard
///       (its sections self-gate on permissions + enabled modules, so an
///       unknown staff role still sees only what it may)
///   no role keys / unknown                        → GenericDashboard
///
/// Staff-dashboard mapping runs BEFORE the permission-derived principal
/// check: e.g. nazim_taleem technically satisfies isPrincipal(), but the
/// mission routes academic admins to the تعلیمی نظام dashboard.
///
/// The fallback is NEVER blank: greeting + latest announcements + profile.
/// Platform operators with zero tenant memberships also land here, with a
/// "پلیٹ فارم کنسول" entry into the guarded '/master' route.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/services/role_service.dart';
import '../../../data/models/attendance_status.dart';
import '../../../data/models/result.dart';
import '../../../data/models/student.dart';
import '../../../providers/parent_portal_provider.dart';
import '../../widgets/dashboard/alert_card.dart';
import '../../widgets/dashboard/dashboard_scaffold.dart';
import '../../widgets/dashboard/day_timeline.dart';
import '../../widgets/dashboard/quick_actions.dart';
import '../../../core/widgets/master_admin_guard.dart'
    show fetchPlatformAdminRole;
import '../../../providers/announcement_provider.dart';
import '../../../providers/auth_provider.dart';
import '../parent/parent_portal_screen.dart' show ParentChildScreen;
import 'academic_admin_dashboard.dart';
import 'accountant_dashboard.dart';
import 'clerk_dashboard.dart';
import 'exam_dashboard.dart';
import 'hostel_dashboard.dart';
import 'library_dashboard.dart';
import 'principal_dashboard.dart';
import 'teacher_dashboard.dart';
import '../../shell/shell_nav.dart';

/// Teacher-family role keys → teacher dashboard. (Permission-derived
/// capabilities still gate every quick action and nav destination.)
const _teacherRoleKeys = {'teacher', 'ustad', 'ustad_hifz'};

/// Learner-family role keys → generic dashboard.
const _learnerRoleKeys = {'parent', 'student'};

/// Phase 7b staff dashboards — checked before the permission-derived
/// principal check (see file doc comment).
const _clerkRoleKeys = {'daftar_dar'};
const _accountantRoleKeys = {'accountant', 'nazim_maliyat'};
const _academicRoleKeys = {'nazim_taleem', 'nazim_hifz'};
const _hostelRoleKeys = {'nazim_darul_iqama', 'warden', 'hostel_manager'};
const _librarianRoleKeys = {'librarian'};
const _examRoleKeys = {'mumtahin'};

class RoleHomeScreen extends ConsumerWidget {
  const RoleHomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roleService = ref.watch(roleServiceProvider);
    final roleKeys = ref.watch(activeRoleKeysProvider);

    if (roleKeys.isEmpty) {
      return const GenericDashboardScreen();
    }

    if (roleKeys.any(_teacherRoleKeys.contains)) {
      // Single-shell model: the teacher dashboard renders directly in the
      // AppShell body. Quick actions navigate via shell destinations
      // (already permission-gated in the nav) — no nested tab shell.
      return TeacherDashboardScreen(
        onMarkAttendance: () => requestShellNav(ref, 'attendance'),
        onViewStudents: () => requestShellNav(ref, 'my-students'),
        onEnterResults: () => requestShellNav(ref, 'results'),
      );
    }

    if (roleKeys.any(_learnerRoleKeys.contains)) {
      return const GenericDashboardScreen();
    }

    // Phase 7b staff dashboards (before the permission-derived
    // principal check — see the file doc comment).
    if (roleKeys.any(_clerkRoleKeys.contains)) {
      return const ClerkDashboardScreen();
    }
    if (roleKeys.any(_accountantRoleKeys.contains)) {
      return const AccountantDashboardScreen();
    }
    if (roleKeys.any(_academicRoleKeys.contains)) {
      return const AcademicAdminDashboardScreen();
    }
    if (roleKeys.any(_hostelRoleKeys.contains)) {
      return const HostelDashboardScreen();
    }
    if (roleKeys.any(_librarianRoleKeys.contains)) {
      return const LibraryDashboardScreen();
    }
    if (roleKeys.any(_examRoleKeys.contains)) {
      return const ExamDashboardScreen();
    }

    // Permission-derived principal authority — never role-name string
    // matching for feature gating (RoleService contract).
    if (roleService.isPrincipal()) {
      return const PrincipalDashboardScreen();
    }

    // Any other staff role: the principal dashboard's sections gate
    // themselves on permissions + enabled modules.
    return const PrincipalDashboardScreen();
  }
}

/// Safe fallback dashboard: greeting + latest announcements + profile.
/// Rendered for unknown/no-role users — never a blank screen.
class GenericDashboardScreen extends ConsumerWidget {
  const GenericDashboardScreen({super.key});

  /// Phase 5: pull-to-refresh reloads the dashboard data from the
  /// server (announcements + the parent portal when shown). The plain
  /// announcements provider is invalidated only; the FutureProviders
  /// are also awaited so the indicator settles when the reload
  /// finishes. Errors are swallowed here because the dashboard renders
  /// its own AsyncValue error states.
  static Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(parentChildrenProvider);
    ref.invalidate(parentResultsProvider);
    ref.invalidate(announcementListProvider);
    try {
      await Future.wait([
        ref.read(parentChildrenProvider.future),
        ref.read(parentResultsProvider.future),
      ]);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Display name contract: local profile edit wins; never an email.
    final userName = ref.watch(displayNameProvider('مہمان'));
    final announcements = ref.watch(announcementListProvider).take(5).toList();
    // Parent portal (Wave 4, REG-P2-031): only parents get the children
    // section — students / no-role users keep the plain generic dashboard.
    final roleKeys = ref.watch(activeRoleKeysProvider);
    final isParent = roleKeys.contains('parent');

    return DashboardScaffold(
      greeting: 'السلام علیکم ورحمۃ اللہ',
      userName: userName,
      onRefresh: () => _refresh(ref),
      schedule: const DayTimeline(),
      stats: _RoleInfoCard(),
      sections: isParent ? const [_ParentPortalSection()] : const [],
      alertsTitle: 'تازہ اعلانات',
      alerts: announcements.isEmpty
          ? const M360EmptyState(
              icon: Icons.campaign_outlined,
              title: 'کوئی اعلان نہیں',
              description: 'ابھی کوئی اعلان شائع نہیں ہوا',
            )
          : Column(
              children: announcements
                  .map((a) => AlertCard(
                        icon: Icons.campaign_outlined,
                        message: a.title,
                        actionLabel: 'دیکھیں',
                        onAction: () => requestShellNav(ref, 'announcements'),
                        severity: AlertSeverity.info,
                      ))
                  .toList(),
            ),
      quickActionsTitle: 'فوری عمل',
      quickActions: QuickActionGrid(items: [
        // Phase 14a: parents jump straight into the full portal
        // (nav id 'parent-fees' kept for deep-link stability).
        if (isParent)
          QuickActionItem(
            icon: Icons.family_restroom_outlined,
            label: 'میرے بچے',
            onTap: () => requestShellNav(ref, 'parent-fees'),
          ),
        QuickActionItem(
          icon: Icons.campaign_outlined,
          label: 'اعلانات',
          onTap: () => requestShellNav(ref, 'announcements'),
        ),
        QuickActionItem(
          icon: Icons.person_outline,
          label: 'میری پروفائل',
          onTap: () => requestShellNav(ref, 'profile'),
        ),
        QuickActionItem(
          icon: Icons.help_outline,
          label: 'رہنمائی',
          onTap: () => requestShellNav(ref, 'guide'),
        ),
        // Platform console — visible only to platform operators.
        QuickActionItem(
          icon: Icons.admin_panel_settings_outlined,
          label: 'پلیٹ فارم',
          onTap: () async {
            final role = await fetchPlatformAdminRole();
            if (!context.mounted) return;
            if (role != null) {
              Navigator.of(context).pushNamed('/master');
            } else {
              showM360SnackBar(context, 'آپ کو رسائی حاصل نہیں', isError: true);
            }
          },
        ),
      ]),
    );
  }
}

/// Shows the user's Urdu role label (or 'مہمان' when none).
class _RoleInfoCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roleService = ref.watch(roleServiceProvider);
    final roleKeys = ref.watch(activeRoleKeysProvider);
    return M360Card(
      child: Row(
        children: [
          Icon(Icons.badge_outlined, color: context.fg(AppColors.primary)),
          const SizedBox(width: 12),
          Expanded(
            child: FutureBuilder<String>(
              future: roleKeys.isEmpty
                  ? Future.value('مہمان')
                  : roleService.roleUrduLabel(roleKeys.first),
              builder: (context, snap) => Text(
                'آپ کا کردار: ${snap.data ?? '…'}',
                style: AppTypography.labelNastaliq.copyWith(
                  fontSize: 17,
                  fontWeight: FontWeight.normal,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// ─────────────────────────────────────────────────────────────
// Parent portal section (Wave 4, REG-P2-031)
// ─────────────────────────────────────────────────────────────

/// Parent portal on the generic dashboard: the parent's own linked
/// children (via `student_guardians`) with their last-30-days attendance
/// counts and latest results.
///
/// This wires the already-real [parentAttendanceProvider] and
/// [parentResultsProvider] into the UI — before Wave 4 their only
/// consumer was the fee-history screen, so parents could see fees but
/// never attendance or results. All reads stay link-scoped + tenant
/// scoped inside those providers; this widget only renders what they
/// return. Rendered only for the `parent` role key (see
/// [GenericDashboardScreen]).
class _ParentPortalSection extends ConsumerWidget {
  const _ParentPortalSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final childrenAsync = ref.watch(parentChildrenProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('میرے بچے — حاضری و نتائج',
            style: AppTypography.titleMedium
                .copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        childrenAsync.when(
          loading: () => const M360Card(
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => const M360Card(
            child: Text('بچوں کی معلومات لوڈ نہیں ہو سکیں۔'),
          ),
          data: (children) {
            if (children.isEmpty) {
              return const M360Card(
                child: Text(
                  'ابھی کوئی بچہ آپ کے اکاؤنٹ سے منسلک نہیں ہے۔ '
                  'منسلک کرنے کے لیے مدرسے کی انتظامیہ سے رابطہ کریں۔',
                ),
              );
            }
            return Column(
              children: [
                for (final child in children)
                  Padding(
                    padding: const EdgeInsets.only(bottom: M360Spacing.xs),
                    child: _ParentChildCard(child: child),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// One linked child: attendance summary (last 30 days) + latest results.
class _ParentChildCard extends ConsumerWidget {
  const _ParentChildCard({required this.child});

  final Student child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final attendanceAsync = ref.watch(
      parentAttendanceProvider(ParentAttendanceArgs(studentId: child.id)),
    );
    final resultsAsync = ref.watch(parentResultsProvider);
    final results = (resultsAsync.valueOrNull ?? const <SubjectResult>[])
        .where((r) => r.studentId == child.id)
        .toList(growable: false);

    final subtitle = [
      if (child.className.isNotEmpty) child.className,
      if (child.rollNo.isNotEmpty) 'رول نمبر ${child.rollNo}',
    ].join(' — ');

    // Phase 14a: tapping the card opens the child's full portal
    // detail (attendance / fees / results / hifz-namaz).
    // Button semantics (Wave H): bare GestureDetector announced
    // no role/label to TalkBack.
    return Semantics(
      button: true,
      label: subtitle.isEmpty ? child.name : '${child.name}، $subtitle',
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ParentChildScreen(childId: child.id),
        ),
      ),
      child: ExcludeSemantics(
        child: GestureDetector(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => ParentChildScreen(childId: child.id),
            ),
          ),
          child: M360Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(child.name,
                    style: AppTypography.titleSmall
                        .copyWith(fontWeight: FontWeight.w600)),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: AppTypography.bodySmall.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
                ],
                const SizedBox(height: 8),
                attendanceAsync.when(
                  loading: () => const Text('حاضری لوڈ ہو رہی ہے…'),
                  error: (_, __) => const Text('حاضری لوڈ نہیں ہو سکی۔'),
                  data: (records) {
                    var present = 0;
                    var absent = 0;
                    var leave = 0;
                    var late = 0;
                    for (final r in records) {
                      switch (r.status) {
                        case AttendanceStatus.present:
                          present++;
                        case AttendanceStatus.absent:
                          absent++;
                        case AttendanceStatus.leave:
                          leave++;
                        case AttendanceStatus.late:
                          late++;
                      }
                    }
                    return Text(
                      'حاضری (۳۰ دن): حاضر $present  •  تاخیر $late  •  '
                      'غیر حاضر $absent  •  چھٹی $leave',
                      style: AppTypography.bodyMedium,
                    );
                  },
                ),
                const SizedBox(height: 6),
                if (resultsAsync.isLoading)
                  const Text('نتائج لوڈ ہو رہے ہیں…')
                else if (results.isEmpty)
                  Text('ابھی کوئی نتیجہ درج نہیں ہوا۔',
                      style: AppTypography.bodySmall.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant))
                else
                  for (final r in results.take(3))
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '${r.subject}: ${r.marksObtained.toStringAsFixed(0)} / '
                        '${r.totalMarks.toStringAsFixed(0)} (${r.grade})',
                        style: AppTypography.bodyMedium,
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

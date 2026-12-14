import 'package:flutter/material.dart' hide DateUtils;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/utils/money_format.dart';
import '../../../core/qr/student_qr.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/attendance_status.dart';
import '../../../data/models/fee.dart';
import '../../../data/models/result.dart';
import '../../../data/models/custom_field.dart';
import '../../../data/models/student.dart';
import '../../../providers/attendance_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../../providers/result_provider.dart';
import '../../../providers/student_provider.dart';
import '../../widgets/common/app_widgets.dart';
import '../common/custom_fields_section.dart';
import '../reports/reports_hub_screen.dart';
import '../whatsapp/whatsapp_queue_screen.dart';
import 'student_dialogs.dart';
import 'student_widgets.dart';

/// طالب علم کا پروفائل — information hub
///
/// Phase 10 (m360): visual/UX layer only — same providers, same tabs,
/// same flows. Deep-pushed detail screen (MaterialPageRoute), so it keeps
/// its own Scaffold with [M360AppBar] — it is not a shell destination.
///
/// Tabs included ONLY where an underlying provider exists in the repo:
///   جائزہ / ذاتی معلومات / حاضری / فیس / امتحانات
/// Omitted (no provider in repo): تعلیم، حفظ، دستاویزات.
class StudentProfileScreen extends ConsumerStatefulWidget {
  final String studentId;

  const StudentProfileScreen({super.key, required this.studentId});

  @override
  ConsumerState<StudentProfileScreen> createState() =>
      _StudentProfileScreenState();
}

class _StudentProfileScreenState extends ConsumerState<StudentProfileScreen>
    with SingleTickerProviderStateMixin {
  static const _tabs = ['جائزہ', 'ذاتی معلومات', 'حاضری', 'فیس', 'امتحانات'];
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabs.length, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final studentAsync = ref.watch(studentByIdProvider(widget.studentId));

    return Scaffold(
      appBar: const M360AppBar(title: 'طالب علم کا پروفائل'),
      body: studentAsync.when(
        loading: () => const M360LoadingState(),
        error: (_, __) => M360ErrorState(
          message: 'طالب علم کی معلومات لوڈ کرنے میں خطا',
          onRetry: () => ref.invalidate(studentByIdProvider(widget.studentId)),
        ),
        data: (student) {
          if (student == null) {
            return const M360EmptyState(
              icon: Icons.person_off_outlined,
              title: 'طالب علم نہیں ملا',
              description: 'یہ ریکارڈ دستیاب نہیں',
            );
          }
          // Phase 8: the identity hero scrolls away; only the TabBar
          // stays pinned. The old Column pinned hero + tabs above the
          // TabBarView — 464dp of a 360x780 phone (59%) before any tab
          // content. NestedScrollView coordinates the header scroll
          // with each tab's own list.
          return NestedScrollView(
            headerSliverBuilder: (context, innerBoxIsScrolled) => [
              SliverToBoxAdapter(
                child: _IdentityHeader(
                  student: student,
                  onFee: () =>
                      StudentDialogs.showFeeCollection(context, ref, student),
                  onEdit: () =>
                      StudentDialogs.showEditStudent(context, ref, student),
                  onAttendance: () => _tabController.animateTo(2),
                  onReport: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ReportsHubScreen(),
                    ),
                  ),
                ),
              ),
              SliverPersistentHeader(
                pinned: true,
                delegate: _TabBarDelegate(
                  TabBar(
                    controller: _tabController,
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    labelColor: context.fg(AppColors.primaryDark),
                    unselectedLabelColor:
                        Theme.of(context).colorScheme.onSurfaceVariant,
                    labelStyle:
                        AppTypography.labelNastaliq.copyWith(fontSize: 15),
                    unselectedLabelStyle:
                        AppTypography.labelNastaliq.copyWith(fontSize: 15),
                    tabs: _tabs.map((t) => Tab(text: t)).toList(),
                  ),
                  backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                  height: m360TabBarHeight(context),
                ),
              ),
            ],
            body: TabBarView(
              controller: _tabController,
              children: [
                _OverviewTab(student: student),
                _PersonalInfoTab(student: student),
                _AttendanceTab(student: student),
                _FeesTab(student: student),
                _ExamsTab(student: student),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Pinned TabBar delegate (phase 8): the tab strip stays reachable
// while the identity hero above it scrolls away.
// ─────────────────────────────────────────────────────────────

class _TabBarDelegate extends SliverPersistentHeaderDelegate {
  const _TabBarDelegate(this.tabBar,
      {required this.backgroundColor, required this.height});

  final TabBar tabBar;
  final Color backgroundColor;

  /// Scale-aware height (sweep W3 D3): 46 + (scale - 1) * 27, so
  /// Nastaleeq tab labels are not clipped at large text scales.
  final double height;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    // Opaque background so tab content never shows through the strip
    // while it is pinned over the scrolling list.
    return ColoredBox(
        color: backgroundColor, child: SizedBox(height: height, child: tabBar));
  }

  @override
  bool shouldRebuild(_TabBarDelegate oldDelegate) =>
      oldDelegate.tabBar != tabBar ||
      oldDelegate.backgroundColor != backgroundColor ||
      oldDelegate.height != height;
}

// ─────────────────────────────────────────────────────────────
// Identity header with contextual quick actions
// ─────────────────────────────────────────────────────────────

class _IdentityHeader extends StatelessWidget {
  final Student student;
  final VoidCallback onFee;
  final VoidCallback onEdit;
  final VoidCallback onAttendance;
  final VoidCallback onReport;

  const _IdentityHeader({
    required this.student,
    required this.onFee,
    required this.onEdit,
    required this.onAttendance,
    required this.onReport,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.all(M360Spacing.md),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [AppColors.primaryDark, AppColors.primary],
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: context.fg(AppColors.primary.withValues(alpha: 0.3)),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(
              children: [
                StudentAvatar(student: student, radius: 38),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        student.name,
                        style: AppTypography.titleLarge.copyWith(
                          color: AppColors.surface,
                        ),
                      ),
                      Text(
                        'بن ${isolateLatin(student.fatherName)}',
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.surface.withValues(alpha: 0.85),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _HeaderChip(
                            label:
                                'رول: ${isolateLatin(student.rollNo.isEmpty ? '—' : student.rollNo)}',
                          ),
                          _HeaderChip(label: student.className),
                          if (student.section.isNotEmpty)
                            _HeaderChip(
                              label: 'سیکشن ${isolateLatin(student.section)}',
                            ),
                          studentStatusBadge(student.isActive),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                _QuickAction(
                  icon: Icons.receipt,
                  label: 'فیس وصول کریں',
                  onTap: onFee,
                ),
                const SizedBox(width: 8),
                _QuickAction(
                  icon: Icons.edit,
                  label: 'ترمیم',
                  onTap: onEdit,
                ),
                const SizedBox(width: 8),
                _QuickAction(
                  icon: Icons.fact_check,
                  label: 'حاضری دیکھیں',
                  onTap: onAttendance,
                ),
                const SizedBox(width: 8),
                _QuickAction(
                  icon: Icons.bar_chart,
                  label: 'رپورٹ',
                  onTap: onReport,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderChip extends StatelessWidget {
  final String label;

  const _HeaderChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding:
          const EdgeInsets.symmetric(horizontal: 10, vertical: M360Spacing.xxs),
      decoration: BoxDecoration(
        color: AppColors.surface.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: AppTypography.labelSmall.copyWith(color: AppColors.surface),
      ),
    );
  }
}

class _QuickAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.surface.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: AppColors.surface.withValues(alpha: 0.35),
            ),
          ),
          child: Column(
            children: [
              // goldLight, not gold: this tile sits on the teal header
              // gradient (white 15% over teal), where gold `#C9A227` is
              // ~2.5:1 — below the 3:1 non-text bar. goldLight is 3.25:1.
              Icon(icon, color: AppColors.goldLight, size: 22),
              const SizedBox(height: 4),
              Text(
                label,
                style: AppTypography.labelNastaliq
                    .copyWith(fontSize: 15, color: AppColors.surface),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Tab 1: جائزہ — live summary from existing providers
// ─────────────────────────────────────────────────────────────

class _OverviewTab extends ConsumerWidget {
  final Student student;

  const _OverviewTab({required this.student});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      padding: const EdgeInsets.all(M360Spacing.md),
      children: [
        const M360SectionHeader(
          title: 'خلاصہ',
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 8),
        // One uniform grid (M360StatGrid): the old Row sized each card
        // to its own content. The grid gives both the same cell size.
        M360StatGrid(
          children: [
            _AttendanceStatCard(student: student),
            _FeeDueStatCard(studentId: student.id),
          ],
        ),
        const SizedBox(height: 12),
        _ExamAverageCard(studentId: student.id),
        const SizedBox(height: 20),
        const M360SectionHeader(
          title: 'اہم معلومات',
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 8),
        M360Card(
          child: Column(
            children: [
              InfoTile(
                icon: Icons.class_,
                label: 'جماعت',
                value: student.className,
              ),
              InfoTile(
                icon: Icons.layers,
                label: 'درجہ',
                value: student.darjaName.isEmpty ? '—' : student.darjaName,
              ),
              InfoTile(
                icon: Icons.group,
                label: 'سیکشن',
                value: student.section.isEmpty ? '—' : student.section,
              ),
              if (student.phone != null)
                InfoTile(
                  icon: Icons.phone,
                  label: 'والد کا فون',
                  value: student.phone!,
                ),
              if (student.dateOfAdmit != null)
                InfoTile(
                  icon: Icons.event,
                  label: 'داخلہ کی تاریخ',
                  value: student.dateOfAdmit!,
                ),
            ],
          ),
        ),
        // Phase 13b: direct WhatsApp to the guardian (free wa.me
        // route). Shown only with a usable number; the profile
        // itself is already permission-gated upstream.
        if (normalizeWhatsAppNumber(student.phone) != null) ...[
          const SizedBox(height: 12),
          M360SecondaryButton(
            label: 'والد کو WhatsApp پیغام',
            icon: Icons.chat,
            fullWidth: true,
            onPressed: () async {
              final number = normalizeWhatsAppNumber(student.phone)!;
              final ok = await ref.read(whatsAppLauncherProvider)(
                whatsAppUri(
                  number,
                  greetingMessage(
                    studentName: student.name,
                    madrasaName: madrasaNameForMessage(ref),
                  ),
                ),
              );
              if (!ok && context.mounted) {
                showM360SnackBar(context, 'WhatsApp نہیں کھل سکا',
                    isError: true);
              }
            },
          ),
        ],
        // Phase 15e: student QR for QR attendance (also printed on
        // the ID-card back).
        const SizedBox(height: 12),
        M360SecondaryButton(
          label: 'طالب علم QR کوڈ',
          icon: Icons.qr_code_2,
          fullWidth: true,
          onPressed: () => showDialog<void>(
            context: context,
            builder: (dialogContext) => M360Dialog(
              title: student.name,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    color: Colors.white,
                    padding: const EdgeInsets.all(12),
                    child: QrImageView(
                      data: StudentQr.encode(student.tenantId, student.id),
                      size: 200,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'حاضری کے وقت استاد اس کوڈ کو اسکین کرے گا۔ '
                    'یہی کوڈ شناختی کارڈ کی پشت پر بھی چھپتا ہے۔',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
              actions: [
                M360TertiaryButton(
                  label: 'بند کریں',
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AttendanceStatCard extends ConsumerWidget {
  final Student student;

  const _AttendanceStatCard({required this.student});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Phase 13c: saved rows only, collapsed across timings — an
    // unmarked day no longer reads as present via the roster default.
    final async = ref.watch(studentAttendanceHistoryProvider(student.id));
    final history = async.valueOrNull;
    if (history == null) {
      return M360StatCard(
        icon: Icons.fact_check,
        label: 'حاضری (۳۰ دن)',
        value: '…',
        valueColor: Theme.of(context).colorScheme.onSurfaceVariant,
      );
    }
    final present =
        history.values.where((s) => s == AttendanceStatus.present).length;
    final pct = history.isEmpty ? 0.0 : present / history.length * 100;
    return M360StatCard(
      icon: Icons.fact_check,
      label: 'حاضری (۳۰ دن)',
      value: '${pct.toStringAsFixed(0)}٪',
      valueColor: pct >= 75
          ? AppColors.success
          : (pct >= 50 ? AppColors.warning : AppColors.error),
    );
  }
}

class _FeeDueStatCard extends ConsumerWidget {
  final String studentId;

  const _FeeDueStatCard({required this.studentId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feesAsync = ref.watch(feesByStudentProvider(studentId));
    final fees = feesAsync.valueOrNull ?? const <Fee>[];
    final due =
        fees.fold<double>(0, (sum, f) => sum + (f.amountDue - f.amountPaid));
    return M360StatCard(
      icon: Icons.receipt_long,
      label: 'فیس بقایا',
      value: formatPK(due),
      valueColor: due > 0 ? AppColors.error : AppColors.success,
    );
  }
}

class _ExamAverageCard extends ConsumerWidget {
  final String studentId;

  const _ExamAverageCard({required this.studentId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final resultsAsync = ref.watch(allResultsProvider);
    final results = (resultsAsync.valueOrNull ?? const <StudentResult>[])
        .where((r) => r.studentId == studentId)
        .toList();
    if (results.isEmpty) {
      return M360StatCard(
        icon: Icons.school,
        label: 'امتحانی اوسط',
        value: '—',
        valueColor: Theme.of(context).colorScheme.onSurfaceVariant,
      );
    }
    final avg =
        results.fold<double>(0, (s, r) => s + r.percentage) / results.length;
    return M360StatCard(
      icon: Icons.school,
      label: 'امتحانی اوسط (${results.length} امتحان)',
      value: '${avg.toStringAsFixed(1)}٪',
      valueColor: avg >= 60 ? AppColors.success : AppColors.error,
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Tab 2: ذاتی معلومات
// ─────────────────────────────────────────────────────────────

class _PersonalInfoTab extends ConsumerWidget {
  final Student student;

  const _PersonalInfoTab({required this.student});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      padding: const EdgeInsets.all(M360Spacing.md),
      children: [
        M360SectionHeader(
          title: 'ذاتی معلومات',
          padding: EdgeInsets.zero,
          actionLabel: 'ترمیم',
          onAction: () => StudentDialogs.showEditStudent(context, ref, student),
        ),
        const SizedBox(height: 8),
        M360Card(
          child: Column(
            children: [
              InfoTile(
                icon: Icons.person,
                label: 'نام',
                value: student.name,
              ),
              InfoTile(
                icon: Icons.family_restroom,
                label: 'والد کا نام',
                value: student.fatherName,
              ),
              InfoTile(
                icon: Icons.format_list_numbered,
                label: 'رول نمبر',
                value: student.rollNo.isEmpty ? '—' : student.rollNo,
              ),
              InfoTile(
                icon: Icons.class_,
                label: 'جماعت',
                value: student.className,
              ),
              InfoTile(
                icon: Icons.layers,
                label: 'درجہ',
                value: student.darjaName.isEmpty ? '—' : student.darjaName,
              ),
              InfoTile(
                icon: Icons.group,
                label: 'سیکشن',
                value: student.section.isEmpty ? '—' : student.section,
              ),
              if (student.phone != null)
                InfoTile(
                  icon: Icons.phone,
                  label: 'فون نمبر',
                  value: student.phone!,
                ),
              if (student.whatsappNo != null)
                InfoTile(
                  icon: Icons.chat_outlined,
                  label: 'واٹس ایپ نمبر',
                  value: student.whatsappNo!,
                ),
              if (student.bFormNo != null)
                InfoTile(
                  icon: Icons.badge_outlined,
                  label: 'ب فارم نمبر',
                  value: student.bFormNo!,
                ),
              if (student.motherName != null)
                InfoTile(
                  icon: Icons.person_outline,
                  label: 'والدہ کا نام',
                  value: student.motherName!,
                ),
              if (student.guardianName != null)
                InfoTile(
                  icon: Icons.family_restroom_outlined,
                  label: 'سرپرست',
                  value: student.guardianRelation == null
                      ? student.guardianName!
                      : '${student.guardianName} (${student.guardianRelation})',
                ),
              if (student.effectivePresentAddress != null)
                InfoTile(
                  icon: Icons.location_on,
                  label: 'موجودہ پتہ',
                  value: student.effectivePresentAddress!,
                ),
              if (student.permanentAddress != null)
                InfoTile(
                  icon: Icons.home_outlined,
                  label: 'مستقل پتہ',
                  value: student.permanentAddress!,
                ),
              if (student.previousInstitution != null ||
                  student.previousEducation != null)
                InfoTile(
                  icon: Icons.menu_book_outlined,
                  label: 'سابقہ تعلیم',
                  value: [
                    student.previousEducation,
                    student.previousInstitution,
                  ].whereType<String>().join(' — '),
                ),
              if (student.familyNo != null)
                InfoTile(
                  icon: Icons.group_outlined,
                  label: 'خاندان نمبر',
                  value: student.familyNo!,
                ),
              if (student.dateOfBirth != null)
                InfoTile(
                  icon: Icons.cake,
                  label: 'تاریخ پیدائش',
                  value: student.dateOfBirth!,
                ),
              if (student.dateOfAdmit != null)
                InfoTile(
                  icon: Icons.event,
                  label: 'داخلہ کی تاریخ',
                  value: student.dateOfAdmit!,
                ),
              InfoTile(
                icon: Icons.toggle_on,
                label: 'حالت',
                value: student.statusLabel,
              ),
            ],
          ),
        ),
        // Custom fields (14g): active fields with recorded values.
        CustomValuesRows(
          entity: CustomFieldEntity.student,
          values: student.customValues,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Tab 3: حاضری — last 30 days from classAttendanceProvider
// ─────────────────────────────────────────────────────────────

class _AttendanceTab extends ConsumerWidget {
  final Student student;

  const _AttendanceTab({required this.student});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Phase 13c: one collapsed status per day across timings, saved
    // rows only (see studentAttendanceHistoryProvider).
    final async = ref.watch(studentAttendanceHistoryProvider(student.id));
    final history = async.valueOrNull ?? const <String, AttendanceStatus>{};
    final pending = async.isLoading ? 1 : 0;
    int present = 0, absent = 0, leave = 0, late = 0;
    final dayRecords = <_DayRecord>[];
    final dates = history.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final dateStr in dates) {
      final status = history[dateStr]!;
      switch (status) {
        case AttendanceStatus.present:
          present++;
          break;
        case AttendanceStatus.absent:
          absent++;
          break;
        case AttendanceStatus.leave:
          leave++;
          break;
        case AttendanceStatus.late:
          late++;
          break;
      }
      dayRecords.add(_DayRecord(
          date: DateTime.tryParse(dateStr) ?? DateTime.now(), status: status));
    }

    return ListView(
      padding: const EdgeInsets.all(M360Spacing.md),
      children: [
        const M360SectionHeader(
          title: 'حاضری کا خلاصہ',
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
                child: _CountChip(
                    label: 'حاضر', count: present, color: AppColors.success)),
            const SizedBox(width: 8),
            Expanded(
                child: _CountChip(
                    label: 'غیر حاضر', count: absent, color: AppColors.error)),
            const SizedBox(width: 8),
            Expanded(
                child: _CountChip(
                    label: 'چھٹی', count: leave, color: AppColors.leave)),
            const SizedBox(width: 8),
            Expanded(
                child: _CountChip(
                    label: 'تاخیر', count: late, color: AppColors.late)),
          ],
        ),
        const SizedBox(height: 20),
        const M360SectionHeader(
          title: 'پچھلے ۳۰ دن',
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 8),
        if (pending > 0) const LinearProgressIndicator(),
        if (dayRecords.isEmpty && pending == 0)
          const M360EmptyState(
            icon: Icons.fact_check_outlined,
            title: 'حاضری کا ریکارڈ نہیں ملا',
            description: 'پچھلے ۳۰ دنوں میں کوئی حاضری درج نہیں',
          )
        else
          ...dayRecords.map((d) => M360Card(
                margin: const EdgeInsets.only(bottom: M360Spacing.xs),
                padding: const EdgeInsets.symmetric(
                    horizontal: M360Spacing.md, vertical: 10),
                child: Row(
                  children: [
                    Icon(Icons.calendar_today,
                        size: 18,
                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '${d.date.day} ${DateUtils.formatMonthName(d.date)} ${d.date.year}',
                        style: AppTypography.bodyMedium,
                      ),
                    ),
                    attendanceBadge(d.status, compact: true),
                  ],
                ),
              )),
      ],
    );
  }
}

class _DayRecord {
  final DateTime date;
  final AttendanceStatus status;

  _DayRecord({required this.date, required this.status});
}

class _CountChip extends StatelessWidget {
  final String label;
  final int count;
  final Color color;

  const _CountChip({
    required this.label,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final fg = context.fg(color);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: M360Spacing.sm),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text('$count', style: AppTypography.titleMedium.copyWith(color: fg)),
          Text(label,
              style: AppTypography.labelNastaliq
                  .copyWith(fontSize: 15, color: fg)),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Tab 4: فیس — feesByStudentProvider
// ─────────────────────────────────────────────────────────────

class _FeesTab extends ConsumerWidget {
  final Student student;

  const _FeesTab({required this.student});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feesAsync = ref.watch(feesByStudentProvider(student.id));

    return feesAsync.when(
      loading: () => const M360LoadingState(),
      error: (_, __) => M360ErrorState(
        message: 'فیس لوڈ کرنے میں خطا',
        onRetry: () => ref.invalidate(feesByStudentProvider(student.id)),
      ),
      data: (fees) {
        final sorted = List<Fee>.from(fees)
          ..sort((a, b) => b.month.compareTo(a.month));
        final totalDue = fees.fold<double>(0, (s, f) => s + f.amountDue);
        final totalPaid = fees.fold<double>(0, (s, f) => s + f.amountPaid);
        final balance = totalDue - totalPaid;

        return ListView(
          padding: const EdgeInsets.all(M360Spacing.md),
          children: [
            M360SectionHeader(
              title: 'فیس کی صورتحال',
              padding: EdgeInsets.zero,
              actionLabel: 'فیس وصول کریں',
              onAction: () =>
                  StudentDialogs.showFeeCollection(context, ref, student),
            ),
            const SizedBox(height: 8),
            // One uniform grid (M360StatGrid): the old Row sized each
            // card to its own content. The grid gives all three the same
            // cell size and centres a lone last card.
            M360StatGrid(
              children: [
                M360StatCard(
                    icon: Icons.payments,
                    label: 'کل واجب',
                    value: formatPK(totalDue),
                    valueColor: context.fg(AppColors.info)),
                M360StatCard(
                    icon: Icons.check_circle,
                    label: 'کل ادا',
                    value: formatPK(totalPaid),
                    valueColor: context.fg(AppColors.success)),
                M360StatCard(
                    icon: Icons.warning,
                    label: 'بقایا',
                    value: formatPK(balance),
                    valueColor: balance > 0
                        ? AppColors.error
                        : Theme.of(context).colorScheme.onSurfaceVariant),
              ],
            ),
            const SizedBox(height: 20),
            const M360SectionHeader(
              title: 'ماہانہ ریکارڈ',
              padding: EdgeInsets.zero,
            ),
            const SizedBox(height: 8),
            if (sorted.isEmpty)
              const M360EmptyState(
                icon: Icons.receipt_outlined,
                title: 'فیس کا کوئی ریکارڈ نہیں',
                description: 'ابھی تک کوئی فیس درج نہیں کی گئی',
              )
            else
              ...sorted.map((f) => M360Card(
                    margin: const EdgeInsets.only(bottom: M360Spacing.xs),
                    padding: const EdgeInsets.symmetric(
                        horizontal: M360Spacing.md, vertical: M360Spacing.sm),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _feeMonthLabel(f.month),
                                style: AppTypography.labelNastaliq
                                    .copyWith(fontSize: 16),
                              ),
                              Text(
                                '${formatPK(f.amountPaid)} / ${formatPK(f.amountDue)}',
                                style: AppTypography.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        feeBadge(f.status, compact: true),
                      ],
                    ),
                  )),
          ],
        );
      },
    );
  }

  static String _feeMonthLabel(String yearMonth) {
    final parts = yearMonth.split('-');
    if (parts.length != 2) return yearMonth;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (y == null || m == null || m < 1 || m > 12) return yearMonth;
    return '${DateUtils.formatMonthName(DateTime(y, m))} $y';
  }
}

// ─────────────────────────────────────────────────────────────
// Tab 5: امتحانات — allResultsProvider filtered by student
// ─────────────────────────────────────────────────────────────

class _ExamsTab extends ConsumerWidget {
  final Student student;

  const _ExamsTab({required this.student});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final resultsAsync = ref.watch(allResultsProvider);

    return resultsAsync.when(
      loading: () => const M360LoadingState(),
      error: (_, __) => M360ErrorState(
        message: 'نتائج لوڈ کرنے میں خطا',
        onRetry: () => ref.invalidate(allResultsProvider),
      ),
      data: (all) {
        final mine = all.where((r) => r.studentId == student.id).toList();
        if (mine.isEmpty) {
          return const M360EmptyState(
            icon: Icons.school_outlined,
            title: 'کوئی امتحانی نتیجہ نہیں',
            description: 'اس طالب علم کا ابھی کوئی نتیجہ درج نہیں',
          );
        }
        return ListView(
          padding: const EdgeInsets.all(M360Spacing.md),
          children: [
            const M360SectionHeader(
              title: 'امتحانی نتائج',
              padding: EdgeInsets.zero,
            ),
            const SizedBox(height: 8),
            ...mine.map((r) => _ExamCard(result: r)),
          ],
        );
      },
    );
  }
}

class _ExamCard extends StatelessWidget {
  final StudentResult result;

  const _ExamCard({required this.result});

  @override
  Widget build(BuildContext context) {
    final pct = result.percentage;
    final color = pct >= 60 ? AppColors.success : AppColors.error;
    return M360Card(
      margin: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(
          result.examName,
          style: AppTypography.titleSmall.copyWith(fontSize: 15),
        ),
        subtitle: Text(
          '${isolateLatin('${result.totalObtained.toStringAsFixed(0)} / ${result.totalMarks.toStringAsFixed(0)}')} • گریڈ: ${isolateLatin(result.grade)}',
          style: AppTypography.bodySmall,
        ),
        trailing: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: M360Spacing.sm,
            vertical: 6,
          ),
          decoration: BoxDecoration(
            color: context.fg(color).withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '${pct.toStringAsFixed(1)}٪',
            style: AppTypography.labelNastaliq.copyWith(
              fontSize: 15,
              color: context.fg(color),
            ),
          ),
        ),
        children: result.subjects
            .map(
              (s) => ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(s.subject, style: AppTypography.bodyMedium),
                trailing: Text(
                  '${s.marksObtained.toStringAsFixed(0)}/${s.totalMarks.toStringAsFixed(0)} • ${s.grade}',
                  style: AppTypography.bodySmall,
                ),
              ),
            )
            .toList(),
      ),
    );
  }
}

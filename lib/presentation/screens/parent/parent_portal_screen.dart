import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/design/m360.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/date_utils.dart' as du;
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/money_format.dart';
import '../../../data/models/announcement.dart';
import '../../../data/models/attendance_status.dart';
import '../../../data/models/daily_records.dart';
import '../../../data/models/fee.dart';
import '../../../data/models/homework.dart';
import '../../../data/models/finance.dart';
import '../../../data/models/result.dart';
import '../../../data/models/student.dart';
import '../../../data/models/timetable.dart';
import '../../../providers/academic_calendar_provider.dart';
import '../../../providers/hostel_provider.dart';
import '../../../providers/library_provider.dart';
import '../../../providers/masjid_provider.dart';
import '../../../providers/transport_provider.dart';
import '../../../data/models/masjid.dart' show PrayerX, prayerTimeLabel;
import '../../../providers/parent_portal_provider.dart';
import '../../shell/shell_page_body.dart';
import '../../viewmodels/finance/financial_views.dart' show monthLabelUrdu;
import '../../widgets/common/app_widgets.dart';
import '../finance/installments_section.dart';

part 'parent_portal_fees_results.dart';
part 'parent_portal_daily.dart';

/// والدین پورٹل — میرے بچے
/// Parent portal home (Phase 14a): the guardian's linked children
/// (student_guardians + tenant scope, RLS-enforced server-side by
/// migration 069) and tenant announcements for parents. Tapping a
/// child opens [ParentChildScreen] with attendance / fees / results /
/// hifz-namaz sections. Announcements live here, not inside a child,
/// because they are tenant-wide, not child-specific.
/// Inline error + retry for one portal section (deep audit UI-Low:
/// errors told parents to retry but gave them no way to).
class _SectionError extends StatelessWidget {
  const _SectionError({required this.onRetry, this.message});

  final VoidCallback onRetry;
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: context.fg(AppColors.error)),
          const SizedBox(width: 8),
          Expanded(child: Text(message ?? 'معلومات لوڈ نہیں ہو سکیں۔')),
          M360TertiaryButton(
            label: 'دوبارہ کوشش کریں',
            icon: Icons.refresh,
            onPressed: onRetry,
          ),
        ],
      ),
    );
  }
}

class ParentPortalScreen extends ConsumerWidget {
  const ParentPortalScreen({super.key});

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(parentChildIdsProvider);
    ref.invalidate(parentChildrenProvider);
    ref.invalidate(parentAnnouncementsProvider);
    ref.invalidate(parentFeesProvider);
    ref.invalidate(parentPaymentsProvider);
    ref.invalidate(parentResultsProvider);
    ref.invalidate(parentPublishedExamsProvider);
    ref.invalidate(parentHifzProgressProvider);
    ref.invalidate(parentHifzRecentProvider);
    ref.invalidate(parentNamazRecentProvider);
    ref.invalidate(parentTarbiyatRecentProvider);
    ref.invalidate(parentHomeworkProvider);
    ref.invalidate(parentTimetableProvider);
    ref.invalidate(parentHostelProvider);
    ref.invalidate(parentBooksProvider);
    ref.invalidate(parentTransportProvider);
    ref.invalidate(prayerTimesProvider);
    try {
      await ref.read(parentChildrenProvider.future);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final childrenAsync = ref.watch(parentChildrenProvider);
    final announcementsAsync = ref.watch(parentAnnouncementsProvider);

    return ShellPageBody(
      child: RefreshIndicator(
        onRefresh: () => _refresh(ref),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text('میرے بچے', style: AppTypography.titleLarge),
            ),
            childrenAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (_, __) => _SectionError(
                message: 'بچوں کی معلومات لوڈ نہیں ہو سکیں۔ '
                    'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
                onRetry: () {
                  ref.invalidate(parentChildIdsProvider);
                  ref.invalidate(parentChildrenProvider);
                },
              ),
              data: (children) {
                if (children.isEmpty) {
                  return const EmptyState(
                    icon: Icons.family_restroom_outlined,
                    title: 'کوئی بچہ منسلک نہیں',
                    subtitle: 'ابھی کوئی طالب علم آپ کے اکاؤنٹ سے منسلک '
                        'نہیں ہے۔ منسلک کرنے کے لیے مدرسے کی انتظامیہ '
                        'سے رابطہ کریں۔',
                  );
                }
                return Column(
                  children: [
                    for (final child in children) _ChildCard(child: child),
                  ],
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
              child: Text('اعلانات', style: AppTypography.titleLarge),
            ),
            announcementsAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (_, __) => _SectionError(
                message: 'اعلانات لوڈ نہیں ہو سکے۔',
                onRetry: () => ref.invalidate(parentAnnouncementsProvider),
              ),
              data: (announcements) {
                if (announcements.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text('ابھی کوئی اعلان نہیں ہے۔'),
                  );
                }
                return Column(
                  children: [
                    for (final a in announcements.take(20))
                      _AnnouncementCard(announcement: a),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ChildCard extends StatelessWidget {
  const _ChildCard({required this.child});

  final Student child;

  @override
  Widget build(BuildContext context) {
    final meta = joinMeta([
      if (child.darjaName.isNotEmpty) child.darjaName,
      if (child.className.isNotEmpty) child.className,
      if (child.rollNo.isNotEmpty) 'رول نمبر ${child.rollNo}',
      if (!child.isActive) child.statusLabel,
    ]);
    return AppCard(
      semanticLabel: meta.isEmpty ? child.name : '${child.name}، $meta',
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ParentChildScreen(childId: child.id),
        ),
      ),
      child: Row(
        children: [
          _ChildAvatar(child: child),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(child.name, style: AppTypography.titleMedium),
                if (meta.isNotEmpty)
                  Text(
                    meta,
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_left,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

class _ChildAvatar extends StatelessWidget {
  const _ChildAvatar({required this.child, this.radius = 26});

  final Student child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final photo = child.photoUrl;
    final hasPhoto = photo != null && photo.isNotEmpty;
    return CircleAvatar(
      radius: radius,
      backgroundColor: context.fg(AppColors.primary).withValues(alpha: 0.12),
      // Cached like every other avatar (PERF-Low: raw NetworkImage
      // re-downloaded the photo on every portal visit).
      backgroundImage: hasPhoto ? CachedNetworkImageProvider(photo) : null,
      onBackgroundImageError: hasPhoto ? (_, __) {} : null,
      child: hasPhoto
          ? null
          : Text(
              child.name.isEmpty ? '؟' : child.name.characters.first,
              style: AppTypography.titleMedium.copyWith(
                color: context.fg(AppColors.primary),
              ),
            ),
    );
  }
}

class _AnnouncementCard extends StatelessWidget {
  const _AnnouncementCard({required this.announcement});

  final Announcement announcement;

  @override
  Widget build(BuildContext context) {
    final date = announcement.createdAt;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.campaign_outlined,
                  color: context.fg(AppColors.primary), size: 20),
              const SizedBox(width: 8),
              Expanded(
                child:
                    Text(announcement.title, style: AppTypography.titleSmall),
              ),
              if (announcement.isPinned)
                Icon(Icons.push_pin_outlined,
                    size: 18, color: context.fg(AppColors.warning)),
            ],
          ),
          if (announcement.body.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(announcement.body, style: AppTypography.bodyMedium),
          ],
          if (date != null) ...[
            const SizedBox(height: 6),
            Text(
              du.DateUtils.formatDateUrdu(date),
              style: AppTypography.labelSmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// ایک بچے کی تفصیل — حاضری، فیس، نتیجہ، حفظ و نماز
/// One linked child's detail. The child id is re-checked against the
/// guardian link before anything renders: an unlinked id (deep link,
/// stale route, tampering) shows an honest refusal and no data is
/// queried for it. RLS (069) enforces the same boundary server-side.
class ParentChildScreen extends ConsumerWidget {
  const ParentChildScreen({super.key, required this.childId});

  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final childIdsAsync = ref.watch(parentChildIdsProvider);
    final childrenAsync = ref.watch(parentChildrenProvider);

    return ShellPageBody(
      child: childIdsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => EmptyState(
          icon: Icons.error_outline,
          title: 'معلومات لوڈ نہیں ہو سکیں',
          subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
          buttonText: 'دوبارہ کوشش کریں',
          onButtonPressed: () {
            ref.invalidate(parentChildIdsProvider);
            ref.invalidate(parentChildrenProvider);
          },
        ),
        data: (childIds) {
          if (!isLinkedChild(childIds, childId)) {
            return const EmptyState(
              icon: Icons.lock_outline,
              title: 'یہ طالب علم منسلک نہیں',
              subtitle: 'یہ طالب علم آپ کے اکاؤنٹ سے منسلک نہیں ہے، '
                  'اس لیے اس کی معلومات نہیں دکھائی جا سکتیں۔',
            );
          }
          final children = childrenAsync.valueOrNull ?? const <Student>[];
          Student? child;
          for (final c in children) {
            if (c.id == childId) child = c;
          }
          if (child == null) {
            return childrenAsync.isLoading
                ? const Center(child: CircularProgressIndicator())
                : const EmptyState(
                    icon: Icons.person_off_outlined,
                    title: 'طالب علم نہیں ملا',
                    subtitle: 'اس طالب علم کا ریکارڈ دستیاب نہیں ہے۔',
                  );
          }
          return _ChildDetail(child: child);
        },
      ),
    );
  }
}

class _ChildDetail extends StatelessWidget {
  const _ChildDetail({required this.child});

  final Student child;

  @override
  Widget build(BuildContext context) {
    final meta = joinMeta([
      if (child.darjaName.isNotEmpty) child.darjaName,
      if (child.className.isNotEmpty) child.className,
      if (child.rollNo.isNotEmpty) 'رول نمبر ${child.rollNo}',
      if (!child.isActive) child.statusLabel,
    ]);
    return DefaultTabController(
      length: 7,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                _ChildAvatar(child: child, radius: 30),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(child.name, style: AppTypography.titleLarge),
                      if (meta.isNotEmpty)
                        Text(
                          meta,
                          style: AppTypography.bodySmall.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [
              Tab(text: 'حاضری'),
              Tab(text: 'فیس'),
              Tab(text: 'نتیجہ'),
              Tab(text: 'حفظ و نماز'),
              Tab(text: 'گھر کا کام'),
              Tab(text: 'نظام الاوقات'),
              Tab(text: 'دارالاقامہ، کتب و نقل'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _AttendanceTab(childId: child.id),
                _FeesTab(childId: child.id),
                _ResultsTab(childId: child.id),
                _DailyRecordsTab(childId: child.id),
                _HomeworkTab(childId: child.id, classId: child.classId),
                _TimetableTab(childId: child.id, classId: child.classId),
                _HostelBooksTab(childId: child.id),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// حاضری
// ─────────────────────────────────────────────

class _AttendanceTab extends ConsumerWidget {
  const _AttendanceTab({required this.childId});

  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final attendanceAsync = ref.watch(
      parentAttendanceProvider(
        ParentAttendanceArgs(studentId: childId, days: 60),
      ),
    );
    final calendar = ref.watch(academicCalendarProvider).valueOrNull;
    final timingNames = <String, String>{
      if (calendar != null)
        for (final t in calendar.timings)
          if (t.id != null) t.id!: t.nameUrdu,
    };
    final showTiming = calendar?.hasMultipleTimings ?? false;

    return attendanceAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => EmptyState(
        icon: Icons.error_outline,
        title: 'حاضری لوڈ نہیں ہو سکی',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () => ref.invalidate(parentAttendanceProvider(
          ParentAttendanceArgs(studentId: childId, days: 60),
        )),
      ),
      data: (records) {
        if (records.isEmpty) {
          return const EmptyState(
            icon: Icons.fact_check_outlined,
            title: 'حاضری کا ریکارڈ نہیں',
            subtitle: 'ابھی اس طالب علم کی حاضری درج نہیں ہوئی۔',
          );
        }
        final now = DateTime.now();
        final yearMonth = '${now.year}-${now.month.toString().padLeft(2, '0')}';
        final summary = attendanceMonthSummary(records, yearMonth);
        final days = groupAttendanceByDay(records);
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'اس مہینے کی حاضری (${monthLabelUrdu(yearMonth)})',
                    style: AppTypography.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _CountChip(
                          label: 'حاضر',
                          count: summary.present,
                          color: AppColors.success),
                      _CountChip(
                          label: 'تاخیر',
                          count: summary.late,
                          color: AppColors.info),
                      _CountChip(
                          label: 'غیر حاضر',
                          count: summary.absent,
                          color: AppColors.error),
                      _CountChip(
                          label: 'چھٹی',
                          count: summary.leave,
                          color: AppColors.warning),
                    ],
                  ),
                ],
              ),
            ),
            for (final day in days)
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _urduDate(day.date),
                            style: AppTypography.titleSmall,
                          ),
                        ),
                        _StatusChip(status: day.dayStatus),
                      ],
                    ),
                    if (showTiming || day.records.length > 1) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final r in day.records)
                            _TimingStatusChip(
                              timingName: timingNames[r.timingId] ??
                                  (r.timingId == null ? 'روزانہ' : 'حاضری'),
                              status: r.status,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

String _urduDate(String isoDate) {
  final parsed = DateTime.tryParse(isoDate);
  return parsed == null ? isoDate : du.DateUtils.formatDateUrdu(parsed);
}

Color _statusColor(AttendanceStatus status) => switch (status) {
      AttendanceStatus.present => AppColors.success,
      AttendanceStatus.absent => AppColors.error,
      AttendanceStatus.leave => AppColors.warning,
      AttendanceStatus.late => AppColors.info,
    };

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final AttendanceStatus status;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        status.urduLabel,
        style: AppTypography.labelMedium.copyWith(color: context.fg(color)),
      ),
    );
  }
}

class _TimingStatusChip extends StatelessWidget {
  const _TimingStatusChip({required this.timingName, required this.status});

  final String timingName;
  final AttendanceStatus status;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        '$timingName: ${status.urduLabel}',
        style: AppTypography.labelMedium.copyWith(color: context.fg(color)),
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({
    required this.label,
    required this.count,
    required this.color,
  });

  final String label;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        '$label: $count دن',
        style: AppTypography.labelMedium.copyWith(color: context.fg(color)),
      ),
    );
  }
}

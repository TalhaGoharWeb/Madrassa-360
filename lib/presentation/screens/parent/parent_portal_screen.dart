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

// ─────────────────────────────────────────────
// فیس
// ─────────────────────────────────────────────

class _FeesTab extends ConsumerWidget {
  const _FeesTab({required this.childId});

  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final childIds =
        ref.watch(parentChildIdsProvider).valueOrNull ?? const <String>[];
    final feesAsync = ref.watch(parentFeesProvider);
    final paymentsAsync = ref.watch(parentPaymentsProvider);

    if (paymentsAsync.hasError && !feesAsync.hasError) {
      return EmptyState(
        icon: Icons.error_outline,
        title: 'ادائیگیاں لوڈ نہیں ہو سکیں',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () => ref.invalidate(parentPaymentsProvider),
      );
    }
    return feesAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => EmptyState(
        icon: Icons.error_outline,
        title: 'فیس لوڈ نہیں ہو سکی',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () {
          ref.invalidate(parentFeesProvider);
          ref.invalidate(parentPaymentsProvider);
        },
      ),
      data: (allFees) {
        final fees =
            scopeToLinkedChild(allFees, childIds, childId, (f) => f.studentId);
        final payments = scopeToLinkedChild(
          paymentsAsync.valueOrNull ?? const <Payment>[],
          childIds,
          childId,
          (p) => p.studentId,
        );
        if (fees.isEmpty && payments.isEmpty) {
          return const EmptyState(
            icon: Icons.receipt_long_outlined,
            title: 'فیس کا ریکارڈ نہیں',
            subtitle: 'ابھی اس طالب علم کی فیس کا کوئی ریکارڈ نہیں ہے۔',
          );
        }
        final totalDue = fees.fold<double>(0, (s, f) => s + f.amountDue);
        final totalPaid = fees.fold<double>(0, (s, f) => s + f.amountPaid);
        final remaining = totalDue - totalPaid;
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            AppCard(
              child: Row(
                children: [
                  Expanded(child: _FeeStat('کل فیس', formatPK(totalDue))),
                  Expanded(child: _FeeStat('ادا شدہ', formatPK(totalPaid))),
                  Expanded(
                    child: _FeeStat(
                      'باقی',
                      formatPK(remaining),
                      color: remaining > 0 ? AppColors.error : null,
                    ),
                  ),
                ],
              ),
            ),
            if (fees.isNotEmpty) ...[
              _SectionTitle('ماہانہ فیس'),
              for (final fee in fees) _FeeRow(fee: fee),
            ],
            if (payments.isNotEmpty) ...[
              _SectionTitle('ادائیگیاں'),
              for (final payment in payments) _PaymentRow(payment: payment),
            ],
            // Phase 15c: installment schedule (read-only for parents;
            // RLS guardian clause scopes it to this child).
            AppCard(
              child: InstallmentsSection(
                studentId: childId,
                studentName: '',
                outstandingRupees: remaining,
                totalPaidRupees: totalPaid,
                canCollect: false,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FeeStat extends StatelessWidget {
  const _FeeStat(this.label, this.value, {this.color});

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: AppTypography.titleMedium.copyWith(
            color: color == null ? null : context.fg(color!),
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          label,
          style: AppTypography.labelSmall.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _FeeRow extends StatelessWidget {
  const _FeeRow({required this.fee});

  final Fee fee;

  @override
  Widget build(BuildContext context) {
    final paid = fee.status == FeeStatus.paid;
    final color = paid ? AppColors.success : AppColors.warning;
    return AppCard(
      child: Row(
        children: [
          Icon(
            paid ? Icons.check_circle_outline : Icons.pending_outlined,
            color: context.fg(color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(monthLabelUrdu(fee.month),
                    style: AppTypography.titleSmall),
                Text(
                  joinMeta([
                    'واجب الادا: ${formatPK(fee.amountDue)}',
                    'ادا شدہ: ${formatPK(fee.amountPaid)}',
                    if (fee.remaining > 0) 'باقی: ${formatPK(fee.remaining)}',
                  ]),
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              fee.status.urduLabel,
              style:
                  AppTypography.labelMedium.copyWith(color: context.fg(color)),
            ),
          ),
        ],
      ),
    );
  }
}

class _PaymentRow extends StatelessWidget {
  const _PaymentRow({required this.payment});

  final Payment payment;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Row(
        children: [
          Icon(Icons.receipt_outlined, color: context.fg(AppColors.success)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(formatPK(payment.amount / 100),
                    style: AppTypography.titleSmall),
                Text(
                  joinMeta([
                    du.DateUtils.formatDateUrdu(payment.paymentDate),
                    payment.method.urduLabel,
                    if (payment.receiptNumber != null &&
                        payment.receiptNumber!.isNotEmpty)
                      'رسید: ${payment.receiptNumber}',
                  ]),
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// نتیجہ
// ─────────────────────────────────────────────

class _ResultsTab extends ConsumerWidget {
  const _ResultsTab({required this.childId});

  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final childIds =
        ref.watch(parentChildIdsProvider).valueOrNull ?? const <String>[];
    final resultsAsync = ref.watch(parentResultsProvider);
    final examsAsync = ref.watch(parentPublishedExamsProvider);

    if (resultsAsync.isLoading || examsAsync.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (resultsAsync.hasError || examsAsync.hasError) {
      return EmptyState(
        icon: Icons.error_outline,
        title: 'نتیجہ لوڈ نہیں ہو سکا',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () {
          ref.invalidate(parentResultsProvider);
          ref.invalidate(parentPublishedExamsProvider);
        },
      );
    }
    final results = scopeToLinkedChild<SubjectResult>(
      resultsAsync.valueOrNull ?? const <SubjectResult>[],
      childIds,
      childId,
      (r) => r.studentId,
    );
    final grouped = groupResultsByPublishedExam(
      results,
      examsAsync.valueOrNull ?? const <Exam>[],
    );
    if (grouped.isEmpty) {
      return const EmptyState(
        icon: Icons.grade_outlined,
        title: 'کوئی نتیجہ شائع نہیں ہوا',
        subtitle: 'جب مدرسہ امتحان کا نتیجہ شائع کرے گا تو یہاں '
            'نظر آئے گا۔',
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        for (final result in grouped)
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(result.exam.name,
                          style: AppTypography.titleMedium),
                    ),
                    Text(
                      '${result.percentage.toStringAsFixed(0)}٪',
                      style: AppTypography.titleMedium.copyWith(
                        color: context.fg(AppColors.primary),
                      ),
                    ),
                  ],
                ),
                Text(
                  joinMeta([
                    _urduDate(result.exam.examDate),
                    'کل: ${result.totalObtained.toStringAsFixed(0)} / '
                        '${result.totalMarks.toStringAsFixed(0)}',
                  ]),
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                for (final subject in result.subjects)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(subject.subject,
                              style: AppTypography.bodyMedium),
                        ),
                        Text(
                          '${subject.marksObtained.toStringAsFixed(0)} / '
                          '${subject.totalMarks.toStringAsFixed(0)}',
                          style: AppTypography.bodyMedium,
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 44,
                          child: Text(
                            subject.grade,
                            textAlign: TextAlign.end,
                            style: AppTypography.bodyMedium.copyWith(
                              color: context.fg(AppColors.primary),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

// ─────────────────────────────────────────────
// حفظ و نماز
// ─────────────────────────────────────────────

class _DailyRecordsTab extends ConsumerWidget {
  const _DailyRecordsTab({required this.childId});

  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final childIds =
        ref.watch(parentChildIdsProvider).valueOrNull ?? const <String>[];
    // A failed load must not masquerade as no-record (valueOrNull
    // fake-empty, UI medium remainder).
    final progressAsync = ref.watch(parentHifzProgressProvider);
    final hifzAsync = ref.watch(parentHifzRecentProvider);
    final namazAsync = ref.watch(parentNamazRecentProvider);
    final tarbiyatAsync = ref.watch(parentTarbiyatRecentProvider);
    if (progressAsync.hasError &&
        hifzAsync.hasError &&
        namazAsync.hasError &&
        tarbiyatAsync.hasError) {
      return EmptyState(
        icon: Icons.error_outline,
        title: 'حفظ و نماز لوڈ نہیں ہو سکے',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () {
          ref.invalidate(parentHifzProgressProvider);
          ref.invalidate(parentHifzRecentProvider);
          ref.invalidate(parentNamazRecentProvider);
          ref.invalidate(parentTarbiyatRecentProvider);
        },
      );
    }
    final progress = progressAsync.valueOrNull ?? const {};
    final hifz = scopeToLinkedChild<HifzDailyRecord>(
      hifzAsync.valueOrNull ?? const <HifzDailyRecord>[],
      childIds,
      childId,
      (r) => r.studentId,
    );
    final namaz = scopeToLinkedChild<NamazDailyRecord>(
      namazAsync.valueOrNull ?? const <NamazDailyRecord>[],
      childIds,
      childId,
      (r) => r.studentId,
    );
    final tarbiyat = scopeToLinkedChild<TarbiyatDailyRecord>(
      tarbiyatAsync.valueOrNull ?? const <TarbiyatDailyRecord>[],
      childIds,
      childId,
      (r) => r.studentId,
    );
    final childProgress =
        isLinkedChild(childIds, childId) ? progress[childId] : null;

    if (childProgress == null &&
        hifz.isEmpty &&
        namaz.isEmpty &&
        tarbiyat.isEmpty) {
      return const EmptyState(
        icon: Icons.menu_book_outlined,
        title: 'حفظ و نماز کا ریکارڈ نہیں',
        subtitle: 'ابھی اس طالب علم کا حفظ، نماز یا تربیت کا ریکارڈ '
            'درج نہیں ہوا۔',
      );
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (childProgress != null) ...[
          _SectionTitle('حفظ کی پیش رفت'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  joinMeta([
                    'شعبہ: ${childProgress.track.labelUr}',
                    'مکمل پارے: ${childProgress.completedParas} از 30',
                    if (childProgress.currentPara != null)
                      'جاری پارہ: ${childProgress.currentPara}',
                  ]),
                  style: AppTypography.bodyMedium,
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: (childProgress.completedParas / 30).clamp(0, 1),
                    minHeight: 10,
                    color: context.fg(AppColors.primary),
                    backgroundColor:
                        context.fg(AppColors.primary).withValues(alpha: 0.12),
                  ),
                ),
                if (childProgress.targetDate != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'ہدف کی تاریخ: '
                    '${du.DateUtils.formatDateUrdu(childProgress.targetDate!)}',
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (hifz.isNotEmpty) ...[
          _SectionTitle('حفظ کے روزانہ ریکارڈ'),
          for (final record in hifz.take(14)) _HifzRow(record: record),
        ],
        if (namaz.isNotEmpty) ...[
          _SectionTitle('نماز کا ریکارڈ'),
          for (final record in namaz.take(14)) _NamazRow(record: record),
        ],
        if (tarbiyat.isNotEmpty) ...[
          _SectionTitle('تربیت'),
          for (final record in tarbiyat.take(14)) _TarbiyatRow(record: record),
        ],
      ],
    );
  }
}

class _HifzRow extends StatelessWidget {
  const _HifzRow({required this.record});

  final HifzDailyRecord record;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      if (record.sabaqPara != null)
        'سبق: پارہ ${record.sabaqPara}'
            '${record.sabaqGrade != null ? ' (${record.sabaqGrade!.labelUr})' : ''}',
      if (record.sabqiPara != null)
        'سبقی: پارہ ${record.sabqiPara}'
            '${record.sabqiGrade != null ? ' (${record.sabqiGrade!.labelUr})' : ''}',
      if (record.manzilPara != null)
        'منزل: پارہ ${record.manzilPara}'
            '${record.manzilGrade != null ? ' (${record.manzilGrade!.labelUr})' : ''}',
    ];
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_urduDate(record.recordDate), style: AppTypography.titleSmall),
          if (parts.isNotEmpty)
            Text(joinMeta(parts), style: AppTypography.bodyMedium),
          if (record.listenerName != null && record.listenerName!.isNotEmpty)
            Text(
              'سننے والے: ${record.listenerName}',
              style: AppTypography.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _NamazRow extends StatelessWidget {
  const _NamazRow({required this.record});

  final NamazDailyRecord record;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_urduDate(record.recordDate), style: AppTypography.titleSmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final prayer in Prayer.values)
                if (record.statusOf(prayer) != null)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: _namazColor(record.statusOf(prayer)!)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      '${prayer.labelUr}: '
                      '${record.statusOf(prayer)!.labelUr}',
                      style: AppTypography.labelMedium.copyWith(
                        color:
                            context.fg(_namazColor(record.statusOf(prayer)!)),
                      ),
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  Color _namazColor(NamazStatus status) => switch (status) {
        NamazStatus.masjid => AppColors.success,
        NamazStatus.home => AppColors.info,
        NamazStatus.qada => AppColors.warning,
        NamazStatus.missed => AppColors.error,
      };
}

class _TarbiyatRow extends StatelessWidget {
  const _TarbiyatRow({required this.record});

  final TarbiyatDailyRecord record;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_urduDate(record.recordDate), style: AppTypography.titleSmall),
          Text(
            joinMeta([
              if (record.akhlaq != null) 'اخلاق: ${record.akhlaq} از 5',
              if (record.aadab != null) 'آداب: ${record.aadab} از 5',
              if (record.routine != null) 'معمول: ${record.routine} از 5',
            ]),
            style: AppTypography.bodyMedium,
          ),
          if (record.goal != null && record.goal!.isNotEmpty)
            Text(
              'ہدف: ${record.goal}',
              style: AppTypography.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 2),
      child: Text(title, style: AppTypography.titleMedium),
    );
  }
}

// ─────────────────────────────────────────────
// گھر کا کام (Phase 14f)
// ─────────────────────────────────────────────

/// Recent class homework + this child's own completion status.
/// RLS (073) scopes assignments to the child's class and
/// completions to this child only.
class _HomeworkTab extends ConsumerWidget {
  const _HomeworkTab({required this.childId, required this.classId});

  final String childId;
  final String classId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(
      parentHomeworkProvider(
        ParentHomeworkArgs(studentId: childId, classId: classId),
      ),
    );
    return async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => EmptyState(
        icon: Icons.error_outline,
        title: 'معلومات لوڈ نہیں ہو سکیں',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () => ref.invalidate(parentHomeworkProvider(
          ParentHomeworkArgs(studentId: childId, classId: classId),
        )),
      ),
      data: (items) {
        if (items.isEmpty) {
          return const EmptyState(
            icon: Icons.assignment_outlined,
            title: 'کوئی گھر کا کام نہیں',
            subtitle: 'حالیہ دنوں میں اس جماعت کو کوئی کام نہیں دیا گیا۔',
          );
        }
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const _SectionTitle('حالیہ گھر کا کام'),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${item.homework.subject} — '
                              '${item.homework.title}',
                              style: AppTypography.titleSmall,
                            ),
                          ),
                          _HomeworkStatusChip(status: item.status),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        joinMeta([
                          'دیا گیا: ${_urduDate(item.homework.assignedOn)}',
                          'مکمل کرنا ہے: ${_urduDate(item.homework.dueOn)}',
                        ]),
                        style: AppTypography.bodySmall.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (item.homework.description != null &&
                          item.homework.description!.trim().isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          item.homework.description!,
                          style: AppTypography.bodyMedium,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _HomeworkStatusChip extends StatelessWidget {
  const _HomeworkStatusChip({required this.status});

  /// Null = not marked yet (honest «جانچ باقی», never assumed done).
  final HomeworkStatus? status;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      HomeworkStatus.done => ('کر لیا', AppColors.success),
      HomeworkStatus.notDone => ('نہیں کیا', AppColors.error),
      null => ('جانچ باقی', AppColors.warning),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        label,
        style: AppTypography.labelMedium.copyWith(color: context.fg(color)),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// نظام الاوقات (Phase 15a)
// ─────────────────────────────────────────────

/// Child's class timetable, day by day (today first). Read-only;
/// RLS (075) scopes entries to this child's class.
class _TimetableTab extends ConsumerStatefulWidget {
  const _TimetableTab({required this.childId, required this.classId});

  final String childId;
  final String classId;

  @override
  ConsumerState<_TimetableTab> createState() => _TimetableTabState();
}

class _TimetableTabState extends ConsumerState<_TimetableTab> {
  int _weekday = DateTime.now().weekday;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(
      parentTimetableProvider(
        ParentHomeworkArgs(studentId: widget.childId, classId: widget.classId),
      ),
    );
    return async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => EmptyState(
        icon: Icons.error_outline,
        title: 'معلومات لوڈ نہیں ہو سکیں',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () => ref.invalidate(parentTimetableProvider(
          ParentHomeworkArgs(
              studentId: widget.childId, classId: widget.classId),
        )),
      ),
      data: (tt) {
        if (tt.periods.isEmpty) {
          return const EmptyState(
            icon: Icons.schedule_outlined,
            title: 'نظام الاوقات ابھی ترتیب نہیں دیا گیا',
            subtitle: 'مدرسہ نظام الاوقات بنائے گا تو یہاں نظر آئے گا۔',
          );
        }
        final grid = timetableGrid(tt.entries);
        final today = DateTime.now().weekday;
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  for (final d in timetableWeekdayOrder)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: ChoiceChip(
                        label: Text(
                          d == today
                              ? '${timetableWeekdayUrdu[d]} (آج)'
                              : timetableWeekdayUrdu[d]!,
                        ),
                        selected: _weekday == d,
                        onSelected: (_) => setState(() => _weekday = d),
                      ),
                    ),
                ],
              ),
            ),
            const _SectionTitle('اسباق'),
            for (final p in tt.periods)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: AppCard(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 104,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(p.name, style: AppTypography.titleSmall),
                            Text(
                              p.timeRangeLabel,
                              style: AppTypography.bodySmall.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                          child: _cell(context, p, grid['${p.id}|$_weekday'])),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _cell(BuildContext context, TimetablePeriod p, TimetableEntry? e) {
    if (p.isBreak) {
      return Text(
        'وقفہ',
        style: AppTypography.bodyMedium.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    if (e == null) {
      return Text(
        'کوئی سبق نہیں',
        style: AppTypography.bodyMedium.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    final meta = joinMeta([
      e.teacherName,
      if (e.room != null && e.room!.trim().isNotEmpty) 'کمرہ ${e.room!.trim()}',
    ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(e.subject, style: AppTypography.titleSmall),
        if (meta.isNotEmpty)
          Text(
            meta,
            style: AppTypography.bodySmall.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// دارالاقامہ، کتب و نقل — child's hostel room, issued books,
/// transport route/stop and masjid jamaat times (15b/15d,
/// read-only; RLS guardian clauses in migrations 076/078).
class _HostelBooksTab extends ConsumerWidget {
  const _HostelBooksTab({required this.childId});
  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hostel = ref.watch(parentHostelProvider(childId));
    final books = ref.watch(parentBooksProvider(childId));
    final transport = ref.watch(parentTransportProvider(childId));
    final prayerTimes = ref.watch(prayerTimesProvider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Text('دارالاقامہ', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        hostel.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(parentHostelProvider(childId)),
          ),
          data: (h) => h == null
              ? const Text('بچہ دارالاقامہ میں رہائش پذیر نہیں ہے')
              : Card(
                  child: ListTile(
                    leading: const Icon(Icons.bed_outlined),
                    title: Text(h.room?.name ?? 'کمرہ'),
                    subtitle: Text(joinMeta([
                      h.room?.locationLabel,
                      if (h.allocation.bedNo != null)
                        'بستر ${h.allocation.bedNo}',
                    ])),
                  ),
                ),
        ),
        const SizedBox(height: 20),
        Text('جاری کتابیں', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        books.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(parentBooksProvider(childId)),
          ),
          data: (issues) {
            final active = issues.where((i) => !i.isReturned).toList();
            if (active.isEmpty) {
              return const Text('ابھی کوئی کتاب جاری نہیں ہے');
            }
            return Column(
              children: [
                for (final i in active)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.menu_book_outlined),
                      title: Text(i.bookTitle),
                      subtitle: Text(joinMeta([
                        'واپسی کی تاریخ: ${du.DateUtils.formatDate(i.dueAt)}',
                        if (i.isOverdue)
                          '${i.overdueDays(DateTime.now())} دن تاخیر',
                      ])),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 20),
        Text('ٹرانسپورٹ', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        transport.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(parentTransportProvider(childId)),
          ),
          data: (t) => t == null
              ? const Text('بچہ مدرسے کی گاڑی میں سوار نہیں ہے')
              : Card(
                  child: ListTile(
                    leading: const Icon(Icons.directions_bus_outlined),
                    title: Text(t.route?.name ?? 'راستہ'),
                    subtitle: Text(joinMeta([
                      if (t.rider.stopName != null)
                        'اسٹاپ: ${t.rider.stopName}',
                      if (t.route?.driverName != null)
                        'ڈرائیور ${t.route!.driverName}',
                      t.route?.vehicleNo,
                    ])),
                  ),
                ),
        ),
        const SizedBox(height: 20),
        Text('مسجد — جماعت کے اوقات',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        prayerTimes.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(prayerTimesProvider),
          ),
          data: (times) {
            final set = times.where((t) => t.isSet).toList();
            if (set.isEmpty) {
              return const Text('ابھی اوقات درج نہیں ہیں');
            }
            return Column(
              children: [
                for (final t in set)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.mosque_outlined),
                      title: Text(t.prayer.labelUr),
                      subtitle: Text(joinMeta([
                        'اذان ${prayerTimeLabel(t.adhanTime)}',
                        'جماعت ${prayerTimeLabel(t.jamaatTime)}',
                      ])),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

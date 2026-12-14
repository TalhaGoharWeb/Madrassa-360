import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/money_format.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/models/daily_records.dart';
import '../../../data/models/fee.dart';
import '../../../providers/parent_portal_provider.dart';
import '../../shell/shell_page_body.dart';
import '../../widgets/common/app_widgets.dart';

/// فیس کی تاریخ
/// Fee History Screen for Parents.
///
/// Phase 14a: the parent nav entry now opens the full portal
/// (parent_portal_screen.dart), whose per-child فیس tab supersedes
/// this aggregate view. This screen is retained (phase-8 pinned-
/// header regression coverage) but is no longer a nav destination.
class FeeHistoryScreen extends StatelessWidget {
  const FeeHistoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer(builder: (context, ref, _) {
      // Phase 4: parents see ONLY their own children's fees, via the
      // student_guardians link + tenant scope (never the global fee list).
      // Phase 6 (mock purge): the header card below renders the real child
      // (first linked child) — never the old hard-coded name/class/roll.
      final feesAsync = ref.watch(parentFeesProvider);
      final childrenAsync = ref.watch(parentChildrenProvider);

      return ShellPageBody(
        child: feesAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          // Wave H: was a dead-end line with no way back.
          error: (e, _) => EmptyState(
            icon: Icons.error_outline,
            title: 'فیس لوڈ نہیں ہو سکی',
            subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
            buttonText: 'دوبارہ کوشش کریں',
            onButtonPressed: () {
              ref.invalidate(parentFeesProvider);
              ref.invalidate(parentChildrenProvider);
            },
          ),
          data: (fees) {
            // Children failed but fees loaded: say so with a retry
            // instead of a header that pretends no child is linked.
            if (childrenAsync.hasError) {
              return EmptyState(
                icon: Icons.error_outline,
                title: 'طالب علم کی معلومات لوڈ نہیں ہو سکیں',
                subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
                buttonText: 'دوبارہ کوشش کریں',
                onButtonPressed: () => ref.invalidate(parentChildrenProvider),
              );
            }
            final children = childrenAsync.valueOrNull ?? const [];
            // Totals aggregate across all linked children; the header names
            // them honestly (never an invented single child).
            final String? headerName = children.isEmpty
                ? null
                : (children.length == 1
                    ? children.first.name
                    : '${children.length} طلباء');
            final String? headerClass =
                children.length == 1 ? children.first.className : null;
            final String? rollLine = children.length == 1
                ? 'رول نمبر ${children.first.rollNo}'
                : null;
            // Phase 8: the summary card scrolls WITH the history as
            // one CustomScrollView. The old Column pinned it above
            // the list — 274dp of a 360x780 phone (35%).
            return CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: _buildFeeSummaryCard(
                      fees, headerName, headerClass, rollLine),
                ),
                // Phase 13a: read-only hifz progress + recent namaz
                // for the linked children (renders nothing when the
                // madrasa does not use those modules yet).
                const SliverToBoxAdapter(child: _ParentDailyRecordsSection()),
                if (fees.isEmpty)
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyState(
                      icon: Icons.receipt_long,
                      title: 'کوئی فیس ریکارڈ نہیں',
                      subtitle: 'ابھی کوئی فیس ریکارڈ دستیاب نہیں',
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList.builder(
                      itemCount: fees.length,
                      itemBuilder: (context, index) =>
                          _buildFeeHistoryTile(context, fees[index]),
                    ),
                  ),
              ],
            );
          },
        ),
      );
    });
  }

  /// Phase 6 (mock purge): child identity comes from the real linked
  /// children — a null [childName] means no child is linked yet, so the
  /// header shows an explicit "no child" state instead of an invented name.
  Widget _buildFeeSummaryCard(
      List<Fee> fees, String? childName, String? childClass, String? rollLine) {
    final totalDue = fees.fold<double>(0, (sum, f) => sum + f.amountDue);
    final totalPaid = fees.fold<double>(0, (sum, f) => sum + f.amountPaid);
    final remaining = totalDue - totalPaid;
    final subtitle = joinMeta([childClass, rollLine]);
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppColors.primary, AppColors.primaryDark],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.3),
            blurRadius: 15,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      childName ?? 'کوئی طالب علم منسلک نہیں',
                      style: AppTypography.titleLarge.copyWith(
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      subtitle.isEmpty ? '—' : subtitle,
                      style: AppTypography.bodySmall.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.check_circle,
                        color: Colors.white, size: 16),
                    const SizedBox(width: 4),
                    Text(
                      'فیس مکمل',
                      style: AppTypography.labelMedium.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                Expanded(child: _buildFeeStat('کل فیس', formatPK(totalDue))),
                Container(
                  width: 1,
                  height: 40,
                  color: Colors.white24,
                ),
                Expanded(child: _buildFeeStat('ادا شدہ', formatPK(totalPaid))),
                Container(
                  width: 1,
                  height: 40,
                  color: Colors.white24,
                ),
                Expanded(child: _buildFeeStat('باقی', formatPK(remaining))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFeeStat(String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: AppTypography.titleLarge.copyWith(
            color: Colors.white,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          label,
          style: AppTypography.labelSmall.copyWith(
            color: Colors.white,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Widget _buildFeeHistoryTile(BuildContext context, Fee fee) {
    final isPaid = fee.status == FeeStatus.paid;

    return AppCard(
      margin: const EdgeInsets.only(bottom: 8),
      onTap: () => _showFeeDetails(context, fee),
      child: Row(
        children: [
          // Status Icon
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: isPaid
                  ? AppColors.success.withValues(alpha: 0.1)
                  : AppColors.warning.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              isPaid ? Icons.check_circle : Icons.pending,
              color: context.fg(isPaid ? AppColors.success : AppColors.warning),
            ),
          ),
          const SizedBox(width: 12),

          // Info
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fee.month,
                  style: AppTypography.titleMedium,
                ),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        'دستیابی: ${fee.dueDate}',
                        style: AppTypography.labelSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (fee.paidDate != null) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'ادائیگی: ${fee.paidDate}',
                          style: AppTypography.labelSmall.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),

          // Amount
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatPK(fee.amountDue),
                style: AppTypography.titleMedium.copyWith(
                  color: isPaid
                      ? context.fg(AppColors.success)
                      : Theme.of(context).colorScheme.onSurface,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: isPaid
                      ? AppColors.success.withValues(alpha: 0.1)
                      : AppColors.warning.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  fee.status.urduLabel,
                  style: AppTypography.labelSmall.copyWith(
                    color: context
                        .fg(isPaid ? AppColors.success : AppColors.warning),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// never invented data.
  void _showFeeDetails(BuildContext context, Fee fee) {
    final rows = <(String, String)>[
      ('مہینہ', fee.month),
      ('طالب علم', fee.studentName),
      ('جماعت', fee.studentClass),
      ('واجب الادا', formatPK(fee.amountDue)),
      ('ادا شدہ', formatPK(fee.amountPaid)),
      ('باقی', formatPK(fee.remaining)),
      ('حیثیت', fee.status.urduLabel),
      ('آخری تاریخ', fee.dueDate),
      ('ادائیگی کی تاریخ', fee.paidDate ?? '—'),
    ];
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => Padding(
        padding: const EdgeInsets.all(24),
        // Scrollable so 9 detail rows + button never overflow on short
        // screens or at large text scales.
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(context).dividerColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'فیس کی تفصیل',
                style: AppTypography.titleMedium
                    .copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              for (final row in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          row.$1,
                          style: AppTypography.bodyMedium.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Flexible(
                        child: Text(
                          row.$2,
                          style: AppTypography.bodyMedium
                              .copyWith(fontWeight: FontWeight.w600),
                          textAlign: TextAlign.end,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text('بند کریں',
                      style: AppTypography.labelNastaliq
                          .copyWith(color: context.fg(AppColors.primary))),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Phase 13a — read-only hifz progress + latest namaz record per
/// linked child. Renders nothing while both are empty (module not in
/// use, or no record yet) so the fee screen stays exactly as before.
class _ParentDailyRecordsSection extends ConsumerWidget {
  const _ParentDailyRecordsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress =
        ref.watch(parentHifzProgressProvider).valueOrNull ?? const {};
    final namaz = ref.watch(parentNamazRecentProvider).valueOrNull ?? const [];
    final children = ref.watch(parentChildrenProvider).valueOrNull ?? const [];
    if (progress.isEmpty && namaz.isEmpty) return const SizedBox.shrink();

    // Latest namaz record per child (list arrives newest first).
    final latestNamaz = <String, NamazDailyRecord>{};
    for (final r in namaz) {
      latestNamaz.putIfAbsent(r.studentId, () => r);
    }
    final childIds = {...progress.keys, ...latestNamaz.keys};

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('حفظ و نماز', style: AppTypography.titleMedium),
          const SizedBox(height: 8),
          for (final childId in childIds)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      () {
                        for (final c in children) {
                          if (c.id == childId) return c.name;
                        }
                        return 'طالب علم';
                      }(),
                      style: AppTypography.titleSmall,
                    ),
                    if (progress[childId] != null)
                      Text(
                        joinMeta([
                          'مکمل پارے: ${progress[childId]!.completedParas} از 30',
                          if (progress[childId]!.currentPara != null)
                            'جاری پارہ: ${progress[childId]!.currentPara}',
                        ]),
                        style: AppTypography.bodyMedium,
                      ),
                    if (latestNamaz[childId] != null)
                      Text(
                        joinMeta([
                          'نماز (${latestNamaz[childId]!.recordDate})',
                          for (final p in Prayer.values)
                            if (latestNamaz[childId]!.statusOf(p) != null)
                              '${p.labelUr}: ${latestNamaz[childId]!.statusOf(p)!.labelUr}',
                        ]),
                        style: AppTypography.bodyMedium,
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

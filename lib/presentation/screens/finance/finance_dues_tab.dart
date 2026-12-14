/// واجبات — students with outstanding fee balances.
///
/// Read-only aggregation over the fee rows ([outstandingBalancesProvider]).
/// Tapping a student opens the detail sheet with their unpaid rows;
/// each row can start the real guided collection flow
/// ([CollectFeeScreen]). Permission-gated by [AppPermissions.collectFees].

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/utils/money_format.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/fee.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../../providers/installments_provider.dart';
import '../../../data/models/installments.dart';
import '../../viewmodels/finance/finance_overview_provider.dart';
import '../../viewmodels/finance/financial_views.dart';
import '../whatsapp/whatsapp_queue_screen.dart';
import 'collect_fee_screen.dart';
import 'finance_ui.dart';
import 'installments_section.dart';

/// واجبات
class FinanceDuesTab extends ConsumerStatefulWidget {
  const FinanceDuesTab({super.key});

  @override
  ConsumerState<FinanceDuesTab> createState() => _FinanceDuesTabState();
}

class _FinanceDuesTabState extends ConsumerState<FinanceDuesTab> {
  String _query = '';
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final duesAsync = ref.watch(outstandingBalancesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.xs, M360Spacing.md, 0),
          child: M360SearchField(
            controller: _searchController,
            hint: 'طالب علم تلاش کریں…',
            onChanged: (v) => setState(() => _query = v.trim()),
          ),
        ),
        Expanded(
          child: duesAsync.when(
            loading: () => const M360LoadingState(),
            error: (e, _) => M360ErrorState(
              message: 'واجبات لوڈ کرنے میں خطا',
              onRetry: () => ref.invalidate(outstandingFeesWindowProvider),
            ),
            data: (dues) => _buildList(dues),
          ),
        ),
      ],
    );
  }

  Widget _buildList(List<OutstandingBalanceView> dues) {
    final filtered = _query.isEmpty
        ? dues
        : dues
            .where((d) =>
                d.studentName.toLowerCase().contains(_query.toLowerCase()))
            .toList();
    if (filtered.isEmpty) {
      return M360EmptyState(
        icon: Icons.check_circle_outline,
        title: dues.isEmpty ? 'کوئی واجبات نہیں' : 'کوئی طالب علم نہیں ملا',
        description: dues.isEmpty
            ? 'تمام طلبہ کی فیس وصول ہو چکی ہے۔'
            : 'تلاش تبدیل کر کے دوبارہ کوشش کریں۔',
      );
    }
    // Wave G batching (audit Area 3): ONE paid-totals aggregate
    // call for every dues student + every plan student. The old
    // per-tile helper built a distinct family key per non-plan
    // student — one RPC per student on this tab.
    final plans =
        ref.watch(activeInstallmentPlansProvider).valueOrNull ?? const [];
    final planByStudent = {for (final plan in plans) plan.studentId: plan};
    final ids = <String>{
      for (final d in dues) d.studentId,
      for (final plan in plans) plan.studentId,
    }.toList()
      ..sort();
    final paidTotals =
        ref.watch(feePaidTotalsProvider(ids.join(','))).valueOrNull ??
            const <String, double>{};
    final window = ref.watch(outstandingFeesWindowProvider).valueOrNull;
    final hasMore = window?.hasMore ?? false;
    final agg = ref.watch(feeAggregateProvider).valueOrNull;
    // Exact total from the server aggregate (amount_due -
    // amount_paid over the full record) when unfiltered; a
    // search fold is labelled as search results only — the
    // bounded window is never presented as the grand total.
    final searching = _query.isNotEmpty;
    final total = (!searching && agg != null)
        ? agg.outstanding
        : filtered.fold<int>(0, (s, d) => s + d.remainingPaisa) / 100;
    // Pull-to-refresh reloads the unpaid window (PERF-C1/Wave G:
    // dues derive from the bounded outstanding window, not the
    // full fee history).
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(outstandingFeesWindowProvider);
        ref.invalidate(outstandingFeesProvider);
        ref.invalidate(feeAggregateProvider);
        try {
          await ref.read(outstandingFeesWindowProvider.future);
        } catch (e) {
          AppLogger().warning('finance dues refresh failed', error: e);
        }
      },
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        itemCount: filtered.length + 4,
        itemBuilder: (context, i) {
          if (i == 0) {
            return _totalBanner(total, filtered.length,
                searching: searching, hasMore: hasMore);
          }
          if (i == 1) {
            return hasMore ? _windowBanner() : const SizedBox.shrink();
          }
          if (i == 2) return _reminderButton(filtered);
          if (i == 3) {
            return _installmentReminderButton(
                filtered, planByStudent, paidTotals);
          }
          return _dueTile(filtered[i - 4], planByStudent, paidTotals);
        },
      ),
    );
  }

  /// Honest window banner (finance PERF-C2 pattern).
  Widget _windowBanner() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: M360Spacing.sm),
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.sm, vertical: M360Spacing.xs),
      decoration: BoxDecoration(
        color: context.fg(AppColors.warning).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline,
              size: 18, color: context.fg(AppColors.warning)),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'مزید بقایا ریکارڈ موجود ہیں — یہاں سب سے پرانے '
              '$outstandingFeesLimit ریکارڈ دکھائے جا رہے ہیں۔ '
              'کل واجبات مکمل ریکارڈ پر مبنی ہیں؛ تلاش اسی فہرست میں ہوتی ہے۔',
            ),
          ),
        ],
      ),
    );
  }

  Widget _totalBanner(double total, int count,
      {required bool searching, required bool hasMore}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: M360StatCard(
        value: formatPK(total),
        label: searching
            ? 'تلاش کے نتائج کے واجبات (روپے) • $count طلبہ'
            : hasMore
                ? 'کل واجبات (روپے)'
                : 'کل واجبات (روپے) • $count طلبہ',
        icon: Icons.pending_actions_outlined,
        valueColor: context.fg(AppColors.error),
      ),
    );
  }

  /// Phase 13b: WhatsApp fee-reminder queue for the (filtered) dues
  /// list. Same gate as collecting: [AppPermissions.collectFees].
  Widget _reminderButton(List<OutstandingBalanceView> dues) {
    final canCollect =
        ref.watch(hasPermissionProvider(AppPermissions.collectFees));
    if (!canCollect || dues.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: M360SecondaryButton(
        // Shortened (13 Dec sweep): the full «والدین کو WhatsApp
        // یاد دہانی (N)» ellipsises at 360px even full-width once
        // icon + button padding are counted.
        label: 'WhatsApp یاد دہانی (${isolateLatin('${dues.length}')})',
        icon: Icons.chat,
        fullWidth: true,
        onPressed: () => _openReminderQueue(dues),
      ),
    );
  }

  Future<void> _openReminderQueue(List<OutstandingBalanceView> dues) async {
    final Map<String, String?> phones;
    try {
      phones = await studentPhonesById(ref);
    } catch (e) {
      AppLogger().warning('finance dues: phone load failed', error: e);
      if (mounted) {
        showM360SnackBar(context, 'والدین کے نمبر لوڈ نہیں ہو سکے',
            isError: true);
      }
      return;
    }
    if (!mounted) return;
    final madrasaName = madrasaNameForMessage(ref);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WhatsAppQueueScreen(
          title: 'فیس کی یاد دہانی',
          recipients: [
            for (final d in dues)
              WhatsAppRecipient(
                studentName: d.studentName,
                phone: phones[d.studentId],
                subtitle: joinMeta(
                    [d.studentClass, 'بقایا ${formatPK(d.remaining)}']),
                message: feeReminderMessage(
                  studentName: d.studentName,
                  remaining: d.remaining,
                  monthLabel: monthLabelUrdu(
                      d.oldestUnpaid?.month ?? d.records.first.month),
                  madrasaName: madrasaName,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Phase 15c: WhatsApp reminder for OVERDUE installments only.
  Widget _installmentReminderButton(
    List<OutstandingBalanceView> dues,
    Map<String, FeeInstallmentPlan> planByStudent,
    Map<String, double> paidTotals,
  ) {
    final canCollect =
        ref.watch(hasPermissionProvider(AppPermissions.collectFees));
    if (!canCollect) return const SizedBox.shrink();
    final overdue = <(OutstandingBalanceView, InstallmentView)>[];
    for (final d in dues) {
      final plan = planByStudent[d.studentId];
      if (plan == null) continue;
      final next = plan.nextDue(paidTotals[d.studentId] ?? 0, DateTime.now());
      if (next != null && next.state == InstallmentState.overdue) {
        overdue.add((d, next));
      }
    }
    if (overdue.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: M360SecondaryButton(
        label: 'قسط یاد دہانی (${isolateLatin('${overdue.length}')})',
        icon: Icons.event_busy_outlined,
        fullWidth: true,
        onPressed: () => _openInstallmentQueue(overdue, paidTotals),
      ),
    );
  }

  Future<void> _openInstallmentQueue(
    List<(OutstandingBalanceView, InstallmentView)> overdue,
    Map<String, double> paidTotals,
  ) async {
    final Map<String, String?> phones;
    try {
      phones = await studentPhonesById(ref);
    } catch (e) {
      AppLogger().warning('finance dues: phone load failed', error: e);
      if (mounted) {
        showM360SnackBar(context, 'والدین کے نمبر لوڈ نہیں ہو سکے',
            isError: true);
      }
      return;
    }
    if (!mounted) return;
    final madrasaName = madrasaNameForMessage(ref);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WhatsAppQueueScreen(
          title: 'قسط کی یاد دہانی',
          recipients: [
            for (final (d, next) in overdue)
              WhatsAppRecipient(
                studentName: d.studentName,
                phone: phones[d.studentId],
                subtitle: joinMeta([
                  d.studentClass,
                  'قسط ${next.installment.seq} واجب الادا',
                ]),
                message: installmentReminderMessage(
                  studentName: d.studentName,
                  seq: next.installment.seq,
                  amountRupees: next.remainingPaisa / 100,
                  dueLabel: '${next.installment.dueOn.day}/'
                      '${next.installment.dueOn.month}/'
                      '${next.installment.dueOn.year}',
                  madrasaName: madrasaName,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _dueTile(
    OutstandingBalanceView due,
    Map<String, FeeInstallmentPlan> planByStudent,
    Map<String, double> paidTotals,
  ) {
    final canCollect =
        ref.watch(hasPermissionProvider(AppPermissions.collectFees));
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: M360Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(M360Radius.md),
          onTap: () => _showDueSheet(due, canCollect, paidTotals),
          child: Row(
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: context.fg((due.overdueCount > 0
                          ? AppColors.error
                          : AppColors.warning)
                      .withValues(alpha: 0.1)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  due.overdueCount > 0
                      ? Icons.warning_amber_outlined
                      : Icons.schedule_outlined,
                  color: context.fg(due.overdueCount > 0
                      ? AppColors.error
                      : AppColors.warning),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      due.studentName.trim().isEmpty
                          ? 'نام درج نہیں'
                          : due.studentName,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(
                      joinMeta(
                          [due.studentClass, '${due.monthCount} ماہ بقایا']),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    // Phase 15c: next installment due, when a plan exists.
                    if (planByStudent[due.studentId] case final plan?)
                      if (plan.nextDue(
                              paidTotals[due.studentId] ?? 0, DateTime.now())
                          case final next?)
                        Text(
                          'اگلی قسط ${next.installment.seq}: '
                          '${formatPK(next.remainingPaisa / 100)} روپے — '
                          '${next.installment.dueOn.day}/'
                          '${next.installment.dueOn.month}/'
                          '${next.installment.dueOn.year}',
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: context.fg(
                                        next.state == InstallmentState.overdue
                                            ? AppColors.error
                                            : AppColors.info),
                                  ),
                        ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    due.remainingLabel,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: context.fg(AppColors.error),
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  Text(
                    'روپے بقایا',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 15,
                        fontFamily: AppTypography.nastaliqFamily,
                        fontFamilyFallback: const [AppTypography.naskhFamily],
                        fontWeight: FontWeight.w500,
                        height: 2.0),
                  ),
                ],
              ),
              Icon(Icons.chevron_left,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

  /// Student dues detail — unpaid rows oldest first, each row opens the
  /// real collection flow.
  void _showDueSheet(
    OutstandingBalanceView due,
    bool canCollect,
    Map<String, double> paidTotals,
  ) {
    showM360Dialog(
      context,
      title: '${isolateLatin(due.studentName)} — واجبات',
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < due.records.length; i++) ...[
              _dueRow(due.records[i], canCollect),
              if (i < due.records.length - 1) const Divider(),
            ],
            const Divider(),
            // Phase 15c: installment plan for this student.
            InstallmentsSection(
              studentId: due.studentId,
              studentName: due.studentName,
              outstandingRupees: due.remaining,
              totalPaidRupees: paidTotals[due.studentId] ?? 0,
              canCollect: canCollect,
            ),
          ],
        ),
      ),
      actions: [
        M360TertiaryButton(
          label: 'بند کریں',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  Widget _dueRow(Fee record, bool canCollect) {
    final view = FeeRecordView(record);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: M360Spacing.xs),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  view.monthLabel,
                  style: AppTypography.titleSmall
                      .copyWith(fontWeight: FontWeight.w600),
                  textDirection: TextDirection.rtl,
                ),
                Text(
                  'بقایا: ${view.remainingLabel} روپے',
                  textDirection: TextDirection.rtl,
                  style: TextStyle(
                      color: context.fg(AppColors.error), fontSize: 15),
                ),
              ],
            ),
          ),
          financeChip(view.chipKind),
          if (canCollect) ...[
            const SizedBox(width: 8),
            M360PrimaryButton(
              label: 'وصول کریں',
              onPressed: () {
                Navigator.of(context).pop();
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => CollectFeeScreen(fee: record),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

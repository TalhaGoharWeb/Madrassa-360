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
import '../../../core/utils/money_format.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/fee.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../viewmodels/finance/finance_overview_provider.dart';
import '../../viewmodels/finance/financial_views.dart';
import '../whatsapp/whatsapp_queue_screen.dart';
import 'collect_fee_screen.dart';
import 'finance_ui.dart';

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
              onRetry: () => ref.invalidate(outstandingBalancesProvider),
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
    final total = filtered.fold<double>(0, (s, d) => s + d.remaining);
    // Phase 5: pull-to-refresh reloads the dues from the server. The
    // dues are derived from [allFeesProvider] (a plain Provider over
    // the fee rows), so the reload invalidates the fee rows themselves;
    // errors are swallowed here because the AsyncValue error state
    // renders them.
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(allFeesProvider);
        try {
          await ref.read(allFeesProvider.future);
        } catch (_) {}
      },
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        itemCount: filtered.length + 2,
        itemBuilder: (context, i) {
          if (i == 0) return _totalBanner(total, filtered.length);
          if (i == 1) return _reminderButton(filtered);
          return _dueTile(filtered[i - 2]);
        },
      ),
    );
  }

  Widget _totalBanner(double total, int count) {
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: M360StatCard(
        value: formatPK(total),
        label: 'کل واجبات (روپے) • $count طلبہ',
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
        label: 'WhatsApp یاد دہانی (${dues.length})',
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
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('والدین کے نمبر لوڈ نہیں ہو سکے')),
        );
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

  Widget _dueTile(OutstandingBalanceView due) {
    final canCollect =
        ref.watch(hasPermissionProvider(AppPermissions.collectFees));
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: M360Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(M360Radius.md),
          onTap: () => _showDueSheet(due, canCollect),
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
  void _showDueSheet(OutstandingBalanceView due, bool canCollect) {
    showM360Dialog(
      context,
      title: '${due.studentName} — واجبات',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < due.records.length; i++) ...[
            _dueRow(due.records[i], canCollect),
            if (i < due.records.length - 1) const Divider(),
          ],
        ],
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

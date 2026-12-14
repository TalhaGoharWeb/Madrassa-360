/// قسطیں — طالب علم کا قسط منصوبہ
/// Installment plan section (Phase 15c): schedule with derived
/// paid/partial/overdue state, create-plan dialog, cancel. Used in
/// the dues detail sheet (staff, canCollect) and read-only in the
/// parent portal fee tab. Progress derives from fees.amount_paid —
/// the same source as dues — so nothing double-counts.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/money_format.dart';
import '../../../data/models/installments.dart';
import '../../../providers/installments_provider.dart';

class InstallmentsSection extends ConsumerWidget {
  const InstallmentsSection({
    super.key,
    required this.studentId,
    required this.studentName,
    required this.outstandingRupees,
    required this.totalPaidRupees,
    required this.canCollect,
  });

  final String studentId;
  final String studentName;

  /// Current outstanding (dues source of truth) — plan total prefill.
  final double outstandingRupees;

  /// Current sum of fees.amount_paid — progress baseline reference.
  final double totalPaidRupees;

  /// fees.collect holders may create/cancel; parents read-only.
  final bool canCollect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final planAsync = ref.watch(studentInstallmentPlanProvider(studentId));
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('قسطیں', style: theme.textTheme.titleSmall),
            ),
            if (canCollect &&
                planAsync.valueOrNull == null &&
                outstandingRupees > 0)
              M360SecondaryButton(
                label: 'قسط منصوبہ بنائیں',
                compact: true,
                onPressed: () => _createDialog(context, ref),
              ),
          ],
        ),
        const SizedBox(height: 8),
        planAsync.when(
          loading: () => const M360LoadingState(),
          error: (_, __) => Text(
            'قسطیں لوڈ نہیں ہو سکیں — انٹرنیٹ چیک کریں',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: context.fg(AppColors.error)),
          ),
          data: (plan) {
            if (plan == null) {
              return Text(
                'کوئی قسط منصوبہ نہیں ہے۔',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              );
            }
            return _schedule(context, ref, plan);
          },
        ),
      ],
    );
  }

  Widget _schedule(
      BuildContext context, WidgetRef ref, FeeInstallmentPlan plan) {
    final theme = Theme.of(context);
    final progress = plan.progressPaisa(totalPaidRupees);
    final views = plan.allocate(progress, DateTime.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          joinMeta([
            'کل ${formatPK(plan.totalPaisa / 100)} روپے',
            'ادا ${formatPK(progress / 100)} روپے',
            'باقی ${formatPK((plan.totalPaisa - progress) / 100)} روپے',
          ]),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        for (final v in views) _row(context, v),
        if (canCollect) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: M360TertiaryButton(
              label: 'منصوبہ ختم کریں',
              onPressed: () => _cancel(context, ref, plan),
            ),
          ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, InstallmentView v) {
    final theme = Theme.of(context);
    final (label, color) = switch (v.state) {
      InstallmentState.paid => ('ادا شدہ', AppColors.success),
      InstallmentState.partial => ('جزوی ادا', AppColors.warning),
      InstallmentState.overdue => ('واجب الادا', AppColors.error),
      InstallmentState.upcoming => ('آنے والی', AppColors.info),
    };
    final due = v.installment.dueOn;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'قسط ${v.installment.seq} — '
                  '${formatPK(v.installment.amountPaisa / 100)} روپے',
                  style: theme.textTheme.bodyMedium,
                ),
                Text(
                  joinMeta([
                    'آخری تاریخ ${due.day}/${due.month}/${due.year}',
                    if (v.state == InstallmentState.partial)
                      'باقی ${formatPK(v.remainingPaisa / 100)} روپے',
                  ]),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Chip(
            label: Text(label),
            // Nastaleeq label at full chip height (sweep W3 E3):
            // raw TextStyle dropped the font/line-height and
            // compact density clipped Nastaleeq glyphs.
            labelStyle:
                AppTypography.labelNastaliq.copyWith(color: context.fg(color)),
            side: BorderSide(color: context.fg(color)),
          ),
        ],
      ),
    );
  }

  Future<void> _cancel(
      BuildContext context, WidgetRef ref, FeeInstallmentPlan plan) async {
    try {
      await ref
          .read(installmentsRepositoryProvider)
          .cancelPlan(planId: plan.id);
      ref.invalidate(studentInstallmentPlanProvider(studentId));
      ref.invalidate(activeInstallmentPlansProvider);
      if (context.mounted) {
        showM360SnackBar(context, 'قسط منصوبہ ختم کر دیا گیا');
      }
    } catch (e) {
      AppLogger().warning('Installments cancel failed', error: e);
      if (context.mounted) {
        showM360SnackBar(context, 'منصوبہ ختم نہیں ہو سکا — انٹرنیٹ چیک کریں',
            isError: true);
      }
    }
  }

  Future<void> _createDialog(BuildContext context, WidgetRef ref) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    final totalController =
        TextEditingController(text: outstandingRupees.round().toString());
    final countController = TextEditingController(text: '3');
    var firstDue = DateTime.now().add(const Duration(days: 7));
    // SYNC-H6: one idempotency key for this dialog's create attempt;
    // the dialog stays open on error, so a manual retry replays the
    // same key and cannot orphan/duplicate a plan.
    final createKey = const Uuid().v4();
    final created = await showM360Dialog<bool>(
      context,
      title: '${isolateLatin(studentName)} — قسط منصوبہ',
      content: StatefulBuilder(
        builder: (context, setState) => M360GuardedForm(
          controllers: [totalController, countController],
          extraSnapshot: () => '$firstDue',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('بقایا رقم قسطوں میں تقسیم ہوگی۔ ادائیگی ہمیشہ پہلی '
                  'بقایا قسط میں شمار ہوگی۔ منصوبہ بنانے کے لیے انٹرنیٹ چاہیے۔'),
              const SizedBox(height: 12),
              M360TextField(
                label: 'کل رقم (روپے)',
                controller: totalController,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
              const SizedBox(height: 12),
              M360TextField(
                label: 'قسطوں کی تعداد',
                controller: countController,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
              const SizedBox(height: 12),
              M360SecondaryButton(
                label: 'پہلی قسط کی تاریخ: '
                    '${firstDue.day}/${firstDue.month}/${firstDue.year}',
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: firstDue,
                    firstDate:
                        DateTime.now().subtract(const Duration(days: 365)),
                    lastDate: DateTime.now().add(const Duration(days: 365 * 3)),
                  );
                  if (picked != null && context.mounted) {
                    setState(() => firstDue = picked);
                  }
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        M360TertiaryButton(
          label: 'منسوخ کریں',
          onPressed: () => Navigator.of(context).maybePop(false),
        ),
        M360PrimaryButton(
          label: 'منصوبہ بنائیں',
          onPressed: () async {
            final total = int.tryParse(totalController.text.trim()) ?? 0;
            final count = int.tryParse(countController.text.trim()) ?? 0;
            if (total <= 0 || count < 1 || count > 60 || count > total) {
              showM360SnackBar(
                context,
                'رقم اور قسطوں کی تعداد درست لکھیں '
                '(قسطیں کل رقم سے زیادہ نہیں ہو سکتیں)',
                isError: true,
              );
              return;
            }
            try {
              final schedule = splitInstallments(
                totalPaisa: total * 100,
                count: count,
                firstDue: firstDue,
              );
              await ref.read(installmentsRepositoryProvider).createPlan(
                    tenantId: tenantId,
                    studentId: studentId,
                    totalPaisa: total * 100,
                    baselinePaidPaisa: (totalPaidRupees * 100).round(),
                    schedule: schedule,
                    idempotencyKey: createKey,
                  );
              if (context.mounted) Navigator.of(context).pop(true);
            } catch (e) {
              AppLogger().warning('Installments create failed', error: e);
              if (context.mounted) {
                showM360SnackBar(
                  context,
                  'منصوبہ نہیں بن سکا — انٹرنیٹ چیک کریں۔ '
                  'اگر پہلے سے منصوبہ موجود ہے تو پہلے اسے ختم کریں۔',
                  isError: true,
                );
              }
            }
          },
        ),
      ],
    );
    totalController.dispose();
    countController.dispose();
    if (created == true) {
      ref.invalidate(studentInstallmentPlanProvider(studentId));
      ref.invalidate(activeInstallmentPlansProvider);
      if (context.mounted) {
        showM360SnackBar(context, 'قسط منصوبہ بن گیا');
      }
    }
  }
}

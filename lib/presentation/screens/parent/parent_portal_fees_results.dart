part of 'parent_portal_screen.dart';

// Wave H split: fees + results tabs (moved verbatim, same library).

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
        final totalDue =
            fees.fold<int>(0, (s, f) => s + f.amountDuePaisa) / 100;
        final totalPaid =
            fees.fold<int>(0, (s, f) => s + f.amountPaidPaisa) / 100;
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
        // 3-column stat: shrink a lakh value to fit instead of
        // ellipsizing it (sweep W3 A3).
        M360ScaleDownText(
          value,
          alignment: AlignmentDirectional.center,
          minScale: 0.5,
          style: AppTypography.titleMedium.copyWith(
            color: color == null ? null : context.fg(color!),
          ),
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
                    if (fee.remainingPaisa > 0)
                      'باقی: ${formatPK(fee.remaining)}',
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

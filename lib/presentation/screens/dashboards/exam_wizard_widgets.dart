part of 'exam_wizard_screen.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from exam_wizard_screen.dart; behaviour unchanged.

/// Progress header: "مرحلہ N از 8" + bar + step title.
class _ProgressHeader extends StatelessWidget {
  final int step;
  const _ProgressHeader({required this.step});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.sm),
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'مرحلہ ${step + 1} از ${_stepTitles.length}',
            style: AppTypography.labelNastaliq.copyWith(
              fontSize: 15,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: (step + 1) / _stepTitles.length,
            backgroundColor:
                context.fg(AppColors.primary.withValues(alpha: 0.15)),
            color: context.fg(AppColors.primary),
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
          ),
          const SizedBox(height: 8),
          Text(
            _stepTitles[step],
            style: AppTypography.titleMedium.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom navigation: پیچھے / آگے (مکمل کریں on the last step).
class _BottomBar extends StatelessWidget {
  final int step;
  final bool busy;
  final VoidCallback onBack;
  final VoidCallback onNext;

  const _BottomBar({
    required this.step,
    required this.busy,
    required this.onBack,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.xs, M360Spacing.md, M360Spacing.md),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        children: [
          TextButton(
            onPressed: step == 0 || busy ? null : onBack,
            child: Text('پیچھے',
                style: AppTypography.labelNastaliq.copyWith(
                  color: context.fg(AppColors.primary),
                )),
          ),
          const Spacer(),
          ElevatedButton(
            onPressed: busy ? null : onNext,
            child: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(step == _stepTitles.length - 1 ? 'مکمل کریں' : 'آگے',
                    style: AppTypography.labelNastaliq.copyWith(
                      color: AppColors.surface,
                    )),
          ),
        ],
      ),
    );
  }
}

class _EmptyNote extends StatelessWidget {
  final String text;
  const _EmptyNote(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(M360Spacing.md),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: AppTypography.labelNastaliq,
        textAlign: TextAlign.center,
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  final bool ok;
  final String text;
  const _StatusLine({required this.ok, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color:
            (ok ? AppColors.success : AppColors.warning).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_outline : Icons.info_outline,
            color: context.fg(ok ? AppColors.success : AppColors.warning),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(text, style: AppTypography.labelNastaliq),
          ),
        ],
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  final bool ok;
  final String label;
  const _CheckRow({required this.ok, required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle : Icons.cancel_outlined,
            color: ok
                ? context.fg(AppColors.success)
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label, style: AppTypography.labelNastaliq),
          ),
        ],
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  final String label;
  final String value;
  const _ResultTile({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        title: Text(label, style: AppTypography.labelNastaliq),
        trailing: Text(
          value,
          style: AppTypography.titleMedium.copyWith(
            fontWeight: FontWeight.bold,
            color: context.fg(AppColors.primary),
          ),
        ),
      ),
    );
  }
}

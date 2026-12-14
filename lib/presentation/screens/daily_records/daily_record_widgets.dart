/// حفظ، نماز اور تربیت — مشترکہ ویجٹس
/// Shared widgets for the daily-record screens (Phase 13a): the
/// class+date selector bar, single-choice chips, the 1–5 score
/// selector, and the 30-para tracker grid.
///
/// Conventions (phases 4/10/11): Nastaleeq comes from the theme
/// default (no fontFamily set here), foreground colours resolve via
/// `context.fg(...)`, chip labels use the Nastaleeq-centred styles,
/// and nothing uses a fixed-height grid.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../data/models/daily_records.dart';
import '../../../providers/daily_records_provider.dart';

/// yyyy-MM-dd for a local date (record_date column shape).
String recordDateStr(DateTime d) => d.toIso8601String().substring(0, 10);

/// Today at local midnight.
DateTime recordToday() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

/// Urdu long date, e.g. «جمعہ، 12 دسمبر 2026».
String urduLongDate(DateTime d) =>
    DateFormat('EEEE، d MMMM yyyy', 'ur').format(d);

/// Class picker + date stepper shared by the three record screens.
///
/// The class list comes from [recordClassesProvider]; [classId] is
/// auto-corrected by the parent screen once classes resolve. The date
/// cannot move into the future (records are for today or past days).
class ClassDateBar extends ConsumerWidget {
  const ClassDateBar({
    super.key,
    required this.classId,
    required this.date,
    required this.onClassChanged,
    required this.onDateChanged,
  });

  final String? classId;
  final DateTime date;
  final ValueChanged<String?> onClassChanged;
  final ValueChanged<DateTime> onDateChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final classesAsync = ref.watch(recordClassesProvider);
    final today = recordToday();
    final isToday = recordDateStr(date) == recordDateStr(today);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.xs, M360Spacing.md, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          classesAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(M360Spacing.sm),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => M360ErrorState(
              message: 'جماعتوں کی فہرست لوڈ نہیں ہو سکی',
              onRetry: () => ref.invalidate(recordClassesProvider),
            ),
            data: (classes) {
              if (classes.isEmpty) {
                return Text(
                  'کوئی جماعت موجود نہیں — پہلے درجہ اور جماعت بنائیں',
                  style: AppTypography.bodyMedium,
                );
              }
              final value =
                  classes.any((c) => c.id == classId) ? classId : null;
              return M360Dropdown<String>(
                label: 'جماعت منتخب کریں',
                value: value,
                items: [
                  for (final c in classes)
                    M360DropdownItem(
                      value: c.id,
                      label: c.darjaName == null || c.darjaName!.isEmpty
                          ? c.name
                          : '${c.name} — ${c.darjaName}',
                    ),
                ],
                onChanged: onClassChanged,
              );
            },
          ),
          const SizedBox(height: M360Spacing.xs),
          Row(
            children: [
              IconButton(
                tooltip: 'پچھلا دن',
                icon: const Icon(Icons.chevron_right),
                onPressed: () =>
                    onDateChanged(date.subtract(const Duration(days: 1))),
              ),
              Expanded(
                child: InkWell(
                  onTap: () async {
                    final picked = await showM360DatePicker(
                      context,
                      initialDate: date,
                      firstDate: DateTime(2020),
                      lastDate: today,
                    );
                    if (picked != null) onDateChanged(picked);
                  },
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: M360Spacing.xs),
                    child: Text(
                      urduLongDate(date),
                      textAlign: TextAlign.center,
                      style: AppTypography.labelLarge.copyWith(
                        color: context.fg(AppColors.primary),
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'اگلا دن',
                icon: const Icon(Icons.chevron_left),
                onPressed: isToday
                    ? null
                    : () => onDateChanged(date.add(const Duration(days: 1))),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One selectable chip in a [RecordChoiceChips] row.
class RecordChoice<T> {
  const RecordChoice(this.value, this.label, {this.color});

  final T value;
  final String label;

  /// Optional semantic colour (resolved through context.fg).
  final Color? color;
}

/// Single-choice chip row (track, grade, prayer status…). Tapping
/// the selected chip clears it when [allowClear] is true.
class RecordChoiceChips<T> extends StatelessWidget {
  const RecordChoiceChips({
    super.key,
    required this.choices,
    required this.selected,
    required this.onChanged,
    this.allowClear = true,
    this.enabled = true,
  });

  final List<RecordChoice<T>> choices;
  final T? selected;
  final ValueChanged<T?> onChanged;
  final bool allowClear;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: M360Spacing.xs,
      runSpacing: M360Spacing.xs,
      children: [
        for (final choice in choices) _chip(context, choice),
      ],
    );
  }

  Widget _chip(BuildContext context, RecordChoice<T> choice) {
    final isSelected = choice.value == selected;
    final base = choice.color ?? AppColors.primary;
    final fg = context.fg(base);
    // ≥44dp touch target + selected semantics (deep audit Wave H):
    // the old chip measured ~33.5dp tall (4dp padding around a
    // 25.5dp Nastaleeq line) and announced no selected state.
    return Semantics(
      button: true,
      selected: isSelected,
      enabled: enabled,
      label: choice.label,
      onTap: enabled
          ? () => onChanged(isSelected && allowClear ? null : choice.value)
          : null,
      child: ExcludeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(M360Radius.pill),
          onTap: enabled
              ? () => onChanged(
                    isSelected && allowClear ? null : choice.value,
                  )
              : null,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(
              horizontal: M360Spacing.sm,
              vertical: M360Spacing.xxs,
            ),
            decoration: BoxDecoration(
              color:
                  isSelected ? fg.withValues(alpha: 0.16) : Colors.transparent,
              borderRadius: BorderRadius.circular(M360Radius.pill),
              border: Border.all(
                color: isSelected
                    ? fg
                    : Theme.of(context).colorScheme.outlineVariant,
                width: isSelected ? 1.6 : 1,
              ),
            ),
            child: Text(
              choice.label,
              style: AppTypography.labelCenteredSmall.copyWith(
                color: isSelected
                    ? fg
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 1–5 score selector with Urdu labels (تربیت).
class ScoreSelector extends StatelessWidget {
  const ScoreSelector({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String label;
  final int? value;
  final ValueChanged<int?> onChanged;
  final bool enabled;

  static const _labels = ['کمزور', 'مناسب', 'اچھا', 'بہت اچھا', 'ممتاز'];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppTypography.labelLarge),
        const SizedBox(height: M360Spacing.xxs),
        RecordChoiceChips<int>(
          choices: [
            for (var i = 1; i <= 5; i++)
              RecordChoice(i, '$i ${_labels[i - 1]}'),
          ],
          selected: value,
          onChanged: onChanged,
          enabled: enabled,
        ),
      ],
    );
  }
}

/// 30-para tracker grid: completed paras filled, the current para
/// ringed, the rest plain. Pure display — editing lives in the
/// progress form beside it.
class ParaTrackerGrid extends StatelessWidget {
  const ParaTrackerGrid({
    super.key,
    required this.completedParas,
    this.currentPara,
  });

  final int completedParas;
  final int? currentPara;

  @override
  Widget build(BuildContext context) {
    final done = completedParas.clamp(0, 30);
    return Wrap(
      spacing: M360Spacing.xxs,
      runSpacing: M360Spacing.xxs,
      children: [
        for (var para = 1; para <= 30; para++) _cell(context, para, done),
      ],
    );
  }

  Widget _cell(BuildContext context, int para, int done) {
    final isDone = para <= done;
    final isCurrent = para == currentPara && !isDone;
    final primary = context.fg(AppColors.primary);
    return Container(
      width: 44,
      padding: const EdgeInsets.symmetric(vertical: M360Spacing.xxs),
      decoration: BoxDecoration(
        color: isDone ? primary.withValues(alpha: 0.18) : Colors.transparent,
        borderRadius: BorderRadius.circular(M360Radius.sm),
        border: Border.all(
          color: isDone || isCurrent
              ? primary
              : Theme.of(context).colorScheme.outlineVariant,
          width: isCurrent ? 1.8 : 1,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$para',
            style: AppTypography.labelCenteredSmall.copyWith(
              color: isDone || isCurrent
                  ? primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          Icon(
            isDone
                ? Icons.check_circle
                : isCurrent
                    ? Icons.play_circle_outline
                    : Icons.circle_outlined,
            size: 14,
            color: isDone || isCurrent
                ? primary
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

/// Student name + roll header used at the top of record tiles/pages.
class RecordStudentHeader extends StatelessWidget {
  const RecordStudentHeader({
    super.key,
    required this.student,
    this.trailing,
  });

  final RecordStudent student;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        CircleAvatar(
          backgroundColor:
              context.fg(AppColors.primary).withValues(alpha: 0.14),
          child: Icon(
            Icons.person_outline,
            color: context.fg(AppColors.primary),
          ),
        ),
        const SizedBox(width: M360Spacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                student.name.isEmpty ? 'نام درج نہیں' : student.name,
                style: AppTypography.titleSmall,
              ),
              if (student.rollNo.isNotEmpty)
                Text(
                  'رول نمبر ${student.rollNo}',
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        if (trailing != null)
          Flexible(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: trailing,
            ),
          ),
      ],
    );
  }
}

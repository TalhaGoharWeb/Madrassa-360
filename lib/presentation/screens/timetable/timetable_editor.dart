/// نظام الاوقات — ایڈیٹر
/// Timetable editor pieces (Phase 15a): periods setup screen and
/// the cell editor dialog. Saving needs connectivity (direct
/// Supabase + RLS, migration 075) — stated on screen, real error
/// on failure, teacher/room clashes surfaced in clear Urdu.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/models/timetable.dart';
import '../../../providers/timetable_provider.dart';
import '../../shell/shell_page_body.dart';
import '../daily_records/daily_record_widgets.dart'
    show RecordChoice, RecordChoiceChips;

// ─────────────────────────────────────────────────────────────
// پیریڈ ترتیب — periods setup
// ─────────────────────────────────────────────────────────────

class TimetablePeriodsScreen extends ConsumerWidget {
  const TimetablePeriodsScreen({super.key, required this.tenantId});

  final String tenantId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(timetablePeriodsProvider);
    return ShellPageBody(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
            child: PageHeader(
              title: 'پیریڈ ترتیب دیں',
              description: 'محفوظ کرنے کے لیے انٹرنیٹ ضروری ہے',
              actions: [
                M360PrimaryButton(
                  label: 'نیا پیریڈ',
                  icon: Icons.add,
                  onPressed: () => _editPeriod(context, ref, null),
                ),
              ],
            ),
          ),
          Expanded(
            child: async.when(
              loading: () => const M360LoadingState(),
              error: (e, _) => M360ErrorState(
                message: 'پیریڈ لوڈ نہیں ہو سکے',
                onRetry: () => ref.invalidate(timetablePeriodsProvider),
              ),
              data: (periods) {
                if (periods.isEmpty) {
                  return const M360EmptyState(
                    icon: Icons.schedule_outlined,
                    title: 'کوئی پیریڈ نہیں',
                    description:
                        'پہلے دن کے پیریڈ بنائیں، پھر ہر جماعت کا نظام الاوقات بھریں',
                  );
                }
                return ListView(
                  padding: const EdgeInsets.fromLTRB(M360Spacing.md,
                      M360Spacing.sm, M360Spacing.md, M360Spacing.lg),
                  children: [
                    for (var i = 0; i < periods.length; i++)
                      _periodRow(context, ref, periods, i),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _periodRow(
    BuildContext context,
    WidgetRef ref,
    List<TimetablePeriod> periods,
    int i,
  ) {
    final p = periods[i];
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: M360Card(
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.isBreak ? '${p.name} — وقفہ' : p.name,
                    style: AppTypography.titleSmall,
                  ),
                  Text(
                    p.timeRangeLabel,
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'اوپر کریں',
              icon: const Icon(Icons.arrow_upward),
              onPressed:
                  i == 0 ? null : () => _move(context, ref, periods, i, i - 1),
            ),
            IconButton(
              tooltip: 'نیچے کریں',
              icon: const Icon(Icons.arrow_downward),
              onPressed: i == periods.length - 1
                  ? null
                  : () => _move(context, ref, periods, i, i + 1),
            ),
            IconButton(
              tooltip: 'تبدیل کریں',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _editPeriod(context, ref, p),
            ),
            IconButton(
              tooltip: 'ختم کریں',
              icon: Icon(Icons.delete_outline,
                  color: context.fg(AppColors.absent)),
              onPressed: () => _deletePeriod(context, ref, p),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _move(
    BuildContext context,
    WidgetRef ref,
    List<TimetablePeriod> periods,
    int from,
    int to,
  ) async {
    final repo = ref.read(timetableRepositoryProvider);
    try {
      // Swap sort orders (normalised to list indexes so legacy
      // duplicates cannot wedge the order).
      for (var i = 0; i < periods.length; i++) {
        final target = i == from
            ? to
            : i == to
                ? from
                : i;
        if (periods[i].sortOrder != target) {
          await repo.savePeriod(periods[i].copyWith(sortOrder: target));
        }
      }
      ref.invalidate(timetablePeriodsProvider);
    } catch (e) {
      if (context.mounted) {
        showM360SnackBar(context,
            'ترتیب محفوظ نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
            isError: true);
      }
    }
  }

  Future<void> _deletePeriod(
    BuildContext context,
    WidgetRef ref,
    TimetablePeriod p,
  ) async {
    final ok = await showM360Dialog<bool>(
      context,
      title: 'پیریڈ ختم کریں؟',
      content: Text(
        '«${p.name}» ختم کرنے سے اس پیریڈ کے تمام اسباق بھی ختم ہو جائیں گے۔',
        textDirection: TextDirection.rtl,
      ),
      actions: [
        M360SecondaryButton(
          label: 'نہیں',
          onPressed: () => Navigator.of(context).pop(false),
        ),
        M360DangerButton(
          label: 'ختم کریں',
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
    if (ok != true || !context.mounted) return;
    try {
      await ref
          .read(timetableRepositoryProvider)
          .deletePeriod(tenantId: tenantId, id: p.id);
      ref.invalidate(timetablePeriodsProvider);
      ref.invalidate(timetableAllEntriesProvider);
      if (context.mounted) showM360SnackBar(context, 'پیریڈ ختم ہو گیا');
    } catch (e) {
      if (context.mounted) {
        showM360SnackBar(context,
            'پیریڈ ختم نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
            isError: true);
      }
    }
  }

  Future<void> _editPeriod(
    BuildContext context,
    WidgetRef ref,
    TimetablePeriod? existing,
  ) async {
    final periods = ref.read(timetablePeriodsProvider).valueOrNull ?? const [];
    final saved = await showM360Dialog<bool>(
      context,
      title: existing == null ? 'نیا پیریڈ' : 'پیریڈ تبدیل کریں',
      content: _PeriodForm(
        tenantId: tenantId,
        existing: existing,
        nextSortOrder: periods.length,
      ),
      actions: const [],
    );
    if (saved == true) ref.invalidate(timetablePeriodsProvider);
  }
}

class _PeriodForm extends ConsumerStatefulWidget {
  const _PeriodForm({
    required this.tenantId,
    required this.existing,
    required this.nextSortOrder,
  });

  final String tenantId;
  final TimetablePeriod? existing;
  final int nextSortOrder;

  @override
  ConsumerState<_PeriodForm> createState() => _PeriodFormState();
}

class _PeriodFormState extends ConsumerState<_PeriodForm>
    with M360DirtyFormMixin {
  @override
  List<TextEditingController> get dirtyControllers => [_name];

  @override
  String get dirtySnapshotExtra => '$_start|$_end|$_isBreak';
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late TimeOfDay _start = _toTime(widget.existing?.startMinutes ?? 8 * 60);
  late TimeOfDay _end = _toTime(widget.existing?.endMinutes ?? 8 * 60 + 45);
  late bool _isBreak = widget.existing?.isBreak ?? false;
  bool _saving = false;
  String? _error;

  static TimeOfDay _toTime(int minutes) =>
      TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pick(bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start ? _start : _end,
    );
    if (picked != null && mounted) {
      setState(() {
        if (start) {
          _start = picked;
        } else {
          _end = picked;
        }
      });
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final startMin = _start.hour * 60 + _start.minute;
    final endMin = _end.hour * 60 + _end.minute;
    if (name.isEmpty) {
      setState(() => _error = 'پیریڈ کا نام لکھنا ضروری ہے');
      return;
    }
    if (endMin <= startMin) {
      setState(() => _error = 'اختتامی وقت آغاز سے بعد کا ہونا چاہیے');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(timetableRepositoryProvider).savePeriod(
            TimetablePeriod(
              id: widget.existing?.id ?? '',
              tenantId: widget.tenantId,
              name: name,
              startMinutes: startMin,
              endMinutes: endMin,
              sortOrder: widget.existing?.sortOrder ?? widget.nextSortOrder,
              isBreak: _isBreak,
            ),
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      AppLogger().warning('Timetable period save failed', error: e);
      if (mounted) {
        setState(() => _error =
            'پیریڈ محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return guardForm(Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        M360TextField(
          label: 'پیریڈ کا نام',
          hint: 'مثلاً پہلا پیریڈ، فجر کا سبق',
          controller: _name,
        ),
        const SizedBox(height: M360Spacing.sm),
        Row(
          children: [
            Expanded(
              child: M360SecondaryButton(
                label:
                    'آغاز: ${timetableTimeLabel(_start.hour * 60 + _start.minute)}',
                onPressed: () => _pick(true),
              ),
            ),
            const SizedBox(width: M360Spacing.xs),
            Expanded(
              child: M360SecondaryButton(
                label:
                    'اختتام: ${timetableTimeLabel(_end.hour * 60 + _end.minute)}',
                onPressed: () => _pick(false),
              ),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('یہ وقفہ ہے', textDirection: TextDirection.rtl),
          value: _isBreak,
          onChanged: (v) => setState(() => _isBreak = v),
        ),
        if (_error != null) ...[
          Text(
            _error!,
            style: AppTypography.bodyMedium.copyWith(
              color: context.fg(AppColors.absent),
            ),
          ),
          const SizedBox(height: M360Spacing.xs),
        ],
        M360PrimaryButton(
          label: 'محفوظ کریں',
          isLoading: _saving,
          fullWidth: true,
          onPressed: _save,
        ),
      ],
    ));
  }
}

// ─────────────────────────────────────────────────────────────
// خانہ ایڈیٹر — cell editor dialog
// ─────────────────────────────────────────────────────────────

/// Edits one cell. Returns true when something changed (saved or
/// deleted). Clash pre-check runs against [allEntries]; the DB
/// partial unique indexes are the enforcement and their violation
/// is mapped to the same clear Urdu message.
Future<bool?> showTimetableCellEditor(
  BuildContext context, {
  required String tenantId,
  required String classId,
  required String className,
  required TimetablePeriod period,
  required int weekday,
  required TimetableEntry? existing,
  required List<TimetableEntry> allEntries,
  required Map<String, String> classNames,
  required Map<String, String> periodNames,
}) {
  return showM360Dialog<bool>(
    context,
    title: '${timetableWeekdayUrdu[weekday]} — ${period.name}',
    content: _CellForm(
      tenantId: tenantId,
      classId: classId,
      className: className,
      period: period,
      weekday: weekday,
      existing: existing,
      allEntries: allEntries,
      classNames: classNames,
      periodNames: periodNames,
    ),
    actions: const [],
  );
}

class _CellForm extends ConsumerStatefulWidget {
  const _CellForm({
    required this.tenantId,
    required this.classId,
    required this.className,
    required this.period,
    required this.weekday,
    required this.existing,
    required this.allEntries,
    required this.classNames,
    required this.periodNames,
  });

  final String tenantId;
  final String classId;
  final String className;
  final TimetablePeriod period;
  final int weekday;
  final TimetableEntry? existing;
  final List<TimetableEntry> allEntries;
  final Map<String, String> classNames;
  final Map<String, String> periodNames;

  @override
  ConsumerState<_CellForm> createState() => _CellFormState();
}

class _CellFormState extends ConsumerState<_CellForm> with M360DirtyFormMixin {
  @override
  List<TextEditingController> get dirtyControllers => [_subject, _room];

  @override
  String get dirtySnapshotExtra => '$_teacherId';
  late final _subject =
      TextEditingController(text: widget.existing?.subject ?? '');
  late final _room = TextEditingController(text: widget.existing?.room ?? '');
  late String? _teacherId = widget.existing?.teacherId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _subject.dispose();
    _room.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final subject = _subject.text.trim();
    if (subject.isEmpty) {
      setState(() => _error = 'مضمون لکھنا ضروری ہے');
      return;
    }
    final teachers = ref.read(timetableTeachersProvider).valueOrNull ??
        const <TimetableTeacher>[];
    String? teacherName;
    for (final t in teachers) {
      if (t.id == _teacherId) teacherName = t.name;
    }
    final candidate = TimetableEntry(
      id: widget.existing?.id ?? '',
      tenantId: widget.tenantId,
      classId: widget.classId,
      periodId: widget.period.id,
      weekday: widget.weekday,
      subject: subject,
      teacherId: _teacherId,
      teacherName: teacherName,
      room: _room.text.trim().isEmpty ? null : _room.text.trim(),
    );
    final clash = timetableClashMessage(
      candidate: candidate,
      existing: widget.allEntries,
      classNames: widget.classNames,
      periodNames: widget.periodNames,
    );
    if (clash != null) {
      setState(() => _error = clash);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(timetableRepositoryProvider).saveEntry(candidate);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      AppLogger().warning('Timetable cell save failed', error: e);
      if (mounted) {
        setState(() => _error = timetableServerClashMessage(e) ??
            'سبق محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(timetableRepositoryProvider).deleteEntry(
            tenantId: widget.tenantId,
            classId: widget.classId,
            periodId: widget.period.id,
            weekday: widget.weekday,
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      AppLogger().warning('Timetable cell delete failed', error: e);
      if (mounted) {
        setState(() => _error =
            'سبق ختم نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final teachersAsync = ref.watch(timetableTeachersProvider);
    return guardForm(Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          joinMeta([
            widget.className,
            widget.period.timeRangeLabel,
          ]),
          style: AppTypography.bodySmall.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: M360Spacing.sm),
        Text('مضمون', style: AppTypography.labelLarge),
        const SizedBox(height: M360Spacing.xxs),
        RecordChoiceChips<String>(
          choices: [
            for (final s in timetableSubjectPresets) RecordChoice(s, s),
          ],
          selected: timetableSubjectPresets.contains(_subject.text.trim())
              ? _subject.text.trim()
              : null,
          onChanged: (v) => setState(() => _subject.text = v ?? ''),
        ),
        const SizedBox(height: M360Spacing.sm),
        M360TextField(
          label: 'مضمون',
          hint: 'مثلاً فقہ، عربی، ریاضی',
          controller: _subject,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: M360Spacing.sm),
        teachersAsync.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(M360Spacing.sm),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, _) => Text(
            'اساتذہ کی فہرست لوڈ نہیں ہو سکی',
            style: AppTypography.bodyMedium.copyWith(
              color: context.fg(AppColors.absent),
            ),
          ),
          data: (teachers) => M360Dropdown<String?>(
            label: 'استاد',
            value: _teacherId,
            items: [
              const M360DropdownItem<String?>(
                value: null,
                label: 'کوئی استاد مقرر نہیں',
              ),
              for (final t in teachers)
                M360DropdownItem<String?>(
                  value: t.id,
                  label: t.designation == null || t.designation!.isEmpty
                      ? t.name
                      : '${t.name} — ${t.designation}',
                ),
            ],
            onChanged: (v) => setState(() => _teacherId = v),
          ),
        ),
        const SizedBox(height: M360Spacing.sm),
        M360TextField(
          label: 'کمرہ (اختیاری)',
          hint: 'مثلاً کمرہ 3',
          controller: _room,
        ),
        if (_error != null) ...[
          const SizedBox(height: M360Spacing.sm),
          Text(
            _error!,
            style: AppTypography.bodyMedium.copyWith(
              color: context.fg(AppColors.absent),
            ),
          ),
        ],
        const SizedBox(height: M360Spacing.sm),
        M360PrimaryButton(
          label: 'محفوظ کریں',
          isLoading: _saving,
          fullWidth: true,
          onPressed: _save,
        ),
        if (widget.existing != null) ...[
          const SizedBox(height: M360Spacing.xs),
          M360DangerButton(
            label: 'یہ سبق ختم کریں',
            fullWidth: true,
            onPressed: _saving ? null : _delete,
          ),
        ],
      ],
    ));
  }
}

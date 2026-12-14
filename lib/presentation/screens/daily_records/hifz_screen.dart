/// حفظ و ناظرہ اسکرین
/// Hifz/Nazira/Qaidah screen (Phase 13a): pick class + date, see who
/// is recorded, tap a student for the sabaq/sabqi/manzil entry form,
/// the 30-para tracker, and recent history.
///
/// Saves are direct idempotent upserts (see
/// daily_records_repository.dart for why this module is not on the
/// offline sync queue yet); failures surface the real error.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/models/daily_records.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/daily_records_provider.dart';
import '../../shell/shell_page_body.dart';
import '../students/student_dialogs.dart';
import '../../widgets/teacher_pin_gate.dart';
import 'daily_record_widgets.dart';

class HifzScreen extends ConsumerStatefulWidget {
  const HifzScreen({super.key});

  @override
  ConsumerState<HifzScreen> createState() => _HifzScreenState();
}

class _HifzScreenState extends ConsumerState<HifzScreen> {
  String? _classId;
  DateTime _date = recordToday();

  @override
  Widget build(BuildContext context) {
    final canSee = ref.watch(hasPermissionProvider(AppPermissions.viewHifz)) ||
        ref.watch(hasPermissionProvider(AppPermissions.recordHifz));
    final tenantId = ref.watch(currentTenantIdProvider);

    // Auto-select the first class once the list resolves.
    final classes = ref.watch(recordClassesProvider).valueOrNull;
    if (classes != null && classes.isNotEmpty) {
      if (_classId == null || !classes.any((c) => c.id == _classId)) {
        _classId = classes.first.id;
      }
    }

    return ShellPageBody(
      // Wave H (UI-H1): header + controls scroll away; the list
      // gets the full height instead of a pinned-header fraction.
      child: M360ScrollingHeaderPage(
        gutter: 0,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: M360Spacing.md),
              child: PageHeader(
                title: 'حفظ و ناظرہ',
                description: 'سبق، سبقی اور منزل کا روزانہ ریکارڈ',
              ),
            ),
            if (canSee && tenantId != null)
              ClassDateBar(
                classId: _classId,
                date: _date,
                onClassChanged: (v) => setState(() => _classId = v),
                onDateChanged: (d) => setState(() => _date = d),
              ),
          ],
        ),
        body: !canSee
            ? const M360EmptyState(
                icon: Icons.lock_outline,
                title: 'رسائی نہیں',
                description: 'آپ کو حفظ کا ریکارڈ دیکھنے کی اجازت نہیں ہے',
              )
            : tenantId == null
                ? const M360EmptyState(
                    icon: Icons.school_outlined,
                    title: 'کوئی مدرسہ منتخب نہیں',
                    description: 'پہلے مدرسہ منتخب کریں',
                  )
                : _roster(tenantId),
      ),
    );
  }

  Widget _roster(String tenantId) {
    final classId = _classId;
    if (classId == null) {
      return const M360EmptyState(
        icon: Icons.class_outlined,
        title: 'جماعت منتخب کریں',
        description: 'ریکارڈ دیکھنے کے لیے جماعت منتخب کریں',
      );
    }
    final params = DailyRecordParams(classId: classId, date: _date);
    final async = ref.watch(hifzDayProvider(params));
    return async.when(
      loading: () => const M360LoadingState(),
      error: (e, _) => M360ErrorState(
        message: 'ریکارڈ لوڈ نہیں ہو سکا',
        onRetry: () => ref.invalidate(hifzDayProvider(params)),
      ),
      data: (day) {
        if (day.students.isEmpty) {
          // Wave H3 first-run CTA: who may admit students can add
          // the first one from here; others get guidance only.
          final canCreate = ref.watch(
            hasPermissionProvider(AppPermissions.createStudents),
          );
          return M360EmptyState(
            icon: Icons.groups_outlined,
            title: 'اس جماعت میں کوئی طالب علم نہیں',
            description: canCreate
                ? 'پہلا طالب علم شامل کریں — فعال طلبہ یہاں نظر آئیں گے۔'
                : 'فعال طلبہ یہاں نظر آئیں گے۔ طالب علم شامل کرنے کی اجازت آپ کے پاس نہیں ہے۔',
            actionLabel: canCreate ? 'نیا طالب علم شامل کریں' : null,
            onAction: canCreate
                ? () => StudentDialogs.showNewAdmission(context, ref)
                : null,
          );
        }
        final recorded = day.records.length;
        return ListView(
          padding: const EdgeInsets.fromLTRB(
            M360Spacing.md,
            M360Spacing.sm,
            M360Spacing.md,
            M360Spacing.lg,
          ),
          children: [
            Text(
              'درج شدہ: $recorded از ${day.students.length}',
              style: AppTypography.labelLarge.copyWith(
                color: context.fg(AppColors.primary),
              ),
            ),
            const SizedBox(height: M360Spacing.sm),
            for (final student in day.students)
              _studentTile(tenantId, student, day.records[student.id]),
          ],
        );
      },
    );
  }

  Widget _studentTile(
      String tenantId, RecordStudent student, HifzDailyRecord? record) {
    final meta = record == null
        ? 'ابھی درج نہیں'
        : joinMeta([
            record.track.labelUr,
            if (record.sabaqPara != null) 'سبق پارہ ${record.sabaqPara}',
            if (record.sabaqGrade != null) record.sabaqGrade!.labelUr,
          ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: M360Card(
        padding: const EdgeInsets.all(M360Spacing.sm),
        child: InkWell(
          borderRadius: BorderRadius.circular(M360Radius.md),
          onTap: () async {
            await Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => HifzStudentPage(
                  tenantId: tenantId,
                  student: student,
                  date: _date,
                  existing: record,
                ),
              ),
            );
            if (mounted && _classId != null) {
              ref.invalidate(hifzDayProvider(
                  DailyRecordParams(classId: _classId!, date: _date)));
            }
          },
          child: RecordStudentHeader(
            student: student,
            trailing: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  record == null
                      ? Icons.radio_button_unchecked
                      : Icons.check_circle,
                  color: record == null
                      ? Theme.of(context).colorScheme.onSurfaceVariant
                      : context.fg(AppColors.present),
                ),
                Text(
                  meta,
                  style: AppTypography.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One student's hifz page: entry form for [date], 30-para tracker
/// with progress editing, and recent history.
class HifzStudentPage extends ConsumerStatefulWidget {
  const HifzStudentPage({
    super.key,
    required this.tenantId,
    required this.student,
    required this.date,
    this.existing,
  });

  final String tenantId;
  final RecordStudent student;
  final DateTime date;
  final HifzDailyRecord? existing;

  @override
  ConsumerState<HifzStudentPage> createState() => _HifzStudentPageState();
}

class _HifzStudentPageState extends ConsumerState<HifzStudentPage> {
  late HifzTrack _track;
  HifzGrade? _sabaqGrade;
  HifzGrade? _sabqiGrade;
  HifzGrade? _manzilGrade;
  bool _saving = false;
  bool _savingProgress = false;

  final _sabaqPara = TextEditingController();
  final _sabaqSurah = TextEditingController();
  final _sabaqFrom = TextEditingController();
  final _sabaqTo = TextEditingController();
  final _sabaqMistakes = TextEditingController();
  final _sabqiPara = TextEditingController();
  final _sabqiMistakes = TextEditingController();
  final _manzilPara = TextEditingController();
  final _manzilMistakes = TextEditingController();
  final _listener = TextEditingController();
  final _notes = TextEditingController();

  // UI-H4 dirty snapshots: entry form captured after seeding in
  // initState; progress form captured when its async seed lands.
  String _initialSnapshot = '';
  String? _progressSnapshot;

  String _snapshot() => [
        _track,
        _sabaqGrade,
        _sabqiGrade,
        _manzilGrade,
        _sabaqPara.text,
        _sabaqSurah.text,
        _sabaqFrom.text,
        _sabaqTo.text,
        _sabaqMistakes.text,
        _sabqiPara.text,
        _sabqiMistakes.text,
        _manzilPara.text,
        _manzilMistakes.text,
        _listener.text,
        _notes.text,
      ].join('|');

  String _progressSnapshotNow() => [
        _completedParas.text,
        _currentPara.text,
        _startedOn,
        _targetDate,
      ].join('|');

  bool get _isDirty =>
      _snapshot() != _initialSnapshot ||
      (_progressSnapshot != null &&
          _progressSnapshotNow() != _progressSnapshot);

  // Progress editing state, seeded once detail data arrives.
  bool _progressSeeded = false;
  final _completedParas = TextEditingController();
  final _currentPara = TextEditingController();
  DateTime? _startedOn;
  DateTime? _targetDate;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _track = e?.track ?? HifzTrack.hifz;
    _sabaqGrade = e?.sabaqGrade;
    _sabqiGrade = e?.sabqiGrade;
    _manzilGrade = e?.manzilGrade;
    void set(TextEditingController c, int? v) {
      if (v != null) c.text = '$v';
    }

    set(_sabaqPara, e?.sabaqPara);
    set(_sabaqSurah, e?.sabaqSurah);
    set(_sabaqFrom, e?.sabaqFromAyah);
    set(_sabaqTo, e?.sabaqToAyah);
    set(_sabaqMistakes, e?.sabaqMistakes);
    set(_sabqiPara, e?.sabqiPara);
    set(_sabqiMistakes, e?.sabqiMistakes);
    set(_manzilPara, e?.manzilPara);
    set(_manzilMistakes, e?.manzilMistakes);
    _listener.text = e?.listenerName ?? '';
    _notes.text = e?.notes ?? '';
    _initialSnapshot = _snapshot();
  }

  @override
  void dispose() {
    for (final c in [
      _sabaqPara,
      _sabaqSurah,
      _sabaqFrom,
      _sabaqTo,
      _sabaqMistakes,
      _sabqiPara,
      _sabqiMistakes,
      _manzilPara,
      _manzilMistakes,
      _listener,
      _notes,
      _completedParas,
      _currentPara,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  int? _parse(TextEditingController c) => int.tryParse(c.text.trim());

  String? _paraError(TextEditingController c) {
    final v = _parse(c);
    if (c.text.trim().isEmpty) return null;
    if (v == null || v < 1 || v > 30) return 'پارہ 1 سے 30 کے درمیان ہو';
    return null;
  }

  Future<void> _save(bool canRecord) async {
    if (!canRecord || _saving) return;
    for (final c in [_sabaqPara, _sabqiPara, _manzilPara]) {
      final err = _paraError(c);
      if (err != null) {
        showM360SnackBar(context, err, isError: true);
        return;
      }
    }
    // Phase 15c: teacher PIN attribution gate (no-op when off).
    final gate = await ensureTeacherPin(context, ref);
    if (!gate.proceed || !mounted) return;
    setState(() => _saving = true);
    try {
      await ref.read(dailyRecordsRepositoryProvider).saveHifzRecord(
            HifzDailyRecord(
              recordedBy: gate.attribution?.userId,
              tenantId: widget.tenantId,
              studentId: widget.student.id,
              recordDate: recordDateStr(widget.date),
              track: _track,
              sabaqPara: _parse(_sabaqPara),
              sabaqSurah: _parse(_sabaqSurah),
              sabaqFromAyah: _parse(_sabaqFrom),
              sabaqToAyah: _parse(_sabaqTo),
              sabaqMistakes: _parse(_sabaqMistakes),
              sabaqGrade: _sabaqGrade,
              sabqiPara: _parse(_sabqiPara),
              sabqiMistakes: _parse(_sabqiMistakes),
              sabqiGrade: _sabqiGrade,
              manzilPara: _parse(_manzilPara),
              manzilMistakes: _parse(_manzilMistakes),
              manzilGrade: _manzilGrade,
              listenerName:
                  _listener.text.trim().isEmpty ? null : _listener.text.trim(),
              notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
            ),
          );
      ref.invalidate(hifzStudentDetailProvider(widget.student.id));
      if (mounted) {
        showM360SnackBar(context, 'حفظ کا ریکارڈ محفوظ ہو گیا');
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        showM360SnackBar(
          context,
          'ریکارڈ محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveProgress(bool canRecord) async {
    if (!canRecord || _savingProgress) return;
    final completed = _parse(_completedParas) ?? 0;
    if (completed < 0 || completed > 30) {
      showM360SnackBar(context, 'مکمل پارے 0 سے 30 کے درمیان ہوں',
          isError: true);
      return;
    }
    final currentErr = _paraError(_currentPara);
    if (currentErr != null) {
      showM360SnackBar(context, currentErr, isError: true);
      return;
    }
    setState(() => _savingProgress = true);
    try {
      await ref.read(dailyRecordsRepositoryProvider).saveHifzProgress(
            StudentHifzProgress(
              tenantId: widget.tenantId,
              studentId: widget.student.id,
              track: _track,
              currentPara: _parse(_currentPara),
              completedParas: completed,
              startedOn: _startedOn,
              targetDate: _targetDate,
            ),
          );
      ref.invalidate(hifzStudentDetailProvider(widget.student.id));
      _progressSnapshot = _progressSnapshotNow();
      if (mounted) showM360SnackBar(context, 'پیش رفت محفوظ ہو گئی');
    } catch (e) {
      if (mounted) {
        showM360SnackBar(
          context,
          'پیش رفت محفوظ نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _savingProgress = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canRecord =
        ref.watch(hasPermissionProvider(AppPermissions.recordHifz));
    final detailAsync = ref.watch(hifzStudentDetailProvider(widget.student.id));

    return M360DirtyGuard(
        registryId: 'hifz-student',
        popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
        isDirty: () => _isDirty,
        dirtyListenable: Listenable.merge([
          _sabaqPara,
          _sabaqSurah,
          _sabaqFrom,
          _sabaqTo,
          _sabaqMistakes,
          _sabqiPara,
          _sabqiMistakes,
          _manzilPara,
          _manzilMistakes,
          _listener,
          _notes,
          _completedParas,
          _currentPara,
        ]),
        child: ShellPageBody(
          bottomNavigationBar: canRecord
              ? SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(M360Spacing.md),
                    child: M360PrimaryButton(
                      label: 'ریکارڈ محفوظ کریں',
                      isLoading: _saving,
                      fullWidth: true,
                      onPressed: () => _save(canRecord),
                    ),
                  ),
                )
              : null,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
                M360Spacing.md, 0, M360Spacing.md, M360Spacing.lg),
            children: [
              PageHeader(
                title: widget.student.name.isEmpty
                    ? 'حفظ کا ریکارڈ'
                    : widget.student.name,
                description: joinMeta([
                  if (widget.student.rollNo.isNotEmpty)
                    'رول نمبر ${widget.student.rollNo}',
                  urduLongDate(widget.date),
                ]),
              ),
              if (!canRecord)
                Padding(
                  padding: const EdgeInsets.only(bottom: M360Spacing.sm),
                  child: Text(
                    'آپ صرف ریکارڈ دیکھ سکتے ہیں — درج کرنے کی اجازت نہیں ہے',
                    style: AppTypography.bodyMedium.copyWith(
                      color: context.fg(AppColors.accentDark),
                    ),
                  ),
                ),
              _entryCard(canRecord),
              const SizedBox(height: M360Spacing.md),
              detailAsync.when(
                loading: () => const M360LoadingState(itemCount: 3),
                error: (e, _) => M360ErrorState(
                  message: 'پیش رفت اور پچھلا ریکارڈ لوڈ نہیں ہو سکا',
                  onRetry: () => ref
                      .invalidate(hifzStudentDetailProvider(widget.student.id)),
                ),
                data: (detail) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _trackerCard(detail.progress, canRecord),
                    const SizedBox(height: M360Spacing.md),
                    _historyCard(detail.history),
                  ],
                ),
              ),
            ],
          ),
        ));
  }

  Widget _entryCard(bool canRecord) {
    return M360Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('آج کا سبق', style: AppTypography.titleMedium),
          const SizedBox(height: M360Spacing.sm),
          RecordChoiceChips<HifzTrack>(
            choices: [
              for (final t in HifzTrack.values) RecordChoice(t, t.labelUr),
            ],
            selected: _track,
            allowClear: false,
            enabled: canRecord,
            onChanged: (v) => setState(() => _track = v ?? _track),
          ),
          const SizedBox(height: M360Spacing.md),
          _sectionTitle('سبق'),
          _numberRow([
            (_sabaqPara, 'پارہ'),
            (_sabaqSurah, 'سورہ نمبر'),
          ], canRecord),
          _numberRow([
            (_sabaqFrom, 'آیت سے'),
            (_sabaqTo, 'آیت تک'),
            (_sabaqMistakes, 'غلطیاں'),
          ], canRecord),
          _gradeChips(
              _sabaqGrade, (v) => setState(() => _sabaqGrade = v), canRecord),
          const SizedBox(height: M360Spacing.md),
          _sectionTitle('سبقی'),
          _numberRow([
            (_sabqiPara, 'پارہ'),
            (_sabqiMistakes, 'غلطیاں'),
          ], canRecord),
          _gradeChips(
              _sabqiGrade, (v) => setState(() => _sabqiGrade = v), canRecord),
          const SizedBox(height: M360Spacing.md),
          _sectionTitle('منزل'),
          _numberRow([
            (_manzilPara, 'پارہ'),
            (_manzilMistakes, 'غلطیاں'),
          ], canRecord),
          _gradeChips(
              _manzilGrade, (v) => setState(() => _manzilGrade = v), canRecord),
          const SizedBox(height: M360Spacing.md),
          M360TextField(
            label: 'سننے والے کا نام',
            controller: _listener,
            enabled: canRecord,
          ),
          const SizedBox(height: M360Spacing.sm),
          M360TextField(
            label: 'نوٹ',
            controller: _notes,
            enabled: canRecord,
            maxLines: 2,
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title) => Padding(
        padding: const EdgeInsets.only(bottom: M360Spacing.xs),
        child: Text(
          title,
          style: AppTypography.labelLarge.copyWith(
            color: context.fg(AppColors.primary),
          ),
        ),
      );

  Widget _numberRow(
      List<(TextEditingController, String)> fields, bool enabled) {
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < fields.length; i++) ...[
            if (i > 0) const SizedBox(width: M360Spacing.sm),
            Expanded(
              child: M360TextField(
                label: fields[i].$2,
                controller: fields[i].$1,
                enabled: enabled,
                keyboardType: TextInputType.number,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _gradeChips(
      HifzGrade? value, ValueChanged<HifzGrade?> onChanged, bool enabled) {
    return RecordChoiceChips<HifzGrade>(
      choices: [
        for (final g in HifzGrade.values) RecordChoice(g, g.labelUr),
      ],
      selected: value,
      enabled: enabled,
      onChanged: onChanged,
    );
  }

  Widget _trackerCard(StudentHifzProgress? progress, bool canRecord) {
    if (!_progressSeeded) {
      _progressSeeded = true;
      _completedParas.text = '${progress?.completedParas ?? 0}';
      if (progress?.currentPara != null) {
        _currentPara.text = '${progress!.currentPara}';
      }
      _startedOn = progress?.startedOn;
      _targetDate = progress?.targetDate;
      _progressSnapshot = _progressSnapshotNow();
    }
    final completed = progress?.completedParas ?? 0;
    final projected = progress?.projectedCompletion();
    return M360Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('30 پاروں کی پیش رفت', style: AppTypography.titleMedium),
          const SizedBox(height: M360Spacing.xs),
          Text(
            joinMeta([
              'مکمل پارے: $completed از 30',
              if (progress?.currentPara != null)
                'جاری پارہ: ${progress!.currentPara}',
              if (progress?.startedOn != null)
                'آغاز: ${urduLongDate(progress!.startedOn!)}',
              if (progress?.targetDate != null)
                'ہدف: ${urduLongDate(progress!.targetDate!)}',
              if (projected != null)
                'اندازاً تکمیل: ${urduLongDate(projected)}',
            ]),
            style: AppTypography.bodyMedium,
          ),
          const SizedBox(height: M360Spacing.sm),
          ParaTrackerGrid(
            completedParas: completed,
            currentPara: progress?.currentPara,
          ),
          if (canRecord) ...[
            const SizedBox(height: M360Spacing.md),
            _numberRow([
              (_completedParas, 'مکمل پارے'),
              (_currentPara, 'جاری پارہ'),
            ], true),
            Row(
              children: [
                Expanded(
                  child: M360DatePicker(
                    label: 'آغاز کی تاریخ',
                    value: _startedOn,
                    formatter: urduLongDate,
                    firstDate: DateTime(2000),
                    lastDate: recordToday(),
                    onChanged: (d) => setState(() => _startedOn = d),
                  ),
                ),
                const SizedBox(width: M360Spacing.sm),
                Expanded(
                  child: M360DatePicker(
                    label: 'ہدف کی تاریخ',
                    value: _targetDate,
                    formatter: urduLongDate,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                    onChanged: (d) => setState(() => _targetDate = d),
                  ),
                ),
              ],
            ),
            const SizedBox(height: M360Spacing.sm),
            M360SecondaryButton(
              label: 'پیش رفت محفوظ کریں',
              isLoading: _savingProgress,
              fullWidth: true,
              onPressed: () => _saveProgress(canRecord),
            ),
          ],
        ],
      ),
    );
  }

  Widget _historyCard(List<HifzDailyRecord> history) {
    return M360Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('پچھلا ریکارڈ', style: AppTypography.titleMedium),
          const SizedBox(height: M360Spacing.sm),
          if (history.isEmpty)
            Text(
              'ابھی کوئی ریکارڈ نہیں',
              style: AppTypography.bodyMedium.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            )
          else
            for (final r in history)
              Padding(
                padding: const EdgeInsets.only(bottom: M360Spacing.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        joinMeta([
                          r.track.labelUr,
                          if (r.sabaqPara != null) 'سبق پارہ ${r.sabaqPara}',
                          if (r.sabqiPara != null) 'سبقی پارہ ${r.sabqiPara}',
                          if (r.manzilPara != null) 'منزل پارہ ${r.manzilPara}',
                          if (r.sabaqGrade != null) r.sabaqGrade!.labelUr,
                        ]),
                        style: AppTypography.bodyMedium,
                      ),
                    ),
                    Text(
                      r.recordDate,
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

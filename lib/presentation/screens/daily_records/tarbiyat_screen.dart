/// تربیت اسکرین
/// Tarbiyat chart screen (Phase 13a): pick class + date, tap a
/// student, score akhlaq/aadab/routine (1–5) with activities, goal
/// and notes. Saves are direct idempotent upserts; failures surface
/// the real error.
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
import '../../widgets/teacher_pin_gate.dart';
import 'daily_record_widgets.dart';

class TarbiyatScreen extends ConsumerStatefulWidget {
  const TarbiyatScreen({super.key});

  @override
  ConsumerState<TarbiyatScreen> createState() => _TarbiyatScreenState();
}

class _TarbiyatScreenState extends ConsumerState<TarbiyatScreen> {
  String? _classId;
  DateTime _date = recordToday();

  @override
  Widget build(BuildContext context) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewTarbiyat)) ||
            ref.watch(hasPermissionProvider(AppPermissions.recordTarbiyat));
    final tenantId = ref.watch(currentTenantIdProvider);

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
                title: 'تربیت',
                description: 'اخلاق، آداب اور روزمرہ معمول کا چارٹ',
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
                description: 'آپ کو تربیت کا ریکارڈ دیکھنے کی اجازت نہیں ہے',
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
    final async = ref.watch(tarbiyatDayProvider(params));
    return async.when(
      loading: () => const M360LoadingState(),
      error: (e, _) => M360ErrorState(
        message: 'ریکارڈ لوڈ نہیں ہو سکا',
        onRetry: () => ref.invalidate(tarbiyatDayProvider(params)),
      ),
      data: (day) {
        if (day.students.isEmpty) {
          return const M360EmptyState(
            icon: Icons.groups_outlined,
            title: 'اس جماعت میں کوئی طالب علم نہیں',
            description: 'فعال طلبہ یہاں نظر آئیں گے',
          );
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.lg),
          children: [
            Text(
              'درج شدہ: ${day.records.length} از ${day.students.length}',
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
      String tenantId, RecordStudent student, TarbiyatDailyRecord? record) {
    final meta = record == null
        ? 'ابھی درج نہیں'
        : joinMeta([
            if (record.akhlaq != null) 'اخلاق ${record.akhlaq}/5',
            if (record.aadab != null) 'آداب ${record.aadab}/5',
            if (record.routine != null) 'معمول ${record.routine}/5',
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
                builder: (_) => TarbiyatStudentPage(
                  tenantId: tenantId,
                  student: student,
                  date: _date,
                  existing: record,
                ),
              ),
            );
            if (mounted && _classId != null) {
              ref.invalidate(tarbiyatDayProvider(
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

/// One student's tarbiyat entry form for a day.
class TarbiyatStudentPage extends ConsumerStatefulWidget {
  const TarbiyatStudentPage({
    super.key,
    required this.tenantId,
    required this.student,
    required this.date,
    this.existing,
  });

  final String tenantId;
  final RecordStudent student;
  final DateTime date;
  final TarbiyatDailyRecord? existing;

  @override
  ConsumerState<TarbiyatStudentPage> createState() =>
      _TarbiyatStudentPageState();
}

class _TarbiyatStudentPageState extends ConsumerState<TarbiyatStudentPage> {
  int? _akhlaq;
  int? _aadab;
  int? _routine;
  bool _saving = false;

  final _activities = TextEditingController();
  final _goal = TextEditingController();
  final _notes = TextEditingController();

  // UI-H4 dirty snapshot, captured after seeding in initState.
  String _initialSnapshot = '';

  String _snapshot() => [
        _akhlaq,
        _aadab,
        _routine,
        _activities.text,
        _goal.text,
        _notes.text,
      ].join('|');

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _akhlaq = e?.akhlaq;
    _aadab = e?.aadab;
    _routine = e?.routine;
    _activities.text = e?.activities ?? '';
    _goal.text = e?.goal ?? '';
    _notes.text = e?.notes ?? '';
    _initialSnapshot = _snapshot();
  }

  @override
  void dispose() {
    _activities.dispose();
    _goal.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    // Phase 15c: teacher PIN attribution gate (no-op when off).
    final gate = await ensureTeacherPin(context, ref);
    if (!gate.proceed || !mounted) return;
    setState(() => _saving = true);
    try {
      await ref.read(dailyRecordsRepositoryProvider).saveTarbiyatRecord(
            TarbiyatDailyRecord(
              recordedBy: gate.attribution?.userId,
              tenantId: widget.tenantId,
              studentId: widget.student.id,
              recordDate: recordDateStr(widget.date),
              akhlaq: _akhlaq,
              aadab: _aadab,
              routine: _routine,
              activities: _activities.text.trim().isEmpty
                  ? null
                  : _activities.text.trim(),
              goal: _goal.text.trim().isEmpty ? null : _goal.text.trim(),
              notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
            ),
          );
      if (mounted) {
        showM360SnackBar(context, 'تربیت کا ریکارڈ محفوظ ہو گیا');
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

  @override
  Widget build(BuildContext context) {
    final canRecord =
        ref.watch(hasPermissionProvider(AppPermissions.recordTarbiyat));
    return M360DirtyGuard(
        registryId: 'tarbiyat-student',
        popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
        isDirty: () => _snapshot() != _initialSnapshot,
        dirtyListenable: Listenable.merge([_activities, _goal, _notes]),
        child: ShellPageBody(
          bottomNavigationBar: canRecord
              ? SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(M360Spacing.md),
                    child: M360PrimaryButton(
                      label: 'ریکارڈ محفوظ کریں',
                      isLoading: _saving,
                      fullWidth: true,
                      onPressed: _save,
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
                    ? 'تربیت کا ریکارڈ'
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
              M360Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ScoreSelector(
                      label: 'اخلاق',
                      value: _akhlaq,
                      enabled: canRecord,
                      onChanged: (v) => setState(() => _akhlaq = v),
                    ),
                    const SizedBox(height: M360Spacing.md),
                    ScoreSelector(
                      label: 'آداب',
                      value: _aadab,
                      enabled: canRecord,
                      onChanged: (v) => setState(() => _aadab = v),
                    ),
                    const SizedBox(height: M360Spacing.md),
                    ScoreSelector(
                      label: 'روزمرہ معمول',
                      value: _routine,
                      enabled: canRecord,
                      onChanged: (v) => setState(() => _routine = v),
                    ),
                    const SizedBox(height: M360Spacing.md),
                    M360TextField(
                      label: 'اسلامی سرگرمیاں',
                      controller: _activities,
                      enabled: canRecord,
                      maxLines: 2,
                    ),
                    const SizedBox(height: M360Spacing.sm),
                    M360TextField(
                      label: 'طالب علم کا ہدف',
                      controller: _goal,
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
              ),
            ],
          ),
        ));
  }
}

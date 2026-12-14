/// نماز اسکرین
/// Namaz tracker screen (Phase 13a), built for ustaz speed: pick the
/// prayer being marked, tap each student's status (مسجد/گھر/قضا/چھوٹی),
/// or apply one status to the whole class, then save once. Edits are
/// sparse overrides merged over the loaded records; the save is a
/// single bulk idempotent upsert.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/models/daily_records.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/daily_records_provider.dart';
import '../../shell/shell_page_body.dart';
import '../../widgets/teacher_pin_gate.dart';
import 'daily_record_widgets.dart';

class NamazScreen extends ConsumerStatefulWidget {
  const NamazScreen({super.key});

  @override
  ConsumerState<NamazScreen> createState() => _NamazScreenState();
}

class _NamazScreenState extends ConsumerState<NamazScreen> {
  String? _classId;
  DateTime _date = recordToday();
  Prayer _prayer = Prayer.fajr;
  bool _saving = false;

  /// Sparse edits: studentId → draft record (merged over loaded).
  Map<String, NamazDailyRecord> _edits = {};
  String _editsKey = '';

  NamazDailyRecord _effective(
      String tenantId, RecordStudent s, Map<String, NamazDailyRecord> base) {
    return _edits[s.id] ??
        base[s.id] ??
        NamazDailyRecord(
          tenantId: tenantId,
          studentId: s.id,
          recordDate: recordDateStr(_date),
        );
  }

  void _setStatus(String tenantId, RecordStudent s,
      Map<String, NamazDailyRecord> base, NamazStatus? status) {
    final current = _effective(tenantId, s, base);
    setState(() {
      _edits = {
        ..._edits,
        s.id: current.copyWith(
          prayers: {...current.prayers, _prayer: status},
        ),
      };
    });
  }

  void _bulk(String tenantId, List<RecordStudent> students,
      Map<String, NamazDailyRecord> base, NamazStatus status) {
    setState(() {
      _edits = {
        for (final s in students)
          s.id: _effective(tenantId, s, base).copyWith(
            prayers: {
              ..._effective(tenantId, s, base).prayers,
              _prayer: status,
            },
          ),
      };
    });
  }

  Future<void> _save() async {
    if (_edits.isEmpty || _saving) return;
    // Phase 15c: teacher PIN attribution gate (no-op when off).
    final gate = await ensureTeacherPin(context, ref);
    if (!gate.proceed || !mounted) return;
    setState(() => _saving = true);
    try {
      await ref.read(dailyRecordsRepositoryProvider).saveNamazRecords([
        for (final r in _edits.values)
          gate.attribution?.userId == null
              ? r
              : r.copyWith(recordedBy: gate.attribution!.userId),
      ]);
      if (mounted) {
        showM360SnackBar(context, 'نماز کا ریکارڈ محفوظ ہو گیا');
        setState(() => _edits = {});
        if (_classId != null) {
          ref.invalidate(namazDayProvider(
              DailyRecordParams(classId: _classId!, date: _date)));
        }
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
    final canSee = ref.watch(hasPermissionProvider(AppPermissions.viewNamaz)) ||
        ref.watch(hasPermissionProvider(AppPermissions.recordNamaz));
    final canRecord =
        ref.watch(hasPermissionProvider(AppPermissions.recordNamaz));
    final tenantId = ref.watch(currentTenantIdProvider);

    final classes = ref.watch(recordClassesProvider).valueOrNull;
    if (classes != null && classes.isNotEmpty) {
      if (_classId == null || !classes.any((c) => c.id == _classId)) {
        _classId = classes.first.id;
      }
    }
    final editsKey = '${_classId ?? ''}|${recordDateStr(_date)}';
    if (_editsKey != editsKey) {
      _editsKey = editsKey;
      _edits = {};
    }

    return M360DirtyGuard(
        registryId: 'namaz',
        isDirty: () => _edits.isNotEmpty,
        onDiscard: () => setState(() => _edits = {}),
        popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
        child: ShellPageBody(
          bottomNavigationBar: canRecord && _edits.isNotEmpty
              ? SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(M360Spacing.md),
                    child: M360PrimaryButton(
                      label: 'ریکارڈ محفوظ کریں (${_edits.length} طلبہ)',
                      isLoading: _saving,
                      fullWidth: true,
                      onPressed: _save,
                    ),
                  ),
                )
              : null,
          // Wave H (UI-H1): header + controls scroll away; the
          // roster gets the full height.
          child: M360ScrollingHeaderPage(
            gutter: 0,
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: M360Spacing.md),
                  child: PageHeader(
                    title: 'نماز',
                    description: 'پانچ نمازوں کا روزانہ ریکارڈ',
                  ),
                ),
                if (canSee && tenantId != null)
                  ClassDateBar(
                    classId: _classId,
                    date: _date,
                    // UI-H4: switching class/date drops unsaved marks —
                    // ask first instead of losing them silently.
                    onClassChanged: (v) async {
                      if (v == _classId) return;
                      if (_edits.isNotEmpty &&
                          !await showM360DiscardDialog(context)) {
                        if (mounted) setState(() {});
                        return;
                      }
                      if (mounted) {
                        setState(() {
                          _edits = {};
                          _classId = v;
                        });
                      }
                    },
                    onDateChanged: (d) async {
                      if (d == _date) return;
                      if (_edits.isNotEmpty &&
                          !await showM360DiscardDialog(context)) {
                        if (mounted) setState(() {});
                        return;
                      }
                      if (mounted) {
                        setState(() {
                          _edits = {};
                          _date = d;
                        });
                      }
                    },
                  ),
              ],
            ),
            body: !canSee
                ? const M360EmptyState(
                    icon: Icons.lock_outline,
                    title: 'رسائی نہیں',
                    description: 'آپ کو نماز کا ریکارڈ دیکھنے کی اجازت نہیں ہے',
                  )
                : tenantId == null
                    ? const M360EmptyState(
                        icon: Icons.school_outlined,
                        title: 'کوئی مدرسہ منتخب نہیں',
                        description: 'پہلے مدرسہ منتخب کریں',
                      )
                    : _body(tenantId, canRecord),
          ),
        ));
  }

  Widget _body(String tenantId, bool canRecord) {
    final classId = _classId;
    if (classId == null) {
      return const M360EmptyState(
        icon: Icons.class_outlined,
        title: 'جماعت منتخب کریں',
        description: 'ریکارڈ دیکھنے کے لیے جماعت منتخب کریں',
      );
    }
    final params = DailyRecordParams(classId: classId, date: _date);
    final async = ref.watch(namazDayProvider(params));
    return async.when(
      loading: () => const M360LoadingState(),
      error: (e, _) => M360ErrorState(
        message: 'ریکارڈ لوڈ نہیں ہو سکا',
        onRetry: () => ref.invalidate(namazDayProvider(params)),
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
            // Which prayer is being marked.
            RecordChoiceChips<Prayer>(
              choices: [
                for (final p in Prayer.values) RecordChoice(p, p.labelUr),
              ],
              selected: _prayer,
              allowClear: false,
              onChanged: (v) => setState(() => _prayer = v ?? _prayer),
            ),
            if (canRecord) ...[
              const SizedBox(height: M360Spacing.sm),
              Wrap(
                spacing: M360Spacing.xs,
                runSpacing: M360Spacing.xs,
                children: [
                  Text('سب کو:', style: AppTypography.labelLarge),
                  for (final status in NamazStatus.values)
                    M360SecondaryButton(
                      label: status.labelUr,
                      onPressed: () =>
                          _bulk(tenantId, day.students, day.records, status),
                    ),
                ],
              ),
            ],
            const SizedBox(height: M360Spacing.sm),
            for (final student in day.students)
              _studentCard(tenantId, student, day.records, canRecord),
          ],
        );
      },
    );
  }

  Widget _studentCard(String tenantId, RecordStudent student,
      Map<String, NamazDailyRecord> base, bool canRecord) {
    final record = _effective(tenantId, student, base);
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: M360Card(
        padding: const EdgeInsets.all(M360Spacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            RecordStudentHeader(
              student: student,
              trailing: Text(
                '${record.markedCount}/5',
                style: AppTypography.labelLarge.copyWith(
                  color: context.fg(AppColors.primary),
                ),
              ),
            ),
            const SizedBox(height: M360Spacing.xs),
            RecordChoiceChips<NamazStatus>(
              choices: [
                for (final s in NamazStatus.values)
                  RecordChoice(s, s.labelUr, color: _statusColor(s)),
              ],
              selected: record.statusOf(_prayer),
              enabled: canRecord,
              onChanged: (v) => _setStatus(tenantId, student, base, v),
            ),
            const SizedBox(height: M360Spacing.xs),
            Wrap(
              spacing: M360Spacing.md,
              children: [
                _toggle(
                  'سنتیں',
                  record.sunnahDone ?? false,
                  canRecord
                      ? (v) => setState(() {
                            _edits = {
                              ..._edits,
                              student.id: record.copyWith(sunnahDone: v),
                            };
                          })
                      : null,
                ),
                _toggle(
                  'نوافل',
                  record.nawafilDone ?? false,
                  canRecord
                      ? (v) => setState(() {
                            _edits = {
                              ..._edits,
                              student.id: record.copyWith(nawafilDone: v),
                            };
                          })
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggle(String label, bool value, ValueChanged<bool>? onChanged) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: AppTypography.labelLarge),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }

  Color _statusColor(NamazStatus s) => switch (s) {
        NamazStatus.masjid => AppColors.present,
        NamazStatus.home => AppColors.late,
        NamazStatus.qada => AppColors.leave,
        NamazStatus.missed => AppColors.absent,
      };
}

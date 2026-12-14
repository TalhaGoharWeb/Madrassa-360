/// نظام الاوقات — مرکزی اسکرین
/// Timetable home (Phase 15a): class picker + day tabs (today
/// highlighted) + period rows readable at 360px — a full week
/// grid would crush Nastaleeq cells, so one day shows at a time
/// and the printed PDF carries the whole week. «میرا شیڈول»
/// shows the signed-in teacher's own periods. Editing needs
/// timetable.manage; viewing needs timetable.view (manage also
/// opens it). Editing requires connectivity (migration 075).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:printing/printing.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/reports/documents/timetable_document.dart';
import '../../../core/reports/report_branding.dart';
import '../../../core/reports/urdu_pdf.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../data/local/database_provider.dart';
import '../../../data/models/daily_records.dart';
import '../../../data/models/timetable.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/timetable_provider.dart';
import '../../shell/shell_page_body.dart';
import 'timetable_editor.dart';

class TimetableScreen extends ConsumerStatefulWidget {
  const TimetableScreen({super.key});

  @override
  ConsumerState<TimetableScreen> createState() => _TimetableScreenState();
}

class _TimetableScreenState extends ConsumerState<TimetableScreen> {
  String? _classId;
  int _weekday = DateTime.now().weekday;
  bool _mySchedule = false;

  @override
  Widget build(BuildContext context) {
    final canSee =
        ref.watch(hasPermissionProvider(AppPermissions.viewTimetable)) ||
            ref.watch(hasPermissionProvider(AppPermissions.manageTimetable));
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageTimetable));
    final tenantId = ref.watch(currentTenantIdProvider);

    final classes = ref.watch(timetableClassesProvider).valueOrNull;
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
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
              child: PageHeader(
                title: 'نظام الاوقات',
                description: 'جماعتوں کا روزانہ نظام',
                actions: [
                  if (canManage && tenantId != null)
                    M360SecondaryButton(
                      label: 'پیریڈ ترتیب',
                      icon: Icons.schedule_outlined,
                      onPressed: () async {
                        await Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) =>
                                TimetablePeriodsScreen(tenantId: tenantId),
                          ),
                        );
                        if (mounted) _invalidateAll();
                      },
                    ),
                ],
              ),
            ),
            if (canSee && tenantId != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    M360Spacing.md, M360Spacing.xs, M360Spacing.md, 0),
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('جماعت کا نظام')),
                    ButtonSegment(value: true, label: Text('میرا شیڈول')),
                  ],
                  selected: {_mySchedule},
                  onSelectionChanged: (s) =>
                      setState(() => _mySchedule = s.first),
                ),
              ),
          ],
        ),
        body: !canSee
            ? const M360EmptyState(
                icon: Icons.lock_outline,
                title: 'رسائی نہیں',
                description: 'آپ کو نظام الاوقات دیکھنے کی اجازت نہیں ہے',
              )
            : tenantId == null
                ? const M360EmptyState(
                    icon: Icons.school_outlined,
                    title: 'کوئی مدرسہ منتخب نہیں',
                    description: 'پہلے مدرسہ منتخب کریں',
                  )
                : _mySchedule
                    ? _myScheduleBody()
                    : _classBody(tenantId, canManage),
      ),
    );
  }

  void _invalidateAll() {
    ref.invalidate(timetablePeriodsProvider);
    ref.invalidate(timetableAllEntriesProvider);
    ref.invalidate(myTimetableProvider);
    if (_classId != null) {
      ref.invalidate(timetableClassEntriesProvider(_classId!));
    }
  }

  // ── جماعت کا نظام ──────────────────────────────────────────

  Widget _classBody(String tenantId, bool canManage) {
    final classesAsync = ref.watch(timetableClassesProvider);
    final periodsAsync = ref.watch(timetablePeriodsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
          child: classesAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(M360Spacing.sm),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => M360ErrorState(
              message: 'جماعتوں کی فہرست لوڈ نہیں ہو سکی',
              onRetry: () => ref.invalidate(timetableClassesProvider),
            ),
            data: (classes) {
              if (classes.isEmpty) {
                return Text(
                  'کوئی جماعت موجود نہیں — پہلے درجہ اور جماعت بنائیں',
                  style: AppTypography.bodyMedium,
                );
              }
              final value =
                  classes.any((c) => c.id == _classId) ? _classId : null;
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
                onChanged: (v) => setState(() => _classId = v),
              );
            },
          ),
        ),
        _dayTabs(),
        Expanded(
          child: periodsAsync.when(
            loading: () => const M360LoadingState(),
            error: (e, _) => M360ErrorState(
              message: 'نظام الاوقات لوڈ نہیں ہو سکا',
              onRetry: () => ref.invalidate(timetablePeriodsProvider),
            ),
            data: (periods) {
              if (periods.isEmpty) {
                return M360EmptyState(
                  icon: Icons.schedule_outlined,
                  title: 'ابھی پیریڈ ترتیب نہیں دیے گئے',
                  description: canManage
                      ? '«پیریڈ ترتیب» سے دن کے پیریڈ بنائیں، پھر اسباق بھریں'
                      : 'ناظم تعلیمات ابھی پیریڈ ترتیب دیں گے',
                );
              }
              if (_classId == null) {
                return const M360EmptyState(
                  icon: Icons.class_outlined,
                  title: 'جماعت منتخب کریں',
                  description: 'نظام الاوقات دیکھنے کے لیے جماعت منتخب کریں',
                );
              }
              return _periodList(tenantId, canManage, periods);
            },
          ),
        ),
      ],
    );
  }

  Widget _dayTabs() {
    final today = DateTime.now().weekday;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
      child: Row(
        children: [
          for (final d in timetableWeekdayOrder)
            Padding(
              padding: const EdgeInsets.only(left: M360Spacing.xs),
              child: ChoiceChip(
                label: Text(
                  d == today
                      ? '${timetableWeekdayUrdu[d]} (آج)'
                      : timetableWeekdayUrdu[d]!,
                ),
                selected: _weekday == d,
                onSelected: (_) => setState(() => _weekday = d),
              ),
            ),
        ],
      ),
    );
  }

  Widget _periodList(
    String tenantId,
    bool canManage,
    List<TimetablePeriod> periods,
  ) {
    final classId = _classId!;
    final entriesAsync = ref.watch(timetableClassEntriesProvider(classId));
    return entriesAsync.when(
      loading: () => const M360LoadingState(),
      error: (e, _) => M360ErrorState(
        message: 'اسباق لوڈ نہیں ہو سکے',
        onRetry: () => ref.invalidate(timetableClassEntriesProvider(classId)),
      ),
      data: (entries) {
        final grid = timetableGrid(entries);
        final classes =
            ref.watch(timetableClassesProvider).valueOrNull ?? const [];
        RecordClass? cls;
        for (final c in classes) {
          if (c.id == classId) cls = c;
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.lg),
          children: [
            for (final p in periods)
              _periodRow(
                  tenantId, canManage, cls, p, grid['${p.id}|$_weekday']),
            const SizedBox(height: M360Spacing.sm),
            Wrap(
              spacing: M360Spacing.xs,
              runSpacing: M360Spacing.xs,
              children: [
                M360SecondaryButton(
                  label: 'پرنٹ / شیئر',
                  icon: Icons.print_outlined,
                  onPressed: cls == null
                      ? null
                      : () => _print(tenantId, cls!, periods, entries),
                ),
                if (canManage) ...[
                  M360SecondaryButton(
                    label: 'دن نقل کریں',
                    icon: Icons.copy_outlined,
                    onPressed: () => _copyDay(tenantId, entries),
                  ),
                  M360SecondaryButton(
                    label: 'جماعت نقل کریں',
                    icon: Icons.content_copy_outlined,
                    onPressed: () => _copyClass(tenantId, entries, classes),
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _periodRow(
    String tenantId,
    bool canManage,
    RecordClass? cls,
    TimetablePeriod period,
    TimetableEntry? entry,
  ) {
    final isToday = _weekday == DateTime.now().weekday;
    final now = DateTime.now();
    final state =
        isToday ? timetableSlotState(period, now.hour * 60 + now.minute) : null;
    final highlight = state == TimetableSlotState.now;
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 104,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(period.name, style: AppTypography.titleSmall),
              Text(
                period.timeRangeLabel,
                style: AppTypography.bodySmall.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (highlight)
                Text(
                  'ابھی جاری ہے',
                  style: AppTypography.labelMedium.copyWith(
                    color: context.fg(AppColors.primary),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: M360Spacing.sm),
        Expanded(
          child: period.isBreak
              ? Text(
                  'وقفہ',
                  style: AppTypography.bodyMedium.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                )
              : entry == null
                  ? Text(
                      canManage
                          ? 'سبق شامل کرنے کے لیے چھوئیں'
                          : 'کوئی سبق نہیں',
                      style: AppTypography.bodyMedium.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(entry.subject, style: AppTypography.titleSmall),
                        if (joinMeta([
                          entry.teacherName,
                          if (entry.room != null &&
                              entry.room!.trim().isNotEmpty)
                            'کمرہ ${entry.room!.trim()}',
                        ]).isNotEmpty)
                          Text(
                            joinMeta([
                              entry.teacherName,
                              if (entry.room != null &&
                                  entry.room!.trim().isNotEmpty)
                                'کمرہ ${entry.room!.trim()}',
                            ]),
                            style: AppTypography.bodySmall.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: canManage && !period.isBreak
          ? M360TappableCard(
              onTap: () => _editCell(tenantId, cls, period, entry),
              child: content,
            )
          : M360Card(child: content),
    );
  }

  Future<void> _editCell(
    String tenantId,
    RecordClass? cls,
    TimetablePeriod period,
    TimetableEntry? entry,
  ) async {
    final allEntries =
        await ref.read(timetableAllEntriesProvider.future).catchError(
              (_) => const <TimetableEntry>[],
            );
    final classes = ref.read(timetableClassesProvider).valueOrNull ?? const [];
    final periods = ref.read(timetablePeriodsProvider).valueOrNull ?? const [];
    if (!mounted) return;
    final changed = await showTimetableCellEditor(
      context,
      tenantId: tenantId,
      classId: _classId!,
      className: cls?.name ?? '',
      period: period,
      weekday: _weekday,
      existing: entry,
      allEntries: allEntries,
      classNames: {for (final c in classes) c.id: c.name},
      periodNames: {for (final p in periods) p.id: p.name},
    );
    if (changed == true && mounted) {
      _invalidateAll();
      showM360SnackBar(context, 'نظام الاوقات محفوظ ہو گیا');
    }
  }

  Future<void> _copyDay(String tenantId, List<TimetableEntry> entries) async {
    final source = entries.where((e) => e.weekday == _weekday).toList();
    if (source.isEmpty) {
      showM360SnackBar(context, 'اس دن کوئی سبق نہیں — نقل کرنے کو کچھ نہیں',
          isError: true);
      return;
    }
    var target = timetableWeekdayOrder.firstWhere((d) => d != _weekday);
    final ok = await showM360Dialog<bool>(
      context,
      title: 'دن نقل کریں',
      content: StatefulBuilder(
        builder: (context, setLocal) => M360GuardedForm(
          controllers: const [],
          extraSnapshot: () => target.toString(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${timetableWeekdayUrdu[_weekday]} کے ${source.length} اسباق منتخب دن پر نقل ہوں گے۔ اس دن کے موجودہ اسباق بدل جائیں گے۔',
                textDirection: TextDirection.rtl,
              ),
              const SizedBox(height: M360Spacing.sm),
              M360Dropdown<int>(
                label: 'کس دن پر نقل کریں؟',
                value: target,
                items: [
                  for (final d in timetableWeekdayOrder)
                    if (d != _weekday)
                      M360DropdownItem(
                          value: d, label: timetableWeekdayUrdu[d]!),
                ],
                onChanged: (v) => setLocal(() => target = v ?? target),
              ),
            ],
          ),
        ),
      ),
      actions: [
        M360SecondaryButton(
          label: 'نہیں',
          onPressed: () => Navigator.of(context).maybePop(false),
        ),
        M360PrimaryButton(
          label: 'نقل کریں',
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(timetableRepositoryProvider).saveEntries([
        for (final e in source)
          TimetableEntry(
            id: '',
            tenantId: tenantId,
            classId: e.classId,
            periodId: e.periodId,
            weekday: target,
            subject: e.subject,
            teacherId: e.teacherId,
            room: e.room,
          ),
      ]);
      _invalidateAll();
      if (mounted) showM360SnackBar(context, 'اسباق نقل ہو گئے');
    } catch (e) {
      if (mounted) {
        showM360SnackBar(
          context,
          timetableServerClashMessage(e) ??
              'نقل نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          isError: true,
        );
      }
    }
  }

  Future<void> _copyClass(
    String tenantId,
    List<TimetableEntry> entries,
    List<RecordClass> classes,
  ) async {
    if (entries.isEmpty) {
      showM360SnackBar(
          context, 'اس جماعت کا نظام خالی ہے — نقل کرنے کو کچھ نہیں',
          isError: true);
      return;
    }
    final others = classes.where((c) => c.id != _classId).toList();
    if (others.isEmpty) {
      showM360SnackBar(context, 'کوئی دوسری جماعت موجود نہیں', isError: true);
      return;
    }
    var target = others.first.id;
    final ok = await showM360Dialog<bool>(
      context,
      title: 'جماعت نقل کریں',
      content: StatefulBuilder(
        builder: (context, setLocal) => M360GuardedForm(
          controllers: const [],
          extraSnapshot: () => target,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'پورے ہفتے کے اسباق منتخب جماعت پر نقل ہوں گے۔ استاد اور کمرہ بھی ساتھ جائیں گے — ٹکراؤ ہوا تو نقل رک جائے گی اور وجہ بتائی جائے گی۔',
                textDirection: TextDirection.rtl,
              ),
              const SizedBox(height: M360Spacing.sm),
              M360Dropdown<String>(
                label: 'کس جماعت پر نقل کریں؟',
                value: target,
                items: [
                  for (final c in others)
                    M360DropdownItem(value: c.id, label: c.name),
                ],
                onChanged: (v) => setLocal(() => target = v ?? target),
              ),
            ],
          ),
        ),
      ),
      actions: [
        M360SecondaryButton(
          label: 'نہیں',
          onPressed: () => Navigator.of(context).maybePop(false),
        ),
        M360PrimaryButton(
          label: 'نقل کریں',
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(timetableRepositoryProvider).saveEntries([
        for (final e in entries)
          TimetableEntry(
            id: '',
            tenantId: tenantId,
            classId: target,
            periodId: e.periodId,
            weekday: e.weekday,
            subject: e.subject,
            teacherId: e.teacherId,
            room: e.room,
          ),
      ]);
      _invalidateAll();
      ref.invalidate(timetableClassEntriesProvider(target));
      if (mounted) showM360SnackBar(context, 'نظام الاوقات نقل ہو گیا');
    } catch (e) {
      if (mounted) {
        showM360SnackBar(
          context,
          timetableServerClashMessage(e) ??
              'نقل نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          isError: true,
        );
      }
    }
  }

  Future<void> _print(
    String tenantId,
    RecordClass cls,
    List<TimetablePeriod> periods,
    List<TimetableEntry> entries,
  ) async {
    try {
      final db = ref.read(appDatabaseProvider);
      final branding = await loadReportBranding(db, tenantId);
      final bytes = await TimetablePdf.build(
        branding: branding,
        urdu: UrduPdf(),
        classLabel: cls.darjaName == null || cls.darjaName!.isEmpty
            ? cls.name
            : '${cls.name} — ${cls.darjaName}',
        periods: periods,
        entries: entries,
      );
      await Printing.layoutPdf(onLayout: (_) async => bytes);
    } catch (e) {
      AppLogger().warning('_TimetableScreenState._print failed', error: e);
      if (mounted) showM360SnackBar(context, 'پرنٹ میں خرابی', isError: true);
    }
  }

  // ── میرا شیڈول ─────────────────────────────────────────────

  Widget _myScheduleBody() {
    final async = ref.watch(myTimetableProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _dayTabs(),
        Expanded(
          child: async.when(
            loading: () => const M360LoadingState(),
            error: (e, _) => M360ErrorState(
              message: 'آپ کا شیڈول لوڈ نہیں ہو سکا',
              onRetry: () => ref.invalidate(myTimetableProvider),
            ),
            data: (mine) {
              if (!mine.hasStaffLink) {
                return const M360EmptyState(
                  icon: Icons.person_off_outlined,
                  title: 'عملے کا ریکارڈ منسلک نہیں',
                  description:
                      'آپ کا صارف کھاتہ عملے کے ریکارڈ سے منسلک نہیں، اس لیے آپ کے اسباق یہاں نہیں دکھ سکتے',
                );
              }
              final rows = teacherDayEntries(
                periods: mine.periods,
                entries: mine.entries,
                weekday: _weekday,
              );
              if (rows.isEmpty) {
                return M360EmptyState(
                  icon: Icons.event_available_outlined,
                  title: '${timetableWeekdayUrdu[_weekday]} کو کوئی سبق نہیں',
                  description: 'اس دن آپ کا کوئی پیریڈ مقرر نہیں',
                );
              }
              final isToday = _weekday == DateTime.now().weekday;
              final now = DateTime.now();
              return ListView(
                padding: const EdgeInsets.fromLTRB(M360Spacing.md,
                    M360Spacing.sm, M360Spacing.md, M360Spacing.lg),
                children: [
                  for (final row in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
                      child: M360Card(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 104,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(row.period.name,
                                      style: AppTypography.titleSmall),
                                  Text(
                                    row.period.timeRangeLabel,
                                    style: AppTypography.bodySmall.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                                  ),
                                  if (isToday &&
                                      timetableSlotState(row.period,
                                              now.hour * 60 + now.minute) ==
                                          TimetableSlotState.now)
                                    Text(
                                      'ابھی جاری ہے',
                                      style: AppTypography.labelMedium.copyWith(
                                        color: context.fg(AppColors.primary),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: M360Spacing.sm),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(row.entry.subject,
                                      style: AppTypography.titleSmall),
                                  Text(
                                    joinMeta([
                                      mine.classNames[row.entry.classId],
                                      if (row.entry.room != null &&
                                          row.entry.room!.trim().isNotEmpty)
                                        'کمرہ ${row.entry.room!.trim()}',
                                    ]),
                                    style: AppTypography.bodySmall.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

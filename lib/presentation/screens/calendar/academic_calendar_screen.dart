/// تعلیمی کیلنڈر کا انتظام (Phase 13c).
///
/// Timings CRUD (one-tap فجر/ظہر/عصر/مغرب/عشاء presets + custom,
/// reorder, deactivate — hard-delete only for deactivated timings and
/// the server FK refuses when records exist), holidays list + add,
/// weekly-off toggles, session name/dates.
///
/// Gated on calendar.manage; RLS enforces the same boundary
/// server-side. Writes are direct Supabase (connectivity required)
/// and failures surface honestly — never a fake success.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../data/models/academic_calendar.dart';
import '../../../providers/academic_calendar_provider.dart';
import '../../../providers/auth_provider.dart';
import '../../shell/shell_page_body.dart';

class AcademicCalendarScreen extends ConsumerStatefulWidget {
  const AcademicCalendarScreen({super.key});

  @override
  ConsumerState<AcademicCalendarScreen> createState() =>
      _AcademicCalendarScreenState();
}

class _AcademicCalendarScreenState
    extends ConsumerState<AcademicCalendarScreen> {
  bool _busy = false;

  // Holiday form
  DateTime _holidayDate = DateTime.now();
  HolidayKind _holidayKind = HolidayKind.holiday;
  final _holidayTitle = TextEditingController();

  // Session form (seeded once from the loaded calendar)
  final _sessionName = TextEditingController();
  DateTime? _sessionStart;
  DateTime? _sessionEnd;
  bool _sessionSeeded = false;

  @override
  void dispose() {
    _holidayTitle.dispose();
    _sessionName.dispose();
    super.dispose();
  }

  String _fmt(DateTime d) => DateFormat('EEEE، d MMMM yyyy', 'ur').format(d);

  void _snack(String message, {bool isError = false}) {
    if (!mounted) return;
    if (Scaffold.maybeOf(context) != null) {
      showM360SnackBar(context, message, isError: isError);
    }
  }

  /// Run a calendar write with busy state + honest feedback, then
  /// reload the calendar everywhere.
  Future<void> _write(
    Future<void> Function() action, {
    String success = 'محفوظ ہو گیا',
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(academicCalendarProvider);
      _snack(success);
    } catch (_) {
      _snack('محفوظ نہیں ہو سکا — انٹرنیٹ اور اجازت چیک کریں', isError: true);
      ref.invalidate(academicCalendarProvider);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canManage =
        ref.watch(hasPermissionProvider(AppPermissions.manageCalendar));
    return ShellPageBody(
      actions: [
        if (canManage)
          M360IconButton(
            icon: Icons.refresh,
            tooltip: 'تازہ کریں',
            onPressed: () => ref.invalidate(academicCalendarProvider),
          ),
      ],
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(
                M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
            child: PageHeader(
              title: 'تعلیمی کیلنڈر',
              description:
                  'حاضری کے اوقات، چھٹیاں، ہفتہ وار چھٹی اور تعلیمی سال',
            ),
          ),
          if (!canManage)
            const Expanded(
              child: M360EmptyState(
                icon: Icons.lock_outline,
                title: 'رسائی نہیں',
                description: 'آپ کو تعلیمی کیلنڈر کے انتظام کی اجازت نہیں ہے',
              ),
            )
          else
            Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    final async = ref.watch(academicCalendarProvider);
    return async.when(
      loading: () => const M360LoadingState(),
      error: (_, __) => M360ErrorState(
        message: 'کیلنڈر لوڈ نہیں ہو سکا',
        onRetry: () => ref.invalidate(academicCalendarProvider),
      ),
      data: (calendar) {
        if (!_sessionSeeded) {
          _sessionSeeded = true;
          _sessionName.text = calendar.settings.sessionName ?? '';
          _sessionStart = calendar.settings.sessionStart;
          _sessionEnd = calendar.settings.sessionEnd;
        }
        return ListView(
          padding: const EdgeInsets.only(
              top: M360Spacing.sm, bottom: M360Spacing.lg),
          children: [
            if (calendar.fromCache || calendar.isFallback)
              _sourceBanner(calendar),
            _sectionTitle('حاضری کے اوقات'),
            _timingsSection(calendar),
            _sectionTitle('چھٹیاں اور خاص دن'),
            _holidaysSection(calendar),
            _sectionTitle('ہفتہ وار چھٹی'),
            _weeklyOffSection(calendar),
            _sectionTitle('تعلیمی سال'),
            _sessionSection(calendar),
          ],
        );
      },
    );
  }

  Widget _sourceBanner(AcademicCalendar calendar) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, 0, M360Spacing.md, M360Spacing.sm),
      child: M360Card(
        child: Row(
          children: [
            Icon(Icons.cloud_off,
                color: context.fg(AppColors.warning), size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                calendar.isFallback
                    ? 'کیلنڈر سرور سے لوڈ نہیں ہو سکا — تبدیلی کے لیے انٹرنیٹ درکار ہے'
                    : 'آف لائن — محفوظ شدہ کیلنڈر دکھایا جا رہا ہے',
                style: AppTypography.labelNastaliq,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.md, M360Spacing.md, M360Spacing.xs),
      child: Text(title, style: AppTypography.titleMedium),
    );
  }

  // ── Timings ──────────────────────────────────────────────────

  Widget _timingsSection(AcademicCalendar calendar) {
    final timings = calendar.sortedTimings;
    final activeNames = {
      for (final t in calendar.activeTimings) t.nameUrdu.trim(),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < timings.length; i++)
            _timingRow(calendar, timings, i),
          const SizedBox(height: M360Spacing.sm),
          Text('ایک ٹیپ سے وقت شامل کریں:', style: AppTypography.labelNastaliq),
          const SizedBox(height: M360Spacing.xs),
          Wrap(
            spacing: M360Spacing.xs,
            runSpacing: M360Spacing.xs,
            children: [
              for (final preset in attendanceTimingPresets)
                _presetChip(calendar, preset, activeNames),
              M360SecondaryButton(
                label: 'اپنا وقت لکھیں',
                icon: Icons.add,
                onPressed: _busy ? null : () => _addTimingDialog(calendar),
              ),
            ],
          ),
          const SizedBox(height: M360Spacing.xs),
          Text(
            'بنیادی وقت («روزانہ») ہمیشہ فعال رہتا ہے — چاہیں تو اس کا نام '
            'بدل کر «فجر» کر دیں۔ جس وقت کی حاضری درج ہو چکی ہو وہ حذف '
            'نہیں ہوتا، صرف غیر فعال کیا جا سکتا ہے۔',
            style: AppTypography.labelSmall.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _presetChip(
    AcademicCalendar calendar,
    ({String urdu, String en}) preset,
    Set<String> activeNames,
  ) {
    final exists = activeNames.contains(preset.urdu);
    return M360SecondaryButton(
      label: preset.urdu,
      icon: exists ? Icons.check : Icons.add,
      onPressed: (_busy || exists)
          ? null
          : () => _write(
                () async {
                  await ref
                      .read(academicCalendarRepositoryProvider)
                      .createTiming(AttendanceTiming(
                        tenantId: calendar.tenantId,
                        nameUrdu: preset.urdu,
                        nameEn: preset.en,
                        sortOrder: calendar.timings.length,
                      ));
                },
                success: '«${preset.urdu}» کا وقت شامل ہو گیا',
              ),
    );
  }

  Widget _timingRow(
      AcademicCalendar calendar, List<AttendanceTiming> timings, int index) {
    final timing = timings[index];
    final repo = ref.read(academicCalendarRepositoryProvider);
    return M360Card(
      margin: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: Row(
        children: [
          Icon(
            timing.isActive ? Icons.schedule_outlined : Icons.schedule_outlined,
            color: context
                .fg(timing.isActive ? AppColors.primary : AppColors.warning),
            size: 22,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  timing.label,
                  style: AppTypography.bodyLarge.copyWith(
                    color: timing.isActive
                        ? Theme.of(context).colorScheme.onSurface
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  [
                    if (timing.isDefault) 'بنیادی وقت',
                    if (!timing.isActive) 'غیر فعال',
                    if (timing.nameEn != null && timing.nameEn!.isNotEmpty)
                      timing.nameEn!,
                  ].join(' · '),
                  style: AppTypography.labelSmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'اوپر',
            icon: const Icon(Icons.arrow_upward, size: 20),
            onPressed: (_busy || index == 0)
                ? null
                : () => _moveTiming(calendar, timings, index, -1),
          ),
          IconButton(
            tooltip: 'نیچے',
            icon: const Icon(Icons.arrow_downward, size: 20),
            onPressed: (_busy || index == timings.length - 1)
                ? null
                : () => _moveTiming(calendar, timings, index, 1),
          ),
          PopupMenuButton<String>(
            tooltip: 'مزید',
            icon: Icon(Icons.more_vert,
                color: Theme.of(context).colorScheme.onSurface),
            onSelected: (action) async {
              switch (action) {
                case 'rename':
                  await _renameTimingDialog(timing);
                case 'toggle':
                  await _write(
                    () => repo.updateTiming(
                        timing.copyWith(isActive: !timing.isActive)),
                    success: timing.isActive
                        ? '«${timing.label}» غیر فعال ہو گیا'
                        : '«${timing.label}» فعال ہو گیا',
                  );
                case 'delete':
                  await _confirmDeleteTiming(timing);
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'rename',
                child: Text('نام بدلیں',
                    style: AppTypography.bodyMedium.copyWith(
                        color: Theme.of(context).colorScheme.onSurface)),
              ),
              if (!timing.isDefault)
                PopupMenuItem(
                  value: 'toggle',
                  child: Text(timing.isActive ? 'غیر فعال کریں' : 'فعال کریں',
                      style: AppTypography.bodyMedium.copyWith(
                          color: Theme.of(context).colorScheme.onSurface)),
                ),
              if (!timing.isActive && !timing.isDefault)
                PopupMenuItem(
                  value: 'delete',
                  child: Text('حذف کریں',
                      style: AppTypography.bodyMedium
                          .copyWith(color: context.fg(AppColors.error))),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _moveTiming(AcademicCalendar calendar,
      List<AttendanceTiming> timings, int index, int delta) async {
    final ids = [for (final t in timings) t.id!];
    final moved = ids.removeAt(index);
    ids.insert(index + delta, moved);
    await _write(
      () => ref.read(academicCalendarRepositoryProvider).reorderTimings(
            tenantId: calendar.tenantId,
            orderedTimingIds: ids,
          ),
      success: 'ترتیب محفوظ ہو گئی',
    );
  }

  Future<void> _addTimingDialog(AcademicCalendar calendar) async {
    final urdu = TextEditingController();
    final en = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('نیا وقت', style: AppTypography.titleMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            M360TextField(label: 'وقت کا نام (اردو)', controller: urdu),
            const SizedBox(height: M360Spacing.sm),
            M360TextField(label: 'انگریزی نام (اختیاری)', controller: en),
          ],
        ),
        actions: [
          M360TertiaryButton(
            label: 'منسوخ',
            onPressed: () => Navigator.of(context).pop(false),
          ),
          M360PrimaryButton(
            label: 'شامل کریں',
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (ok != true || urdu.text.trim().isEmpty) return;
    await _write(
      () async {
        await ref.read(academicCalendarRepositoryProvider).createTiming(
              AttendanceTiming(
                tenantId: calendar.tenantId,
                nameUrdu: urdu.text.trim(),
                nameEn: en.text.trim().isEmpty ? null : en.text.trim(),
                sortOrder: calendar.timings.length,
              ),
            );
      },
      success: 'وقت شامل ہو گیا',
    );
  }

  Future<void> _renameTimingDialog(AttendanceTiming timing) async {
    final urdu = TextEditingController(text: timing.nameUrdu);
    final en = TextEditingController(text: timing.nameEn ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('نام بدلیں', style: AppTypography.titleMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            M360TextField(label: 'وقت کا نام (اردو)', controller: urdu),
            const SizedBox(height: M360Spacing.sm),
            M360TextField(label: 'انگریزی نام (اختیاری)', controller: en),
          ],
        ),
        actions: [
          M360TertiaryButton(
            label: 'منسوخ',
            onPressed: () => Navigator.of(context).pop(false),
          ),
          M360PrimaryButton(
            label: 'محفوظ کریں',
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (ok != true || urdu.text.trim().isEmpty) return;
    await _write(
      () => ref.read(academicCalendarRepositoryProvider).updateTiming(
            timing.copyWith(
              nameUrdu: urdu.text.trim(),
              nameEn: en.text.trim().isEmpty ? null : en.text.trim(),
            ),
          ),
      success: 'نام محفوظ ہو گیا',
    );
  }

  Future<void> _confirmDeleteTiming(AttendanceTiming timing) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('وقت حذف کریں؟', style: AppTypography.titleMedium),
        content: Text(
          '«${timing.label}» حذف ہو جائے گا۔ اگر اس وقت کی حاضری درج ہو '
          'چکی ہے تو سرور حذف نہیں ہونے دے گا۔',
          style: AppTypography.bodyMedium,
        ),
        actions: [
          M360TertiaryButton(
            label: 'منسوخ',
            onPressed: () => Navigator.of(context).pop(false),
          ),
          M360DangerButton(
            label: 'حذف کریں',
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _write(
      () => ref.read(academicCalendarRepositoryProvider).deleteTiming(
            tenantId: timing.tenantId,
            id: timing.id!,
          ),
      success: 'وقت حذف ہو گیا',
    );
  }

  // ── Holidays ─────────────────────────────────────────────────

  Widget _holidaysSection(AcademicCalendar calendar) {
    final holidays = [...calendar.holidays]
      ..sort((a, b) => a.date.compareTo(b.date));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (holidays.isEmpty)
            Text(
              'ابھی کوئی چھٹی یا خاص دن درج نہیں — نیچے سے شامل کریں۔',
              style: AppTypography.labelSmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          for (final holiday in holidays)
            M360Card(
              margin: const EdgeInsets.only(bottom: M360Spacing.xs),
              child: Row(
                children: [
                  Icon(
                    holiday.isClosed
                        ? Icons.event_busy_outlined
                        : Icons.event_note_outlined,
                    color: context.fg(holiday.isClosed
                        ? AppColors.warning
                        : AppColors.primary),
                    size: 22,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(holiday.titleUrdu, style: AppTypography.bodyLarge),
                        Text(
                          '${_fmt(holiday.date)} · ${holiday.kind.labelUrdu}'
                          '${holiday.isClosed ? ' · مدرسہ بند' : ' · حاضری لگے گی'}',
                          style: AppTypography.labelSmall.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'حذف کریں',
                    icon: Icon(Icons.delete_outline,
                        color: context.fg(AppColors.error)),
                    onPressed: _busy
                        ? null
                        : () => _write(
                              () => ref
                                  .read(academicCalendarRepositoryProvider)
                                  .deleteHoliday(
                                    tenantId: holiday.tenantId,
                                    id: holiday.id!,
                                  ),
                              success: 'حذف ہو گیا',
                            ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: M360Spacing.sm),
          M360DatePicker(
            label: 'تاریخ',
            value: _holidayDate,
            onChanged: (d) {
              if (d != null) setState(() => _holidayDate = d);
            },
            formatter: _fmt,
          ),
          const SizedBox(height: M360Spacing.sm),
          M360TextField(
            label: 'عنوان (مثلاً: عید الفطر)',
            controller: _holidayTitle,
          ),
          const SizedBox(height: M360Spacing.sm),
          M360Dropdown<HolidayKind>(
            label: 'قسم',
            items: [
              for (final kind in HolidayKind.values)
                M360DropdownItem(
                  value: kind,
                  label:
                      '${kind.labelUrdu}${kind.isClosed ? ' (مدرسہ بند)' : ' (حاضری لگے گی)'}',
                ),
            ],
            value: _holidayKind,
            onChanged: (v) {
              if (v != null) setState(() => _holidayKind = v);
            },
          ),
          const SizedBox(height: M360Spacing.sm),
          M360PrimaryButton(
            label: 'چھٹی / خاص دن شامل کریں',
            icon: Icons.add,
            fullWidth: true,
            isLoading: _busy,
            onPressed: _busy
                ? null
                : () async {
                    if (_holidayTitle.text.trim().isEmpty) {
                      _snack('عنوان لکھیں', isError: true);
                      return;
                    }
                    await _write(
                      () async {
                        await ref
                            .read(academicCalendarRepositoryProvider)
                            .upsertHoliday(AcademicHoliday(
                              tenantId: calendar.tenantId,
                              date: _holidayDate,
                              titleUrdu: _holidayTitle.text.trim(),
                              kind: _holidayKind,
                            ));
                      },
                      success: 'شامل ہو گیا',
                    );
                    _holidayTitle.clear();
                  },
          ),
        ],
      ),
    );
  }

  // ── Weekly off ───────────────────────────────────────────────

  Widget _weeklyOffSection(AcademicCalendar calendar) {
    final off = calendar.settings.weeklyOffDays;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: M360Spacing.xs,
            runSpacing: M360Spacing.xs,
            children: [
              for (var day = 1; day <= 7; day++)
                _weekdayChip(calendar, day, off.contains(day)),
            ],
          ),
          const SizedBox(height: M360Spacing.xs),
          Text(
            off.isEmpty
                ? 'کوئی ہفتہ وار چھٹی مقرر نہیں — ہر دن حاضری لگے گی۔'
                : 'منتخب دنوں میں حاضری نہیں لگائی جائے گی اور وہ دن '
                    'غیر حاضری شمار نہیں ہوں گے۔',
            style: AppTypography.labelSmall.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _weekdayChip(AcademicCalendar calendar, int day, bool isOff) {
    final fg = context.fg(AppColors.primary);
    return InkWell(
      borderRadius: BorderRadius.circular(M360Radius.pill),
      onTap: _busy
          ? null
          : () {
              final next = {...calendar.settings.weeklyOffDays};
              if (isOff) {
                next.remove(day);
              } else {
                next.add(day);
              }
              _write(
                () => ref.read(academicCalendarRepositoryProvider).saveSettings(
                    calendar.settings.copyWith(weeklyOffDays: next)),
                success: 'ہفتہ وار چھٹی محفوظ ہو گئی',
              );
            },
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md,
          vertical: M360Spacing.xs,
        ),
        decoration: BoxDecoration(
          color: isOff ? fg : Colors.transparent,
          borderRadius: BorderRadius.circular(M360Radius.pill),
          border: Border.all(
            color: isOff ? fg : Theme.of(context).colorScheme.outlineVariant,
            width: isOff ? 1.6 : 1,
          ),
        ),
        child: Text(
          urduWeekdayNames[day]!,
          style: AppTypography.labelCentered.copyWith(
            color: isOff
                ? Theme.of(context).colorScheme.onPrimary
                : Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
    );
  }

  // ── Session ──────────────────────────────────────────────────

  Widget _sessionSection(AcademicCalendar calendar) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          M360TextField(
            label: 'تعلیمی سال کا نام (مثلاً: 1447ھ / 2026ء)',
            controller: _sessionName,
          ),
          const SizedBox(height: M360Spacing.sm),
          M360DatePicker(
            label: 'آغاز',
            value: _sessionStart,
            hint: 'تاریخ منتخب کریں',
            onChanged: (d) => setState(() => _sessionStart = d),
            formatter: _fmt,
          ),
          const SizedBox(height: M360Spacing.sm),
          M360DatePicker(
            label: 'اختتام',
            value: _sessionEnd,
            hint: 'تاریخ منتخب کریں',
            onChanged: (d) => setState(() => _sessionEnd = d),
            formatter: _fmt,
          ),
          const SizedBox(height: M360Spacing.sm),
          M360PrimaryButton(
            label: 'تعلیمی سال محفوظ کریں',
            icon: Icons.save_outlined,
            fullWidth: true,
            isLoading: _busy,
            onPressed: _busy
                ? null
                : () {
                    if (_sessionStart != null &&
                        _sessionEnd != null &&
                        _sessionEnd!.isBefore(_sessionStart!)) {
                      _snack('اختتام آغاز سے پہلے نہیں ہو سکتا', isError: true);
                      return;
                    }
                    _write(
                      () => ref
                          .read(academicCalendarRepositoryProvider)
                          .saveSettings(calendar.settings.copyWith(
                            sessionName: _sessionName.text.trim().isEmpty
                                ? null
                                : _sessionName.text.trim(),
                            clearSessionName: _sessionName.text.trim().isEmpty,
                            sessionStart: _sessionStart,
                            clearSessionStart: _sessionStart == null,
                            sessionEnd: _sessionEnd,
                            clearSessionEnd: _sessionEnd == null,
                          )),
                      success: 'تعلیمی سال محفوظ ہو گیا',
                    );
                  },
          ),
        ],
      ),
    );
  }
}

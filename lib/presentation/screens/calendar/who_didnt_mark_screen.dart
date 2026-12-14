/// کس نے حاضری نہیں لگائی — مہتمم کی نگرانی اسکرین (Phase 13c).
///
/// Class × timing grid for one date: which registers are saved and
/// which are still missing, with the marker's name where the register
/// rows carry one. "Marked" means actual saved attendance rows exist
/// — roster presence alone never counts (the register UI defaults
/// everyone to present). Closed days (holiday/weekly-off) show the
/// holiday state instead of a wall of "not marked".
///
/// Gated on attendance.view (mohtamim-facing); server RLS enforces
/// the same boundary on the underlying reads.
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

class WhoDidntMarkScreen extends ConsumerStatefulWidget {
  const WhoDidntMarkScreen({super.key});

  @override
  ConsumerState<WhoDidntMarkScreen> createState() => _WhoDidntMarkScreenState();
}

class _WhoDidntMarkScreenState extends ConsumerState<WhoDidntMarkScreen> {
  DateTime _date = _today();

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  Future<void> _pickDate() async {
    final today = _today();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: today.subtract(const Duration(days: 365)),
      lastDate: today,
    );
    if (picked == null || !mounted) return;
    setState(() => _date = DateTime(picked.year, picked.month, picked.day));
  }

  void _refresh() {
    ref.invalidate(academicCalendarProvider);
    ref.invalidate(calendarClassesProvider);
    ref.invalidate(whoDidntMarkProvider(_date));
  }

  @override
  Widget build(BuildContext context) {
    final canView =
        ref.watch(hasPermissionProvider(AppPermissions.viewAttendance));
    return ShellPageBody(
      actions: [
        if (canView)
          M360IconButton(
            icon: Icons.refresh,
            tooltip: 'تازہ کریں',
            onPressed: _refresh,
          ),
      ],
      // Wave H (UI-H1): header scrolls away; list gets full height.
      child: M360ScrollingHeaderPage(
        gutter: 0,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(
                  M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
              child: PageHeader(
                title: 'کس نے حاضری نہیں لگائی',
                description: 'ہر جماعت اور ہر وقت کی حاضری کی حالت',
              ),
            ),
            if (canView)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
                child: M360TappableCard(
                  onTap: _pickDate,
                  child: Row(
                    children: [
                      Icon(Icons.calendar_today,
                          color: context.fg(AppColors.primary), size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          DateFormat('EEEE، d MMMM yyyy', 'ur').format(_date),
                          style: AppTypography.labelNastaliq,
                        ),
                      ),
                      Icon(Icons.edit_calendar,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          size: 18),
                    ],
                  ),
                ),
              ),
          ],
        ),
        body: !canView
            ? const M360EmptyState(
                icon: Icons.lock_outline,
                title: 'رسائی نہیں',
                description: 'آپ کو حاضری دیکھنے کی اجازت نہیں ہے',
              )
            : _body(),
      ),
    );
  }

  Widget _body() {
    final async = ref.watch(whoDidntMarkProvider(_date));
    return async.when(
      loading: () => const M360LoadingState(),
      error: (_, __) => M360ErrorState(
        message: 'معلومات لوڈ نہیں ہو سکیں',
        onRetry: _refresh,
      ),
      data: (data) {
        if (data.dayState.isClosed) {
          final title = data.dayState.kind == CalendarDayKind.weeklyOff
              ? 'آج چھٹی ہے — ہفتہ وار چھٹی (${urduWeekdayNames[_date.weekday]})'
              : 'آج چھٹی ہے — ${data.dayState.holiday?.titleUrdu ?? ''}';
          return M360EmptyState(
            icon: Icons.event_busy_outlined,
            title: title,
            description: 'چھٹی والے دن کسی جماعت سے حاضری درکار نہیں',
          );
        }
        if (data.rows.isEmpty) {
          return const M360EmptyState(
            icon: Icons.class_outlined,
            title: 'کوئی جماعت نہیں',
            description:
                'پہلے جماعتیں بنائیں، پھر یہاں حاضری کی حالت نظر آئے گی',
          );
        }
        final marked = data.rows.where((r) => r.isMarked).length;
        final total = data.rows.length;
        // Group rows by class, preserving class order.
        final byClass = <String, List<WhoDidntMarkRow>>{};
        for (final row in data.rows) {
          byClass.putIfAbsent(row.classRef.id, () => []).add(row);
        }
        return ListView(
          padding: const EdgeInsets.only(
              top: M360Spacing.sm, bottom: M360Spacing.md),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
              child: M360Card(
                child: Row(
                  children: [
                    Icon(
                      marked == total
                          ? Icons.task_alt_outlined
                          : Icons.pending_actions_outlined,
                      color: context.fg(marked == total
                          ? AppColors.present
                          : AppColors.warning),
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        marked == total
                            ? 'تمام جماعتوں کی حاضری لگ چکی ہے ($marked/$total)'
                            : '$marked از $total حاضریاں لگ چکی ہیں — '
                                '${total - marked} باقی ہیں',
                        style: AppTypography.labelNastaliq,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            for (final rows in byClass.values) _classCard(rows),
          ],
        );
      },
    );
  }

  Widget _classCard(List<WhoDidntMarkRow> rows) {
    final classRef = rows.first.classRef;
    return M360Card(
      margin: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.class_,
                  color: context.fg(AppColors.primary), size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  classRef.label,
                  style: AppTypography.titleMedium,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (classRef.studentCount > 0)
                Text(
                  '${classRef.studentCount} طلبہ',
                  style: AppTypography.labelSmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: M360Spacing.xs),
          for (final row in rows) _timingRow(row),
        ],
      ),
    );
  }

  Widget _timingRow(WhoDidntMarkRow row) {
    final summary = row.summary;
    final color = row.isMarked ? AppColors.present : AppColors.absent;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            row.isMarked ? Icons.check_circle_outline : Icons.cancel_outlined,
            color: context.fg(color),
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${row.timing.label} — '
                  '${row.isMarked ? 'حاضری لگ گئی' : 'حاضری نہیں لگائی'}',
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.fg(color),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (row.isMarked && summary != null)
                  Text(
                    'حاضر ${summary.presentCount} · '
                    'غیر حاضر ${summary.absentCount} · '
                    'چھٹی ${summary.leaveCount}'
                    '${row.markerName != null ? ' · لگانے والے: ${row.markerName}' : ''}',
                    style: AppTypography.labelSmall.copyWith(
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

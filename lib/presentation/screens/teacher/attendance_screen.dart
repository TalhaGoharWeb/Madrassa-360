import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/services/tenant_context.dart';
// NOTE(Phase 5, worker 4): pendingSyncCountProvider is implemented by the
// sibling sync-engine worker in lib/core/sync/sync_providers.dart. It is
// imported normally here; the coordinator reconciles if that file lands
// after this one.
import '../../../core/sync/sync_providers.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/models/academic_calendar.dart';
import '../../../data/models/attendance_record.dart';
import '../../../data/models/attendance_status.dart';
import '../../../providers/academic_calendar_provider.dart';
import '../../../providers/attendance_provider.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/teacher_portal_provider.dart';
import '../../shell/shell_page_body.dart';
import '../../widgets/teacher_pin_gate.dart';
import '../calendar/academic_calendar_screen.dart';
import 'qr_attendance_screen.dart';
import '../calendar/who_didnt_mark_screen.dart';
import '../whatsapp/whatsapp_queue_screen.dart';

/// استاد حاضری اسکرین — رفتار کے لیے دوبارہ ڈیزائن
/// Teacher Attendance Screen — speed-optimized redesign.
///
/// Phase 10 (m360): visual/UX layer only — same provider stack and save
/// logic as the Phase 5 local-first rewrite (nothing in the business
/// layer changed):
///
/// * Roster + existing statuses load through [classAttendanceProvider]
///   (repository → local-first cache → Supabase); students with no record
///   for the date default to present ("management by exception").
/// * Teacher edits are kept as sparse in-memory overrides and merged on save.
/// * Save goes through [attendanceRecordNotifierProvider] → local-first
///   repository (Drift + sync_queue in one transaction, SyncEngine pushes
///   when online), so this screen writes no queue of its own and saves
///   succeed even fully offline.
/// * Fails closed: no tenant / no assigned class / load error → a message,
///   never an unscoped query or a silent empty save.
///
/// UX (presentation only):
///
/// * One-tap per-student segmented control — حاضر (green) / چھٹی (amber) /
///   غیر حاضر (red) / تاخیر (blue, compact) — big touch targets.
/// * "سب حاضر کریں" (mark all present) quick action under the
///   class/date header.
/// * Sticky bottom bar with live counts and the primary
///   "حاضری محفوظ کریں" CTA with a saving state.
class AttendanceScreen extends ConsumerStatefulWidget {
  /// Pre-selected class (e.g. deep link from the teacher dashboard).
  /// Falls back to the teacher's first assigned class when null/invalid.
  final String? initialClassId;

  const AttendanceScreen({super.key, this.initialClassId});

  @override
  ConsumerState<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends ConsumerState<AttendanceScreen> {
  String? _classId;
  DateTime _date = _today();

  /// Selected timing id (Phase 13c); null = default register.
  String? _timingId;

  /// Resolved timing for the current build (callbacks read this).
  AttendanceTiming? _selectedTiming;

  /// Calendar for the current build (callbacks read this).
  AcademicCalendar? _calendar;

  /// Sparse teacher overrides: studentId -> chosen status.
  /// Empty map = show the loaded records as-is.
  Map<String, AttendanceStatus> _edits = {};

  /// (classId|date|timing) that [_edits] belongs to — reset on change.
  String _editsKey = '';

  bool _saving = false;

  /// Roster search (Wave H, Area 4: 60-student roster had no
  /// search). Filters the loaded records by name/roll only —
  /// counts, mark-all and save always cover the full roster.
  String _rosterSearch = '';
  bool _searchOpen = false;

  /// Inline feedback banner — used only when there is no Scaffold ancestor
  /// to host a SnackBar (standalone / test usage). See [_snack].
  _Banner? _banner;

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  static String _dateStr(DateTime d) => d.toIso8601String().substring(0, 10);

  // ── helpers ────────────────────────────────────────────────

  /// Merge sparse overrides over the loaded records.
  List<AttendanceRecord> _effective(List<AttendanceRecord> base) => base
      .map((r) => r.copyWith(status: _edits[r.studentId] ?? r.status))
      .toList();

  Color _colorFor(AttendanceStatus s) => switch (s) {
        AttendanceStatus.present => AppColors.present,
        AttendanceStatus.absent => AppColors.absent,
        AttendanceStatus.leave => AppColors.leave,
        AttendanceStatus.late => AppColors.late,
      };

  /// Selected-segment fill (UI-H2): the bright status tokens as a
  /// fill under white text measured present 2.78:1, leave 1.63:1,
  /// late 3.12:1 — all below AA. The same-hue dark variants carry
  /// white text at 5.13 / 4.81 / 5.62 / 5.75:1 in BOTH brightness
  /// modes (a fill's contrast with its own label does not depend on
  /// the page behind it), so the selected segment uses them in
  /// light and dark alike. Unselected labels resolve through
  /// context.fg() instead (dark variant on light tint, bright
  /// variant on dark tint — both >= 4.5:1, asserted in tests).
  Color _fillFor(AttendanceStatus s) => switch (s) {
        AttendanceStatus.present => AppColors.successDark,
        AttendanceStatus.absent => AppColors.absent,
        AttendanceStatus.leave => AppColors.leaveDark,
        AttendanceStatus.late => AppColors.infoDark,
      };

  IconData _iconFor(AttendanceStatus s) => switch (s) {
        AttendanceStatus.present => Icons.check,
        AttendanceStatus.absent => Icons.close,
        AttendanceStatus.leave => Icons.event_busy,
        AttendanceStatus.late => Icons.access_time,
      };

  void _snack(String message, {bool isError = false}) {
    if (!mounted) return;
    // The screen normally lives inside AppShell's Scaffold. When used
    // standalone (widget tests, shell-less deep links) there is no Scaffold
    // ancestor and showSnackBar would throw — fall back to an inline banner
    // so the feedback is never lost.
    if (Scaffold.maybeOf(context) != null) {
      showM360SnackBar(context, message, isError: isError);
      return;
    }
    // Inline banner persists until the next _snack call (no auto-dismiss:
    // a timed clear would race widget-test pumpAndSettle expectations).
    setState(() => _banner =
        _Banner(message, isError ? AppColors.error : AppColors.primaryDark));
  }

  /// One-tap status change: selecting the loaded value drops the override
  /// (edits stay sparse); anything else records it.
  void _setStatus(AttendanceRecord record, AttendanceStatus status) {
    setState(() {
      if (status == record.status) {
        _edits.remove(record.studentId);
      } else {
        _edits[record.studentId] = status;
      }
    });
  }

  void _bulkSet(List<AttendanceRecord> base, AttendanceStatus status) {
    setState(() {
      _edits = {for (final r in base) r.studentId: status};
    });
  }

  void _clearEdits() => setState(() => _edits = {});

  /// UI-H4: switching class/date/timing re-keys the register and
  /// the build drops [_edits] — that used to lose unsaved marks
  /// silently. Ask first; discarding clears the edits, keeping
  /// them cancels the switch.
  Future<bool> _confirmLeaveEdits() async {
    if (_edits.isEmpty) return true;
    final discard = await showM360DiscardDialog(context);
    if (!discard || !mounted) return false;
    setState(() => _edits = {});
    return true;
  }

  /// Date picker: defaults to today, never allows a future date.
  Future<void> _pickDate() async {
    final today = _today();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: today.subtract(const Duration(days: 365)),
      lastDate: today,
    );
    if (picked == null || !mounted) return;
    final d = DateTime(picked.year, picked.month, picked.day);
    if (d.isAfter(today)) return; // defensive; the picker already caps this
    if (d == _date) return;
    if (!await _confirmLeaveEdits() || !mounted) return;
    setState(() => _date = d);
  }

  /// Save through the existing provider stack (Phase 5 local-first). The
  /// notifier writes to Drift + sync_queue in one transaction, which
  /// succeeds even fully offline — the SyncEngine pushes when online. An
  /// AsyncError here therefore means the LOCAL write itself failed
  /// (nothing was queued); it is retryable, not an offline state.
  ///
  /// Identical to the pre-redesign implementation — only the UI around it
  /// changed.
  Future<void> _saveAttendance(List<AttendanceRecord> base) async {
    final tenantId = ref.read(currentTenantIdProvider);
    final teacherId = ref.read(currentUserProvider)?.id;
    if (tenantId == null || teacherId == null || _classId == null) {
      _snack(AppStrings.noActiveTenant, isError: true);
      return; // fail closed — never save unscoped
    }
    // Phase 15c: shared-phone teacher PIN attribution (no-op when
    // the tenant switch is off). Cancelled/locked = do not save.
    final gate = await ensureTeacherPin(context, ref);
    if (!gate.proceed || !mounted) return;
    final stampTeacherId = gate.attribution?.userId ?? teacherId;
    setState(() => _saving = true);
    try {
      await ref.read(attendanceRecordNotifierProvider.notifier).save([
        for (final r in _effective(base)) r.copyWith(teacherId: stampTeacherId),
      ]);
      if (!mounted) return;
      final st = ref.read(attendanceRecordNotifierProvider);
      if (st is AsyncError) {
        // The LOCAL write failed (nothing was queued) — honest failure,
        // retryable. Never claim "saved offline" here.
        _snack(AppStrings.saveFailed, isError: true);
      } else {
        setState(() => _edits = {});
        _snack(AppStrings.attendanceSaved);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ── build ──────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // REG-P2-008: destination gate — the same permission check the shell
    // applies to its attendance tab (attendance.mark OR attendance.view).
    // Without it, any push (MyClasses, dashboard card, deep link) could
    // reach the marking screen. Denied users see an honest "no access"
    // state, never the roster or the save bar. Server-side enforcement
    // of attendance writes is UNVERIFIED live (staging check still owed).
    final canSeeAttendance =
        ref.watch(hasPermissionProvider(AppPermissions.viewAttendance)) ||
            ref.watch(hasPermissionProvider(AppPermissions.markAttendance));

    // Auto-select the teacher's class once assignments resolve, and
    // re-resolve if the assignment list changes underneath us.
    // Declarative (not ref.listen): the provider may already hold data
    // when this build runs, and ref.listen only fires on later changes —
    // plus ref.listen is illegal in initState in Riverpod 2.x.
    // (Mutating _classId during build is safe: the build already reflects it.)
    final assigned = ref.watch(teacherAssignedClassesProvider).valueOrNull;
    if (assigned != null) {
      final ids = assigned.map((c) => c.id).toList();
      if (_classId == null || !ids.contains(_classId)) {
        final initial = widget.initialClassId;
        _classId = (initial != null && ids.contains(initial))
            ? initial
            : (ids.isNotEmpty ? ids.first : null);
      }
    }
    final tenantId = ref.watch(currentTenantIdProvider);
    final canViewAttendance =
        ref.watch(hasPermissionProvider(AppPermissions.viewAttendance));
    final canManageCalendar =
        ref.watch(hasPermissionProvider(AppPermissions.manageCalendar));

    // Phase 13c calendar (timings/holidays). loadCalendar never
    // throws (cache → remote → legacy fallback). While it loads the
    // roster already renders on the legacy default register — a slow
    // calendar must never block marking (the edits key is the stable
    // 'default' register key, so marks made during the load survive
    // the real calendar arriving).
    final calendarAsync =
        tenantId == null ? null : ref.watch(academicCalendarProvider);
    final calendar = calendarAsync?.valueOrNull ??
        (tenantId == null ? null : AcademicCalendar.fallback(tenantId));
    _calendar = calendar;
    AttendanceTiming? selectedTiming;
    if (calendar != null) {
      final active = calendar.activeTimings;
      selectedTiming = active.firstWhere(
        (t) => t.id != null && t.id == _timingId,
        orElse: () => calendar.defaultTiming ?? active.first,
      );
    }
    _selectedTiming = selectedTiming;
    final dayState = calendar?.dayState(_date);
    final isClosedDay = dayState?.isClosed ?? false;

    // Sibling-owned provider (see import note). Defensive read so this file
    // compiles whether it is declared as Provider<int> or AsyncValue<int>.
    final Object? pendingRaw = ref.watch(pendingSyncCountProvider);
    final int pendingCount = pendingRaw is int
        ? pendingRaw
        : (pendingRaw is AsyncValue<int> ? (pendingRaw.valueOrNull ?? 0) : 0);

    // Overrides belong to exactly one (class, date) — drop them on change.
    // (Mutating fields during build is safe: the build already reflects it.)
    final editsKey =
        '${_classId ?? ''}|${_dateStr(_date)}|${selectedTiming?.registerKey ?? ''}';
    if (_editsKey != editsKey) {
      _editsKey = editsKey;
      _edits = {};
    }

    final recordsAsync = (_classId == null || calendar == null)
        ? null
        : ref.watch(classAttendanceProvider(AttendanceParams(
            classId: _classId!, date: _date, timing: selectedTiming)));

    // UI-H4: unsaved marks guard. Pushed routes pop after discard;
    // as a shell destination the registry entry lets the shell ask
    // before switching destination (see M360DirtyRegistry).
    return M360DirtyGuard(
      registryId: 'attendance',
      isDirty: () => _edits.isNotEmpty,
      onDiscard: _clearEdits,
      popOnDiscard: ModalRoute.of(context)?.canPop ?? false,
      child: ShellPageBody(
        // Sticky bottom bar (counts + save CTA) — thumb-zone, one-handed.
        // Hidden when the permission gate denies: no roster, no save.
        bottomNavigationBar: (canSeeAttendance && !isClosedDay)
            ? _stickySaveBar(recordsAsync)
            : const SizedBox.shrink(),
        // Phase 13c scroll restructure (owner video 12 Dec): the whole
        // control stack — header, entry points, class picker, timing
        // selector, date, mark-all — scrolls WITH the roster in one
        // CustomScrollView. Only the counts + save (+ WhatsApp) sticky
        // bar stays pinned, so the roster gets the full viewport
        // instead of the ~60px sliver the pinned stacks left behind.
        child: (!canSeeAttendance || tenantId == null)
            ? Column(
                children: [
                  _pageHeader(canView: false, canManage: false),
                  if (_banner != null) _inlineBanner(_banner!),
                  Expanded(
                    child: !canSeeAttendance
                        ? _failClosed(
                            'رسائی نہیں',
                            description:
                                'آپ کو حاضری دیکھنے یا درج کرنے کی اجازت نہیں ہے',
                          )
                        : _failClosed(AppStrings.noActiveTenant),
                  ),
                ],
              )
            : RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(academicCalendarProvider);
                  if (_classId == null) return;
                  final params = AttendanceParams(
                      classId: _classId!, date: _date, timing: _selectedTiming);
                  ref.invalidate(classAttendanceProvider(params));
                  try {
                    await ref.read(classAttendanceProvider(params).future);
                  } catch (_) {}
                },
                child: CustomScrollView(
                  key: const ValueKey('attendance-scroll'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Column(
                        children: [
                          _pageHeader(
                            canView: canViewAttendance,
                            canManage: canManageCalendar,
                          ),
                          if (_banner != null) _inlineBanner(_banner!),
                          if (pendingCount > 0) _offlineBanner(pendingCount),
                          // Class + timing share one row when timings
                          // exist — stacked rows cost a student card.
                          if (calendar != null && calendar.hasMultipleTimings)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(flex: 2, child: _classSelector(ref)),
                                Expanded(
                                  flex: 3,
                                  child:
                                      _timingSelector(calendar, selectedTiming),
                                ),
                              ],
                            )
                          else
                            _classSelector(ref),
                          if (calendar != null &&
                              !(calendarAsync?.isLoading ?? false) &&
                              (calendar.fromCache || calendar.isFallback))
                            _calendarSourceBanner(calendar),
                        ],
                      ),
                    ),
                    ..._recordsSlivers(ref, recordsAsync, calendar, dayState),
                  ],
                ),
              ),
      ),
    );
  }

  /// Compact header (owner video 12 Dec): title + entry icons on one
  /// row. The old PageHeader + entry-button row + pinned stacks left
  /// a ~60px roster sliver; everything above the roster now scrolls
  /// away and starts compact so two student cards fit initially.
  Widget _pageHeader({required bool canView, required bool canManage}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(M360Spacing.md, 0, M360Spacing.md, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'حاضری',
              style: AppTypography.titleLarge,
            ),
          ),
          M360IconButton(
            icon: Icons.refresh,
            tooltip: AppStrings.refresh,
            onPressed: _classId == null
                ? null
                : () {
                    ref.invalidate(academicCalendarProvider);
                    ref.invalidate(classAttendanceProvider(AttendanceParams(
                        classId: _classId!,
                        date: _date,
                        timing: _selectedTiming)));
                  },
          ),
          // Phase 15e: QR card scanning for this class/date/timing.
          M360IconButton(
            icon: Icons.qr_code_scanner,
            tooltip: 'QR حاضری',
            onPressed: _classId == null
                ? null
                : () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => QrAttendanceScreen(
                          classId: _classId!,
                          date: _date,
                          timing: _selectedTiming,
                        ),
                      ),
                    );
                    if (!mounted || _classId == null) return;
                    ref.invalidate(classAttendanceProvider(AttendanceParams(
                        classId: _classId!,
                        date: _date,
                        timing: _selectedTiming)));
                  },
          ),
          if (canView)
            M360IconButton(
              icon: Icons.fact_check_outlined,
              tooltip: 'کس نے حاضری نہیں لگائی',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const WhoDidntMarkScreen(),
                ),
              ),
            ),
          if (canManage)
            M360IconButton(
              icon: Icons.calendar_month_outlined,
              tooltip: 'تعلیمی کیلنڈر',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const AcademicCalendarScreen(),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Slim offline banner: N records waiting in the sync queue.
  Widget _offlineBanner(int count) {
    return Container(
      width: double.infinity,
      color: AppColors.warning,
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.xs),
      child: Row(
        children: [
          const Icon(Icons.cloud_off, color: AppColors.surface, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${AppStrings.pendingSyncBanner}: $count',
              style:
                  AppTypography.labelMedium.copyWith(color: AppColors.surface),
            ),
          ),
        ],
      ),
    );
  }

  /// Inline feedback banner for Scaffold-less usage (see [_snack]).
  Widget _inlineBanner(_Banner banner) {
    return Container(
      width: double.infinity,
      color: banner.color,
      padding:
          const EdgeInsets.symmetric(horizontal: M360Spacing.md, vertical: 10),
      child: Text(
        banner.message,
        style: AppTypography.bodyMedium.copyWith(color: AppColors.surface),
        textAlign: TextAlign.center,
      ),
    );
  }

  /// Class selector: label for a single assignment, dropdown for many.
  /// The selection drives the roster query — picking a class re-keys
  /// [classAttendanceProvider] so only that class's roster is shown.
  Widget _classSelector(WidgetRef ref) {
    final async = ref.watch(teacherAssignedClassesProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.xs, M360Spacing.xs, 0),
      child: async.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(M360Spacing.sm),
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
        error: (_, __) => M360ErrorState(
          message: AppStrings.error,
          onRetry: () => ref.invalidate(teacherAssignedClassesProvider),
        ),
        data: (classes) {
          if (classes.isEmpty) return const SizedBox.shrink();
          if (classes.length == 1) {
            // Plain row, not a card: every pinned-looking block above
            // the roster costs student cards in the first viewport.
            return Row(
              children: [
                Icon(Icons.class_,
                    color: context.fg(AppColors.primary), size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    classes.first.name,
                    style: AppTypography.titleMedium,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            );
          }
          // Guard: a revoked class id must never reach the dropdown value.
          final validValue =
              classes.any((c) => c.id == _classId) ? _classId : null;
          return M360Dropdown<String>(
            label: 'جماعت',
            prefixIcon: Icons.class_,
            items: [
              for (final c in classes)
                M360DropdownItem(value: c.id, label: c.name),
            ],
            value: validValue,
            onChanged: (v) async {
              if (v == _classId) return;
              if (!await _confirmLeaveEdits() || !mounted) {
                // Rebuild so the dropdown snaps back to the class
                // whose unsaved marks the teacher chose to keep.
                if (mounted) setState(() {});
                return;
              }
              setState(() => _classId = v);
            },
          );
        },
      ),
    );
  }

  /// Roster slivers: loading / error / empty / data states, inside
  /// the same CustomScrollView as the control stack.
  List<Widget> _recordsSlivers(
    WidgetRef ref,
    AsyncValue<List<AttendanceRecord>>? recordsAsync,
    AcademicCalendar? calendar,
    CalendarDayState? dayState,
  ) {
    // NOT SliverFillRemaining: it asks the child for intrinsic
    // height, and the design-system states contain shrink-wrapping
    // viewports that cannot answer (rendering assertion).
    Widget fill(Widget child) => SliverToBoxAdapter(
          child: SizedBox(height: 320, child: child),
        );
    if (calendar == null) {
      // Calendar still loading — wait for the real timings/holidays
      // rather than flashing the legacy register.
      return [fill(const M360LoadingState())];
    }
    if (recordsAsync == null) {
      // No class chosen yet — assignments still loading, or none assigned.
      final a = ref.watch(teacherAssignedClassesProvider);
      return [
        fill(a.maybeWhen(
          data: (classes) => classes.isEmpty
              ? _failClosed(AppStrings.noClassAssigned)
              : const M360LoadingState(),
          orElse: () => const M360LoadingState(),
        )),
      ];
    }
    return recordsAsync.when(
      loading: () => [fill(const M360LoadingState())],
      error: (_, __) => [
        fill(M360ErrorState(
          message: AppStrings.error,
          onRetry: _classId == null
              ? () => ref.invalidate(teacherAssignedClassesProvider)
              : () => ref.invalidate(classAttendanceProvider(AttendanceParams(
                  classId: _classId!, date: _date, timing: _selectedTiming))),
        )),
      ],
      data: (records) {
        if (dayState != null && dayState.isClosed) {
          return _closedDaySlivers(records, dayState);
        }
        if (records.isEmpty) {
          return [fill(_failClosed(AppStrings.noData))];
        }
        final query = _rosterSearch.trim().toLowerCase();
        final visible = query.isEmpty
            ? records
            : records
                .where((r) =>
                    r.studentName.toLowerCase().contains(query) ||
                    r.studentRollNo.toLowerCase().contains(query))
                .toList();
        return [
          if (dayState?.kind == CalendarDayKind.annotated)
            SliverToBoxAdapter(child: _annotatedDayBanner(dayState!.holiday!)),
          SliverToBoxAdapter(child: _actionHeader(records)),
          if (visible.isEmpty)
            fill(_failClosed('تلاش سے کوئی طالب علم نہیں ملا',
                description: 'نام یا رول نمبر بدل کر دوبارہ تلاش کریں'))
          else
            SliverPadding(
              padding: const EdgeInsets.only(
                  top: M360Spacing.xs, bottom: M360Spacing.sm),
              sliver: SliverList.builder(
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final record = visible[index];
                  final status = _edits[record.studentId] ?? record.status;
                  return _rosterRow(record, status);
                },
              ),
            ),
        ];
      },
    );
  }

  /// Fail-closed placeholder: message, no data, no actions.
  Widget _failClosed(String message, {String? description}) {
    return M360EmptyState(
      icon: Icons.people_outline,
      title: message,
      description: description ?? '',
    );
  }

  /// Compact action header: date picker + mark-all on ONE row (the
  /// old stacked cards ate the roster viewport — owner video 12 Dec).
  /// Clear-edits appears only while overrides exist.
  Widget _actionHeader(List<AttendanceRecord> base) {
    final dateFormatter = DateFormat('EEEE، d MMMM yyyy', 'ur');
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.xs, M360Spacing.md, M360Spacing.xxs),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                flex: 2,
                child: M360TappableCard(
                  onTap: _pickDate,
                  padding: const EdgeInsets.symmetric(
                      horizontal: M360Spacing.md, vertical: M360Spacing.xs),
                  child: Row(
                    children: [
                      Icon(Icons.calendar_today,
                          color: context.fg(AppColors.primary), size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          dateFormatter.format(_date),
                          style: AppTypography.labelNastaliq,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Button takes the wider share (was date 3 : button
              // 2): at 360px the 2/5 share left ~128dp for icon +
              // label + button padding and the label ellipsised
              // («سب کو حا...», owner screenshot 13 Dec). The date
              // text ellipsises by design; the action label must
              // not. Label also shortened to «سب حاضر کریں».
              Expanded(
                flex: 3,
                child: M360SecondaryButton(
                  label: AppStrings.markAllPresent,
                  icon: Icons.done_all,
                  fullWidth: true,
                  onPressed: () => _bulkSet(base, AttendanceStatus.present),
                ),
              ),
              // Search collapses by default: an always-open field
              // pushed the roster below two visible cards at
              // 360x740 (owner video regression guard).
              IconButton(
                tooltip: 'طالب علم تلاش کریں',
                icon: Icon(_searchOpen ? Icons.search_off : Icons.search,
                    color: context.fg(AppColors.primary)),
                onPressed: () => setState(() {
                  _searchOpen = !_searchOpen;
                  if (!_searchOpen) _rosterSearch = '';
                }),
              ),
            ],
          ),
          if (_searchOpen) ...[
            const SizedBox(height: M360Spacing.xs),
            M360SearchField(
              hint: 'طالب علم کا نام یا رول نمبر تلاش کریں...',
              onChanged: (v) => setState(() => _rosterSearch = v),
            ),
          ],
          if (_edits.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: M360TertiaryButton(
                label: AppStrings.clearEdits,
                onPressed: _clearEdits,
              ),
            ),
        ],
      ),
    );
  }

  /// One roster row: avatar + name + roll, with the rapid segmented control
  /// spanning the full row width underneath (thumb-friendly, one-handed).
  Widget _rosterRow(AttendanceRecord record, AttendanceStatus status,
      {bool readOnly = false}) {
    final color = _colorFor(status);
    final edited = _edits.containsKey(record.studentId);
    return M360Card(
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.xs),
      margin: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.xxs),
      borderColor: color.withValues(alpha: edited ? 0.5 : 0.15),
      child: Column(
        children: [
          Row(
            children: [
              // Avatar — status-tinted initials
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                  border: Border.all(color: color, width: 2),
                ),
                child: Center(
                  child: Text(
                    record.initials,
                    style: AppTypography.titleMedium.copyWith(
                      color: context.fg(color),
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              // Name + roll
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      record.studentName,
                      style: AppTypography.titleMedium.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: M360Spacing.xs, vertical: 2),
                      decoration: BoxDecoration(
                        color: context
                            .fg(AppColors.primary.withValues(alpha: 0.08)),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        'رول: ${record.studentRollNo}',
                        style: AppTypography.labelSmall.copyWith(
                          color: context.fg(AppColors.primary),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Live status dot
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.4),
                      blurRadius: 6,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Rapid segmented control — one tap per student.
          // Order (RTL: right → left): حاضر، چھٹی، غیر حاضر، تاخیر.
          // Edited rows get a stronger border tint (see borderColor above).
          Row(
            children: [
              _statusSegment(record, status, AttendanceStatus.present,
                  flex: 3, readOnly: readOnly),
              _statusSegment(record, status, AttendanceStatus.leave,
                  flex: 3, readOnly: readOnly),
              _statusSegment(record, status, AttendanceStatus.absent,
                  flex: 3, readOnly: readOnly),
              _statusSegment(record, status, AttendanceStatus.late,
                  flex: 2, readOnly: readOnly),
            ],
          ),
        ],
      ),
    );
  }

  /// One segment of the rapid status control: big touch target, one tap.
  Widget _statusSegment(
    AttendanceRecord record,
    AttendanceStatus current,
    AttendanceStatus option, {
    int flex = 3,
    bool readOnly = false,
  }) {
    final color = _colorFor(option);
    final selected = current == option;
    // UI-H2: white label only on the AA-dark fill; unselected label
    // is the fg()-resolved status colour on its 10% tint. No
    // FittedBox — it silently shrank the label below the 15sp
    // readable floor at 360px; the label now stays at the floor
    // and ellipsises only under extreme text scaling.
    final labelColor = selected ? AppColors.surface : context.fg(color);
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        // Selected state for TalkBack (was colour-only).
        child: Semantics(
          button: true,
          selected: selected,
          enabled: !readOnly,
          label: option.urduLabel,
          onTap: readOnly ? null : () => _setStatus(record, option),
          child: ExcludeSemantics(
            child: Material(
              color:
                  selected ? _fillFor(option) : color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                onTap: readOnly ? null : () => _setStatus(record, option),
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  // Min-height, not fixed 48: at text-scale 2.0 the
                  // 15sp Nastaleeq line is 51dp and clipped inside 48.
                  constraints: const BoxConstraints(minHeight: 48),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _iconFor(option),
                        size: 16,
                        color: labelColor,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          option.urduLabel,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.labelCentered.copyWith(
                            fontSize: 15,
                            color: labelColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Timing chips — only rendered when >1 active timing exists, so
  /// single-register tenants see the unchanged screen.
  Widget _timingSelector(
      AcademicCalendar calendar, AttendanceTiming? selected) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.xs, M360Spacing.xs, M360Spacing.md, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final timing in calendar.activeTimings) ...[
              _timingChip(
                  timing,
                  timing.id == selected?.id &&
                      timing.isDefault == (selected?.isDefault ?? false)),
              const SizedBox(width: M360Spacing.xs),
            ],
          ],
        ),
      ),
    );
  }

  Widget _timingChip(AttendanceTiming timing, bool isSelected) {
    final fg = context.fg(AppColors.primary);
    Future<void> select() async {
      if (isSelected) return;
      if (!await _confirmLeaveEdits() || !mounted) return;
      setState(() => _timingId = timing.id);
    }

    // ≥44dp + selected semantics (was ~33.5dp, colour-only state).
    return Semantics(
      button: true,
      selected: isSelected,
      label: timing.label,
      onTap: select,
      child: ExcludeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(M360Radius.pill),
          onTap: select,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(
              horizontal: M360Spacing.sm,
              vertical: M360Spacing.xxs,
            ),
            decoration: BoxDecoration(
              color: isSelected ? fg : Colors.transparent,
              borderRadius: BorderRadius.circular(M360Radius.pill),
              border: Border.all(
                color: isSelected
                    ? fg
                    : Theme.of(context).colorScheme.outlineVariant,
                width: isSelected ? 1.6 : 1,
              ),
            ),
            child: Text(
              timing.label,
              style: AppTypography.labelCenteredSmall.copyWith(
                color: isSelected
                    ? Theme.of(context).colorScheme.onPrimary
                    : Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Honest source banner when the calendar came from cache/fallback.
  Widget _calendarSourceBanner(AcademicCalendar calendar) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
      child: Row(
        children: [
          Icon(Icons.cloud_off, size: 16, color: context.fg(AppColors.warning)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              calendar.isFallback
                  ? 'کیلنڈر لوڈ نہیں ہو سکا — روزانہ حاضری جاری ہے'
                  : 'آف لائن — محفوظ شدہ کیلنڈر دکھایا جا رہا ہے',
              style: AppTypography.labelSmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Annotated day (event/exam/ramadan): banner, marking continues.
  Widget _annotatedDayBanner(AcademicHoliday holiday) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
      child: M360Card(
        child: Row(
          children: [
            Icon(Icons.event_note_outlined,
                color: context.fg(AppColors.primary), size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${holiday.kind.labelUrdu}: ${holiday.titleUrdu}',
                style: AppTypography.labelNastaliq,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Closed day (holiday/eid/weekly-off): no absent-marking. If a
  /// register was already saved for the date (marked before the
  /// holiday was declared) it stays visible read-only; the date chip
  /// still lets the teacher view past registers.
  List<Widget> _closedDaySlivers(
      List<AttendanceRecord> records, CalendarDayState dayState) {
    final saved = records.where((r) => r.id != null).toList();
    final title = dayState.kind == CalendarDayKind.weeklyOff
        ? 'آج چھٹی ہے — ہفتہ وار چھٹی (${urduWeekdayNames[_date.weekday]})'
        : 'آج چھٹی ہے — ${dayState.holiday?.titleUrdu ?? ''}';
    return [
      SliverToBoxAdapter(
        child: Padding(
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
      ),
      if (saved.isEmpty)
        SliverToBoxAdapter(
          child: SizedBox(
            height: 320,
            child: M360EmptyState(
              icon: Icons.event_busy_outlined,
              title: title,
              description:
                  'چھٹی والے دن حاضری نہیں لگائی جاتی — یہ دن غیر حاضری شمار نہیں ہوگا',
            ),
          ),
        )
      else ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                M360Spacing.md, M360Spacing.sm, M360Spacing.md, 0),
            child: M360Card(
              child: Row(
                children: [
                  Icon(Icons.event_busy_outlined,
                      color: context.fg(AppColors.warning), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$title — اس دن کی درج شدہ حاضری صرف دیکھی جا سکتی ہے',
                      style: AppTypography.labelNastaliq,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.only(
              top: M360Spacing.xs, bottom: M360Spacing.sm),
          sliver: SliverList.builder(
            itemCount: saved.length,
            itemBuilder: (context, index) => _rosterRow(
              saved[index],
              saved[index].status,
              readOnly: true,
            ),
          ),
        ),
      ],
    ];
  }

  /// Sticky bottom bar: live status counts + primary save CTA.
  /// Hidden (collapsed) until a roster is loaded.
  /// Phase 13b: WhatsApp queue for today's absentees' parents
  /// (free wa.me route; same permission gate as this screen).
  Future<void> _openAbsenceQueue(List<AttendanceRecord> effective) async {
    final absentees =
        effective.where((r) => r.status == AttendanceStatus.absent).toList();
    if (absentees.isEmpty) return;
    final Map<String, String?> phones;
    try {
      phones = await studentPhonesById(ref);
    } catch (_) {
      if (mounted) {
        _snack('والدین کے نمبر لوڈ نہیں ہو سکے', isError: true);
      }
      return;
    }
    if (!mounted) return;
    final dateLabel = DateFormat('EEEE، d MMMM yyyy', 'ur').format(_date);
    final madrasaName = madrasaNameForMessage(ref);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WhatsAppQueueScreen(
          title: 'غیر حاضر والدین کو پیغام',
          recipients: [
            for (final r in absentees)
              WhatsAppRecipient(
                studentName: r.studentName,
                phone: phones[r.studentId],
                subtitle: 'رول نمبر ${r.studentRollNo}',
                message: absenceMessage(
                  studentName: r.studentName,
                  dateLabel: dateLabel,
                  madrasaName: madrasaName,
                  // Name the register only when several timings exist.
                  timingLabel: (_calendar?.hasMultipleTimings ?? false)
                      ? _selectedTiming?.label
                      : null,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _stickySaveBar(AsyncValue<List<AttendanceRecord>>? recordsAsync) {
    final base = recordsAsync?.valueOrNull;
    if (base == null || base.isEmpty) return const SizedBox.shrink();
    final effective = _effective(base);

    int countOf(AttendanceStatus s) =>
        effective.where((r) => r.status == s).length;

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(
            top: BorderSide(
              color: Theme.of(context).dividerColor.withValues(alpha: 0.5),
            ),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 12,
              offset: const Offset(0, -2),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                _countChip(
                  AppStrings.presentCount,
                  countOf(AttendanceStatus.present),
                  AppColors.present,
                ),
                _countChip(
                  AppStrings.leaveCount,
                  countOf(AttendanceStatus.leave),
                  AppColors.leave,
                ),
                _countChip(
                  AppStrings.absentCount,
                  countOf(AttendanceStatus.absent),
                  AppColors.absent,
                ),
                _countChip(
                  AppStrings.lateCount,
                  countOf(AttendanceStatus.late),
                  AppColors.late,
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Phase 13b: WhatsApp queue for absentees' parents, beside
            // save so the sticky bar keeps its height.
            Row(
              children: [
                if (countOf(AttendanceStatus.absent) > 0) ...[
                  Expanded(
                    child: M360SecondaryButton(
                      // Shortened (owner screenshot 13 Dec):
                      // «WhatsApp پیغام (1)» ellipsised in the
                      // half-width sticky-bar button at 360px; the
                      // chat icon already says what it does.
                      label: 'WhatsApp (${countOf(AttendanceStatus.absent)})',
                      icon: Icons.chat,
                      fullWidth: true,
                      compact: true,
                      onPressed: () => _openAbsenceQueue(effective),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: M360PrimaryButton(
                    label: AppStrings.saveAttendance,
                    icon: Icons.save,
                    fullWidth: true,
                    compact: true,
                    isLoading: _saving,
                    onPressed: _saving ? null : () => _saveAttendance(base),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// One live count cell in the sticky bar.
  Widget _countChip(String label, int value, Color color) {
    return Expanded(
      child: Column(
        children: [
          Text(
            '$value',
            style: AppTypography.titleMedium.copyWith(
              // UI-H2: raw status colour as text measured as low as
              // 1.63:1 (leave amber on white); fg() resolves the
              // AA variant for the ambient brightness.
              color: context.fg(color),
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(
            label,
            style: AppTypography.labelSmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// Simple value holder for the inline Scaffold-less feedback banner.
class _Banner {
  const _Banner(this.message, this.color);

  final String message;
  final Color color;
}

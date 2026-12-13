import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/import/import_fields.dart';
import 'package:madrasa_360/core/widgets/permission_guard.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../data/models/fee.dart';
import '../../../data/models/student.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../../providers/student_provider.dart';
import '../import/import_screen.dart';
import '../students/student_dialogs.dart';
import '../students/student_profile_screen.dart';
import '../students/student_widgets.dart';
import '../../shell/shell_nav.dart';

/// طلبہ کی فہرست — m360 redesign (Phase 10)
///
/// Same providers, same filter dimensions, same create/edit/fee dialogs.
/// Row actions open the student profile hub, the edit dialog, or the fee
/// collection flow. Rendered as an [AppShell] destination: no Scaffold,
/// no AppBar — [PageContainer]/[PageHeader] only.
///
/// Filtering lives in [studentRegisterViewProvider] (REG-P2-042:
/// server-side SQL filtering + LIMIT/OFFSET paging, 50 rows a page)
/// and the search text commits 300 ms after the last keystroke
/// (REG-P3-065); the screen only holds the chips + the committed
/// query + the current page.
class StudentListScreen extends ConsumerStatefulWidget {
  const StudentListScreen({super.key});

  @override
  ConsumerState<StudentListScreen> createState() => _StudentListScreenState();
}

class _StudentListScreenState extends ConsumerState<StudentListScreen> {
  String _selectedClass = 'all';
  String _selectedStatus = 'all'; // all | active | inactive

  /// 0-based server-side page (REG-P2-042). Reset to 0 whenever the
  /// filter changes — a later page of the old filter is meaningless.
  int _page = 0;

  final _searchController = TextEditingController();

  /// The filter this screen is showing: chips + committed query + page.
  StudentRegisterFilter get _filter => StudentRegisterFilter(
        className: _selectedClass,
        status: _selectedStatus,
        query: _committedQuery,
        page: _page,
      );

  /// Debounce (REG-P3-065): keystrokes update the field immediately,
  /// but the filter commits 300 ms after the last keystroke — typing
  /// never refilters (or rebuilds the table) per character.
  Timer? _searchDebounce;

  /// The search text the filter actually uses; only updated by the
  /// debounce timer or the clear action.
  String _committedQuery = '';

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      // A new query starts back at page 0.
      setState(() {
        _committedQuery = value.trim();
        _page = 0;
      });
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  /// Back affordance for deep-pushed routes. Shell destinations get the
  /// shell's own back chevron, so this renders nothing for them.
  List<Widget> _withBack(BuildContext context, List<Widget> actions) {
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    return [
      if (canPop)
        M360IconButton(
          icon: Icons.arrow_back,
          tooltip: 'واپس',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ...actions,
    ];
  }

  /// REG-P3-014: consume a pending command-palette deep link — the
  /// list opens pre-filtered to the tapped record (roll number) instead
  /// of the unfiltered register. The query goes through the server-side
  /// filter, so the record is found even when it is not on the current
  /// page. The link clears itself on consume.
  void _consumeDeepLink() {
    final deepLink = ref.watch(listDeepLinkProvider);
    if (deepLink == null || deepLink.destinationId != 'student-list') return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(listDeepLinkProvider) == null) return;
      ref.read(listDeepLinkProvider.notifier).state = null;
      _searchDebounce?.cancel();
      setState(() {
        _searchController.text = deepLink.query;
        _committedQuery = deepLink.query;
        _page = 0;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    _consumeDeepLink();
    // Server-paged view: filter in, page out (REG-P2-042). The
    // AsyncValue drives loading/error/data — the roster is never held
    // whole in the screen.
    final viewAsync = ref.watch(studentRegisterViewProvider(_filter));
    final total = viewAsync.valueOrNull?.total;

    return PageContainer(
      // The whole page scrolls: the table's card list is shrink-wrapped and
      // cannot live inside a tight Expanded (it overflowed by 115px at
      // 360px with 15 students).
      scrollable: true,
      // Phase 5: pull-to-refresh reloads the register from the server
      // (same invalidate as the header refresh button); errors are
      // swallowed here because the AsyncValue error state renders them.
      onRefresh: () async {
        ref.invalidate(studentRegisterViewProvider(_filter));
        try {
          await ref.read(studentRegisterViewProvider(_filter).future);
        } catch (_) {}
      },
      header: PageHeader(
        title: 'طلبہ',
        breadcrumb: 'منتظم',
        description: total == null
            ? 'طلبہ کی فہرست، تلاش اور فلٹر'
            : 'کل $total طالب علم — فہرست، تلاش اور فلٹر',
        actions: _withBack(context, [
          M360IconButton(
            icon: Icons.refresh,
            tooltip: 'تازہ کریں',
            onPressed: () =>
                ref.invalidate(studentRegisterViewProvider(_filter)),
          ),
          // Phase 13d: bulk import, gated by the create permission
          // (UI-only gate; RLS is the real enforcement).
          PermissionGuard(
            permission: AppPermissions.createStudents,
            child: M360IconButton(
              icon: Icons.upload_file,
              tooltip: 'Excel سے طلبہ لائیں',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const ImportScreen(kind: ImportKind.students),
                ),
              ),
            ),
          ),
          // CODE-M1: create gated like the staff list (was ungated —
          // a view-only user got a working admission dialog and a
          // server refusal at save time).
          PermissionGuard(
            permission: AppPermissions.createStudents,
            child: M360PrimaryButton(
              label: 'نیا طالب علم',
              icon: Icons.person_add,
              onPressed: () => StudentDialogs.showNewAdmission(context, ref),
            ),
          ),
        ]),
      ),
      child: viewAsync.when(
        loading: () => const M360LoadingState(),
        error: (e, _) => M360ErrorState(
          message: 'طلبہ لوڈ کرنے میں خطا ہوئی',
          onRetry: () => ref.invalidate(studentRegisterViewProvider(_filter)),
        ),
        data: (view) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    M360Spacing.md, M360Spacing.xs, M360Spacing.md, 0),
                child: M360SearchField(
                  controller: _searchController,
                  hint: 'نام، والد کا نام یا رول نمبر تلاش کریں…',
                  onChanged: _onSearchChanged,
                ),
              ),
              _FilterChips(
                classNames: view.classNames,
                selectedClass: _selectedClass,
                selectedStatus: _selectedStatus,
                onClassChanged: (v) => setState(() {
                  _selectedClass = v;
                  _page = 0;
                }),
                onStatusChanged: (v) => setState(() {
                  _selectedStatus = v;
                  _page = 0;
                }),
                onClear: () {
                  _searchDebounce?.cancel();
                  setState(() {
                    _selectedClass = 'all';
                    _selectedStatus = 'all';
                    _committedQuery = '';
                    _page = 0;
                    _searchController.clear();
                  });
                },
              ),
              _contentBody(view: view),
              _buildPager(view: view),
            ],
          );
        },
      ),
    );
  }

  Widget _contentBody({required StudentRegisterView view}) {
    final canCreate =
        ref.watch(hasPermissionProvider(AppPermissions.createStudents));
    final filtered = view.students;
    if (filtered.isEmpty) {
      final searching = _searchController.text.trim().isNotEmpty ||
          _selectedClass != 'all' ||
          _selectedStatus != 'all';
      return M360EmptyState(
        icon: Icons.person_off,
        title: 'کوئی طالب علم نہیں ملا',
        description: searching
            ? 'تلاش یا فلٹر تبدیل کر کے دوبارہ کوشش کریں۔'
            : 'پہلا طالب علم شامل کر کے شروع کریں۔',
        actionLabel: searching || !canCreate ? null : 'نیا طالب علم',
        onAction: searching || !canCreate
            ? null
            : () => StudentDialogs.showNewAdmission(context, ref),
      );
    }
    return _StudentTable(students: filtered);
  }

  /// Server-side pager (REG-P2-042): the table shows exactly one
  /// server page (50 rows, no client-side sub-paging), and these
  /// buttons fetch the previous / next page. Hidden when the whole
  /// filtered register fits on one page.
  Widget _buildPager({required StudentRegisterView view}) {
    if (view.total <= kStudentRegisterPageSize && _page == 0) {
      return const SizedBox.shrink();
    }
    final start = _page * kStudentRegisterPageSize + 1;
    final end = _page * kStudentRegisterPageSize + view.students.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          M360Spacing.md, M360Spacing.sm, M360Spacing.md, M360Spacing.xs),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          M360TertiaryButton(
            label: 'پچھلا',
            onPressed: _page == 0 ? null : () => setState(() => _page -= 1),
          ),
          Text(
            '$start–$end / ${view.total}',
            style: AppTypography.bodySmall,
          ),
          M360TertiaryButton(
            label: 'اگلا',
            onPressed: view.hasMore ? () => setState(() => _page += 1) : null,
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Responsive register: sortable table on wide screens, card list
// on narrow ones (handled inside [M360ResponsiveTable]).
// ─────────────────────────────────────────────────────────────

class _StudentTable extends ConsumerWidget {
  final List<Student> students;

  const _StudentTable({required this.students});

  static void _openProfile(BuildContext context, Student s) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StudentProfileScreen(studentId: s.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feeStatusByStudent = ref.watch(feeStatusByStudentProvider);
    return M360ResponsiveTable<Student>(
      rows: students,
      rowId: (s) => s.id,
      // No client-side pageSize: the provider already returns exactly
      // one server page (REG-P2-042); the screen's pager fetches the
      // next one. Internal sub-paging would fight it.
      emptyIcon: Icons.person_off,
      emptyTitle: 'کوئی طالب علم نہیں ملا',
      emptyDescription: 'تلاش یا فلٹر تبدیل کر کے دوبارہ کوشش کریں۔',
      columns: [
        M360TableColumn<Student>(
          title: 'نام',
          value: (s) => s.name,
          sortable: true,
          sortKey: (s) => s.name,
          cell: (s) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StudentAvatar(student: s, radius: 18),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.name,
                        style: AppTypography.titleSmall.copyWith(fontSize: 15)),
                    Text('بن ${s.fatherName}', style: AppTypography.bodySmall),
                  ],
                ),
              ),
            ],
          ),
        ),
        M360TableColumn<Student>(
          title: 'رول نمبر',
          value: (s) => s.rollNo.isEmpty ? '—' : s.rollNo,
          cell: (s) => M360LatinText(s.rollNo.isEmpty ? '—' : s.rollNo),
        ),
        M360TableColumn<Student>(
          title: 'کلاس',
          value: (s) => _shortClassLabel(s.className),
        ),
        M360TableColumn<Student>(
          title: 'سیکشن',
          value: (s) => s.section.isEmpty ? '—' : s.section,
        ),
        M360TableColumn<Student>(
          title: 'حالت',
          value: (s) => s.statusLabel,
          cell: (s) => studentStatusBadge(s.isActive),
        ),
        M360TableColumn<Student>(
          title: 'فیس',
          value: (s) {
            final fee = feeStatusByStudent[s.id];
            return fee == null ? '—' : _feeLabel(fee);
          },
          cell: (s) {
            final fee = feeStatusByStudent[s.id];
            return fee == null
                ? Text('—', style: AppTypography.bodySmall)
                : M360StatusChip.fee(fee: _mapFee(fee));
          },
        ),
      ],
      rowActions: [
        M360TableAction<Student>(
          label: 'پروفائل دیکھیں',
          icon: Icons.visibility,
          onTap: (s) => _openProfile(context, s),
        ),
        // CODE-M1: edit/collect gated (mirror staff list); RLS stays
        // the real enforcement, this only stops offering actions the
        // server will refuse.
        if (ref.watch(hasPermissionProvider(AppPermissions.editStudents)))
          M360TableAction<Student>(
            label: 'ترمیم',
            icon: Icons.edit,
            onTap: (s) => StudentDialogs.showEditStudent(context, ref, s),
          ),
        if (ref.watch(hasPermissionProvider(AppPermissions.collectFees)))
          M360TableAction<Student>(
            label: 'فیس وصول کریں',
            icon: Icons.receipt,
            onTap: (s) => StudentDialogs.showFeeCollection(context, ref, s),
          ),
        if (ref.watch(hasPermissionProvider(AppPermissions.editStudents)))
          M360TableAction<Student>(
            label: 'فعال / غیر فعال',
            icon: Icons.toggle_on,
            onTap: (s) => s.isActive
                ? StudentDialogs.showDeactivateStudent(context, ref, s)
                : StudentDialogs.showReactivateStudent(context, ref, s),
          ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Filter chips: جماعت + حالت (کلاس، درجہ/حالت dimensions)
// ─────────────────────────────────────────────────────────────

class _FilterChips extends StatelessWidget {
  final List<String> classNames;
  final String selectedClass;
  final String selectedStatus;
  final ValueChanged<String> onClassChanged;
  final ValueChanged<String> onStatusChanged;
  final VoidCallback onClear;

  const _FilterChips({
    required this.classNames,
    required this.selectedClass,
    required this.selectedStatus,
    required this.onClassChanged,
    required this.onStatusChanged,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    // Class chips from the ACTUAL register — the old hardcoded
    // display-string list never matched real darja/class names.
    // (Derived in [studentRegisterViewProvider] so the chip list does
    // not collapse when a class is selected.)
    final classChips = <Map<String, String>>[
      {'id': 'all', 'label': 'سب جماعتیں'},
      for (final c in classNames) {'id': c, 'label': _shortClassLabel(c)},
    ];
    final statusChips = <Map<String, String>>[
      {'id': 'all', 'label': 'سب'},
      {'id': 'active', 'label': 'فعال'},
      {'id': 'inactive', 'label': 'غیر فعال'},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ChipRow(
          title: 'جماعت',
          chips: classChips,
          selectedId: selectedClass,
          onChanged: onClassChanged,
        ),
        _ChipRow(
          title: 'حالت',
          chips: statusChips,
          selectedId: selectedStatus,
          onChanged: onStatusChanged,
          statusColors: const {
            'active': AppColors.success,
            'inactive': AppColors.error
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
          child: Align(
            alignment: Alignment.centerLeft,
            child: M360TertiaryButton(
              label: 'فلٹر صاف کریں',
              onPressed: onClear,
            ),
          ),
        ),
      ],
    );
  }
}

class _ChipRow extends StatelessWidget {
  final String title;
  final List<Map<String, String>> chips;
  final String selectedId;
  final ValueChanged<String> onChanged;
  final Map<String, Color> statusColors;

  const _ChipRow({
    required this.title,
    required this.chips,
    required this.selectedId,
    required this.onChanged,
    this.statusColors = const {},
  });

  @override
  Widget build(BuildContext context) {
    // Height is content-derived, never the old fixed 56dp (phase 5
    // fixed-card audit): the horizontal chip list sizes itself from the
    // chip labels, so large text scales no longer clip the chips.
    return Row(
      children: [
        Padding(
          padding: const EdgeInsets.only(
              right: M360Spacing.md, left: M360Spacing.xs),
          child: Text(title,
              style: AppTypography.labelNastaliq.copyWith(fontSize: 15)),
        ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: M360Spacing.xs),
            child: Row(
              children: [
                for (final chip in chips)
                  Builder(
                    builder: (context) {
                      final isSelected = selectedId == chip['id'];
                      final accent =
                          statusColors[chip['id']] ?? AppColors.primary;
                      return Padding(
                        padding: const EdgeInsets.only(left: M360Spacing.xs),
                        child: FilterChip(
                          label: Text(chip['label']!),
                          selected: isSelected,
                          onSelected: (_) => onChanged(chip['id']!),
                          selectedColor: accent.withValues(alpha: 0.18),
                          checkmarkColor: context.fg(accent),
                          labelStyle: AppTypography.labelNastaliq.copyWith(
                            fontSize: 15,
                            color: isSelected
                                ? context.fg(accent)
                                : Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 'درجہ اولیٰ (اول سال)' -> 'درجہ اولیٰ'
String _shortClassLabel(String full) {
  final idx = full.indexOf('(');
  return idx > 0 ? full.substring(0, idx).trim() : full;
}

// ─────────────────────────────────────────────────────────────
// Status mapping onto the canonical m360 chips
// ─────────────────────────────────────────────────────────────

M360FeeStatus _mapFee(FeeStatus s) {
  switch (s) {
    case FeeStatus.paid:
      return M360FeeStatus.paid;
    case FeeStatus.partial:
      return M360FeeStatus.partial;
    case FeeStatus.pending:
      return M360FeeStatus.due;
    case FeeStatus.pastDue:
      return M360FeeStatus.overdue;
  }
}

String _feeLabel(FeeStatus s) {
  switch (s) {
    case FeeStatus.paid:
      return 'ادا شدہ';
    case FeeStatus.partial:
      return 'جزوی';
    case FeeStatus.pending:
      return 'واجب الادا';
    case FeeStatus.pastDue:
      return 'بقایا';
  }
}

// ─────────────────────────────────────────────────────────────
// Fee status aggregation (server aggregate, PERF-C1)
// ─────────────────────────────────────────────────────────────

/// Worst fee status per student from `fee_status_by_student`
/// (082) — one row per student instead of the full fee history.
/// Students with no fee records map to null at the call site.
final feeStatusByStudentProvider = Provider<Map<String, FeeStatus>>((ref) {
  return ref.watch(feeStatusMapProvider).valueOrNull ?? const {};
});

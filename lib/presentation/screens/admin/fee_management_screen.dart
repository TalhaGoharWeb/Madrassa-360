/// طلبہ کی فیس — m360 redesign (Phase 10)
/// Student fee management — the `fees` table register.
///
/// Presentation layer only. Business logic is reused unchanged:
/// [feeRegisterProvider] (Wave G bounded window + server search),
/// [feeNotifierProvider] (save/delete/validation),
/// [allStudentsProvider], the tenant-scoped repository, and the guided
/// collection flow ([CollectFeeScreen]) with the real PDF receipt.
///
/// What changed in Phase 10 (presentation only):
/// * Converted to the admin destination standard — [PageContainer] +
///   [PageHeader] instead of [ShellPageBody] (AppShell owns the only
///   scaffold; destination screens never nest one).
/// * The floating "نیا واؤچر" button moved into the [PageHeader] actions
///   as the screen's single primary CTA.
/// * Voucher deletion (unpaid vouchers only) with destructive
///   confirmation. Paid rows are immutable history — a wrong amount on an
///   unpaid voucher is corrected by deleting and re-issuing.
/// * Loading / empty / error / retry states on every data surface.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/paged_query.dart';
import '../../../core/utils/money_format.dart';
import '../../../data/models/fee.dart';
import '../../shell/shell_nav.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/fee_provider.dart';
import '../../../providers/student_provider.dart';
import '../../viewmodels/finance/financial_views.dart';
import '../finance/collect_fee_screen.dart';
import '../finance/finance_ui.dart';

/// طلبہ کی فیس
class FeeManagementScreen extends ConsumerStatefulWidget {
  const FeeManagementScreen({super.key});

  @override
  ConsumerState<FeeManagementScreen> createState() =>
      _FeeManagementScreenState();
}

class _FeeManagementScreenState extends ConsumerState<FeeManagementScreen> {
  String _statusFilter = 'all';

  /// Debounced server-side search query (Wave G): the register
  /// is a bounded newest-first window, so search must run on
  /// the server to find older rows — not filter a downloaded
  /// full history per keystroke.
  String _searchQuery = '';
  Timer? _searchDebounce;
  final _searchController = TextEditingController();

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _searchQuery = value.trim());
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _openCollect(Fee record) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CollectFeeScreen(fee: record),
      ),
    );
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
  /// register opens pre-filtered to the tapped fee student instead of
  /// the unfiltered register. The link clears itself on consume.
  void _consumeDeepLink() {
    final deepLink = ref.watch(listDeepLinkProvider);
    if (deepLink == null || deepLink.destinationId != 'student_fees') return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(listDeepLinkProvider) == null) return;
      ref.read(listDeepLinkProvider.notifier).state = null;
      setState(() {
        _searchController.text = deepLink.query;
        _searchQuery = deepLink.query;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    _consumeDeepLink();
    final canCreate =
        ref.watch(hasPermissionProvider(AppPermissions.createFees));
    final canCollect =
        ref.watch(hasPermissionProvider(AppPermissions.collectFees));

    return PageContainer(
      scrollable: false,
      header: PageHeader(
        title: 'طلبہ کی فیس',
        breadcrumb: 'مالی',
        description: 'ماہانہ فیس کے واؤچر، وصولی اور بقایاجات کا رجسٹر',
        actions: _withBack(context, [
          if (canCreate)
            M360PrimaryButton(
              label: 'نیا واؤچر',
              icon: Icons.add,
              onPressed: _showVoucherDialog,
            ),
        ]),
      ),
      child: Consumer(
        builder: (context, ref, _) {
          final feeAsync = ref.watch(feeRegisterProvider(_searchQuery));
          return feeAsync.when(
            loading: () => const M360LoadingState(),
            error: (e, _) => M360ErrorState(
              message: 'فیس ریکارڈ لوڈ کرنے میں خطا',
              onRetry: () => ref.invalidate(feeRegisterProvider(_searchQuery)),
            ),
            data: (window) => _buildRegister(window, canCollect, canCreate),
          );
        },
      ),
    );
  }

  Widget _buildRegister(
      BoundedList<Fee> window, bool canCollect, bool canCreate) {
    final records = window.items;
    final filtered = _applyFilters(records);
    // The whole register scrolls as one list, header first. The old
    // fixed-height Column (summary + search + chips + an Expanded list)
    // overflowed by 55px once the uniform grid gave the summary its
    // full measured height: the fixed height squeezed the list instead
    // of scrolling. The header is item 0, so the fee tiles stay lazy
    // (ListView.builder) and the empty state scrolls with the header.
    // Phase 5: pull-to-refresh reloads the register from the server
    // (same invalidate as the fees error retry); errors are swallowed
    // here because the AsyncValue error state renders them.
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(feeRegisterProvider(_searchQuery));
        ref.invalidate(feeAggregateProvider);
        try {
          await ref.read(feeRegisterProvider(_searchQuery).future);
        } catch (_) {}
      },
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: M360Spacing.md),
        itemCount: filtered.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _summaryCards(),
                if (window.hasMore) _windowBanner(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                      M360Spacing.md, M360Spacing.xs, M360Spacing.md, 0),
                  child: M360SearchField(
                    controller: _searchController,
                    hint: 'طالب علم یا جماعت تلاش کریں…',
                    onChanged: _onSearchChanged,
                  ),
                ),
                _statusChips(),
                if (filtered.isEmpty)
                  M360EmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: records.isEmpty
                        ? 'کوئی فیس ریکارڈ نہیں'
                        : 'کوئی ریکارڈ نہیں ملا',
                    description: records.isEmpty
                        ? 'نیا واؤچر بنا کر فیس کا ریکارڈ شروع کریں۔'
                        : 'تلاش یا فلٹر تبدیل کر کے دوبارہ کوشش کریں۔',
                    actionLabel: records.isEmpty && canCreate
                        ? 'نیا واؤچر بنائیں'
                        : null,
                    onAction: records.isEmpty && canCreate
                        ? _showVoucherDialog
                        : null,
                  ),
              ],
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
            child: _feeTile(filtered[i - 1], canCollect, canCreate),
          );
        },
      ),
    );
  }

  List<Fee> _applyFilters(List<Fee> records) {
    var out = records;
    if (_statusFilter != 'all') {
      final status = FeeStatus.values.firstWhere(
        (s) => s.name == _statusFilter,
        orElse: () => FeeStatus.pending,
      );
      out = out.where((r) => r.status == status).toList();
    }
    return out;
  }

  /// Summary from the server aggregate (082), never folded from
  /// the bounded window: collected = POSTED payments this month
  /// only, dues = amount_due - amount_paid over the FULL record.
  /// Unknown (aggregate not loaded) shows «—», never a fake 0 or
  /// a window fold presented as a total.
  Widget _summaryCards() {
    final agg = ref.watch(feeAggregateProvider).valueOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.xs),
      child: M360StatGrid(
        children: [
          M360StatCard(
            value: agg == null ? '—' : formatPK(agg.monthCollected),
            label: 'اس ماہ وصولی',
            icon: Icons.check_circle_outline,
            valueColor: context.fg(AppColors.success),
          ),
          M360StatCard(
            value: agg == null ? '—' : formatPK(agg.outstanding),
            label: 'کل بقایا',
            icon: Icons.pending_outlined,
            valueColor: context.fg(AppColors.warning),
          ),
          M360StatCard(
            value: agg == null ? '—' : '${agg.overdueRecords}',
            label: 'واجب الادا ریکارڈ',
            icon: Icons.warning_amber_outlined,
            valueColor: context.fg(AppColors.error),
          ),
        ],
      ),
    );
  }

  /// Honest window banner (finance PERF-C2 pattern): older rows
  /// exist beyond the bounded window — say so, and point at
  /// search, instead of presenting the window as complete.
  Widget _windowBanner() {
    final message = _searchQuery.isEmpty
        ? 'مزید پرانے ریکارڈ موجود ہیں — یہاں تازہ ترین $feeRegisterLimit '
            'دکھائے جا رہے ہیں۔ پرانا ریکارڈ تلاش سے مل سکتا ہے۔ '
            'مجموعی حساب مکمل ریکارڈ پر مبنی ہے۔'
        : 'تلاش کے مزید نتائج موجود ہیں — تازہ ترین $feeRegisterLimit '
            'دکھائے جا رہے ہیں۔ تلاش مزید مخصوص کریں۔';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(
          M360Spacing.md, 0, M360Spacing.md, M360Spacing.xs),
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.sm, vertical: M360Spacing.xs),
      decoration: BoxDecoration(
        color: context.fg(AppColors.warning).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline,
              size: 18, color: context.fg(AppColors.warning)),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }

  Widget _statusChips() {
    const options = [
      ('all', 'سب'),
      ('paid', 'ادا شدہ'),
      ('partial', 'جزوی'),
      ('pending', 'زیر التواء'),
      ('pastDue', 'واجب الادا'),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.xs),
      child: Row(
        children: [
          for (final (id, label) in options) ...[
            FilterChip(
              label: Text(label),
              selected: _statusFilter == id,
              onSelected: (_) => setState(() => _statusFilter = id),
              selectedColor:
                  context.fg(AppColors.primary.withValues(alpha: 0.15)),
              checkmarkColor: context.fg(AppColors.primary),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  /// Fee row — outstanding balance is the hero number, with a payment
  /// progress bar and the canonical status chip. Tapping opens the
  /// guided collection flow.
  Widget _feeTile(Fee record, bool canCollect, bool canCreate) {
    final view = FeeRecordView(record);
    return Padding(
      padding: const EdgeInsets.only(bottom: M360Spacing.xs),
      child: M360Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(M360Radius.md),
          onTap: canCollect ? () => _openCollect(record) : null,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: context.fg(_tileColor(view).withValues(alpha: 0.1)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(_tileIcon(record.status),
                    color: context.fg(_tileColor(view))),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            // Never a blank title row (phase 11): when
                            // the students join yields no name, say so
                            // instead of leaving an empty gap.
                            record.studentName.trim().isEmpty
                                ? 'نام درج نہیں'
                                : record.studentName,
                            style: AppTypography.titleSmall,
                          ),
                        ),
                        financeChip(view.chipKind),
                      ],
                    ),
                    Text(
                      joinMeta([record.studentClass, view.monthLabel]),
                      style: AppTypography.bodySmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: view.progress,
                        minHeight: 6,
                        color: context.fg(_tileColor(view)),
                        backgroundColor: context
                            .fg(_tileColor(view).withValues(alpha: 0.15)),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'ادا شدہ: ${view.amountPaidLabel}',
                            style: AppTypography.labelSmall
                                .copyWith(color: context.fg(AppColors.success)),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (record.remainingPaisa > 0)
                          Flexible(
                            child: Text(
                              'بقایا: ${view.remainingLabel}',
                              style: AppTypography.labelSmall.copyWith(
                                color: context.fg(AppColors.error),
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (canCreate && record.amountPaidPaisa == 0)
                IconButton(
                  tooltip: 'واؤچر حذف کریں',
                  icon: Icon(Icons.delete_outline,
                      color: context.fg(AppColors.error), size: 20),
                  onPressed: () => _confirmDeleteVoucher(record),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Color _tileColor(FeeRecordView view) {
    switch (view.chipKind) {
      case FinancialChipKind.paid:
        return AppColors.success;
      case FinancialChipKind.partial:
        return AppColors.warning;
      case FinancialChipKind.due:
      case FinancialChipKind.overdue:
        return AppColors.error;
      case FinancialChipKind.draft:
      case FinancialChipKind.posted:
      case FinancialChipKind.cancelled:
        return Theme.of(context).colorScheme.onSurfaceVariant;
    }
  }

  IconData _tileIcon(FeeStatus status) {
    switch (status) {
      case FeeStatus.paid:
        return Icons.check_circle;
      case FeeStatus.partial:
        return Icons.pie_chart;
      case FeeStatus.pending:
        return Icons.schedule;
      case FeeStatus.pastDue:
        return Icons.warning;
    }
  }

  /// Deletes an UNPAID voucher with destructive confirmation. Rows with
  /// any payment are immutable history and cannot be deleted here.
  Future<void> _confirmDeleteVoucher(Fee record) async {
    final confirmed = await showM360ConfirmDialog(
      context,
      title: 'واؤچر حذف کریں',
      message:
          '${isolateLatin(record.studentName)} کے ${FeeRecordView(record).monthLabel} کے واؤچر کو حذف کر دیا جائے گا۔ یہ عمل واپس نہیں ہو سکتا۔',
      confirmLabel: 'حذف کریں',
      danger: true,
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref.read(feeNotifierProvider.notifier).delete(record.id);
      if (!mounted) return;
      showM360SnackBar(context, 'واؤچر حذف کر دیا گیا', isError: false);
    } catch (e) {
      AppLogger().warning(
          '_FeeManagementScreenState._confirmDeleteVoucher failed',
          error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'واؤچر حذف کرنے میں خطا');
    }
  }

  // ── New voucher dialog ──

  /// Real voucher creation. The student comes from the tenant's live
  /// roster and the month from real calendar months — no free-text
  /// names, no hard-coded darja list. Persists through [FeeNotifier.save];
  /// the class shown is the selected student's own class.
  void _showVoucherDialog() {
    showM360Dialog(
      context,
      title: 'نیا واؤچر بنائیں',
      content: const _VoucherForm(),
      actions: const [],
    );
  }
}

/// Voucher form + actions in one stateful widget so the create button
/// always reads the current selection.
class _VoucherForm extends ConsumerStatefulWidget {
  const _VoucherForm();

  @override
  ConsumerState<_VoucherForm> createState() => _VoucherFormState();
}

class _VoucherFormState extends ConsumerState<_VoucherForm>
    with M360DirtyFormMixin {
  // UI-H4: unsaved dialog edits ask before discarding.
  @override
  List<TextEditingController> get dirtyControllers => [_amountController];

  @override
  String get dirtySnapshotExtra => '$_selectedMonth|$_selectedStudentId';

  final _amountController = TextEditingController();
  late final List<String> _monthValues;
  late String _selectedMonth;
  String? _selectedStudentId;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _monthValues = List.generate(6, (i) {
      final d = DateTime(now.year, now.month - i, 1);
      return '${d.year}-${d.month.toString().padLeft(2, '0')}';
    });
    _selectedMonth = _monthValues.first;
  }

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final studentsAsync = ref.watch(allStudentsProvider);
    final students = studentsAsync.valueOrNull ?? [];
    final tenantId = ref.watch(currentTenantIdProvider);

    if (studentsAsync.isLoading) {
      return const M360LoadingState();
    }
    if (studentsAsync.hasError || tenantId == null) {
      return M360ErrorState(
        message: 'طلبہ لوڈ کرنے میں خطا',
        onRetry: () => ref.invalidate(allStudentsProvider),
      );
    }
    return guardForm(Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // REG-P4-003: keyboard/focus traversal for the voucher form —
        // Tab moves student → month → amount → actions in order
        // (desktop/web device pass still owed).
        FocusTraversalGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              M360Dropdown<String>(
                label: 'طالب علم',
                hint: 'طالب علم منتخب کریں',
                value: _selectedStudentId,
                items: [
                  for (final s in students)
                    M360DropdownItem(
                        value: s.id, label: '${s.name} (${s.className})'),
                ],
                onChanged: (v) => setState(() => _selectedStudentId = v),
              ),
              const SizedBox(height: 12),
              M360Dropdown<String>(
                label: 'ماہ',
                value: _selectedMonth,
                items: [
                  for (final m in _monthValues)
                    M360DropdownItem(value: m, label: monthLabelUrdu(m)),
                ],
                onChanged: (v) => setState(() => _selectedMonth = v!),
              ),
              const SizedBox(height: 12),
              M360TextField(
                label: 'رقم',
                hint: 'مثال: 500',
                controller: _amountController,
                keyboardType: TextInputType.number,
                prefixIcon: Icons.payments_outlined,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: M360TertiaryButton(
                label: 'منسوخ کریں',
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: M360PrimaryButton(
                label: 'واؤچر بنائیں',
                isLoading: _saving,
                onPressed: _saving ? null : _create,
              ),
            ),
          ],
        ),
      ],
    ));
  }

  /// Best-effort fee list for the REG-P3-053 duplicate check. The
  /// register is a bounded window (Wave G) and may not contain
  /// this student's voucher, so the check always reads the
  /// student's own rows. A failed check
  /// returns an empty list (guard skipped, logged) rather than blocking
  /// voucher creation on a network error — the server-side unique index
  /// is the airtight backstop.
  Future<List<Fee>> _feesForStudent(String studentId) async {
    try {
      return await ref.read(feesByStudentProvider(studentId).future);
    } catch (e) {
      AppLogger().warning('_VoucherFormState duplicate check failed', error: e);
      return const <Fee>[];
    }
  }

  Future<void> _create() async {
    final students = ref.read(allStudentsProvider).valueOrNull ?? [];
    final tenantId = ref.read(currentTenantIdProvider);
    final amount = double.tryParse(_amountController.text.trim());
    final matches = [
      for (final s in students)
        if (s.id == _selectedStudentId) s
    ];
    if (matches.isEmpty || amount == null || amount <= 0 || tenantId == null) {
      showM360SnackBar(context, 'طالب علم منتخب کریں اور درست رقم درج کریں');
      return;
    }
    final student = matches.first;
    // REG-P3-053: one voucher per student+month. Reject the duplicate
    // here with an honest error. This is a client-side guard only — the
    // airtight backstop is a server-side unique index on
    // (tenant_id, student_id, month) (follow-up, needs a migration).
    // Sweep W2: the voucher mints a real UUID below — Fee(id: '')
    // enqueued an empty entity id that the server rejects as 22P02
    // (and, pre-uuid-column, rebased onto an unrelated row).
    final existingFees = await _feesForStudent(student.id);
    if (!mounted) return;
    final isDuplicate = existingFees.any(
      (f) => f.studentId == student.id && f.month == _selectedMonth,
    );
    if (isDuplicate) {
      showM360SnackBar(
        context,
        'اس طالب علم کا ${monthLabelUrdu(_selectedMonth)} کا واؤچر پہلے سے موجود ہے',
      );
      return;
    }
    // Due on the last day of the selected month.
    final mp = _selectedMonth.split('-');
    final due = DateTime(int.parse(mp[0]), int.parse(mp[1]) + 1, 0);
    final dueStr =
        '${due.year}-${due.month.toString().padLeft(2, '0')}-${due.day.toString().padLeft(2, '0')}';
    setState(() => _saving = true);
    try {
      await ref.read(feeNotifierProvider.notifier).save(Fee(
            id: const Uuid().v4(),
            tenantId: tenantId,
            studentId: student.id,
            studentName: student.name,
            studentClass: student.className,
            month: _selectedMonth,
            amountDue: amount,
            amountPaid: 0,
            dueDate: dueStr,
            status: FeeStatus.pending,
          ));
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      AppLogger().warning('_VoucherFormState._create failed', error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'واؤچر بنانے میں خطا');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

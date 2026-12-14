/// تنخواہ — عملے کی ماہانہ تنخواہ اور پرچی (Phase 14e)
///
/// Month selector, staff list with configured salary + paid/unpaid
/// status, month totals (paid net + remaining), pay flow (gross
/// prefilled from staff salary, advance/absence/other deductions
/// with note, method, date → atomic `salary_pay` RPC → payslip
/// print/share), and per-staff salary history. Paying needs
/// connectivity (RPC path, like donations) — stated in the form,
/// never a fake offline success. Duplicate month is blocked
/// server-side; the UI also hides the pay button once paid.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/design/m360.dart';
import '../../../core/errors/module_error_mapper.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/reports/documents/payslip.dart';
import '../../../core/reports/report_branding.dart';
import '../../../core/reports/urdu_pdf.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/date_utils.dart' as app_date;
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/money_format.dart';
import '../../../data/local/database_provider.dart';
import '../../../data/models/finance.dart';
import '../../../data/models/salary.dart';
import '../../../data/models/staff.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/salary_provider.dart';
import '../../viewmodels/finance/financial_views.dart' show monthLabelUrdu;
import 'finance_ui.dart';

class FinanceSalaryTab extends ConsumerStatefulWidget {
  const FinanceSalaryTab({super.key});

  @override
  ConsumerState<FinanceSalaryTab> createState() => _FinanceSalaryTabState();
}

class _FinanceSalaryTabState extends ConsumerState<FinanceSalaryTab> {
  String _month = salaryMonthOf(DateTime.now());
  String _query = '';
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canPay = ref.watch(hasPermissionProvider(AppPermissions.paySalary));
    final data = ref.watch(salaryMonthProvider(_month));

    return data.when(
      loading: () => const M360LoadingState(),
      error: (e, _) => M360ErrorState(
        message: 'تنخواہ کا ریکارڈ لوڈ کرنے میں خطا — انٹرنیٹ چیک کریں',
        onRetry: () => ref.invalidate(salaryMonthProvider(_month)),
      ),
      data: (rows) {
        final summary = SalaryMonthSummary.of(rows);
        final q = _query.toLowerCase();
        final visible = rows
            .where((r) =>
                q.isEmpty ||
                r.staff.name.toLowerCase().contains(q) ||
                r.staff.designation.toLowerCase().contains(q))
            .toList();
        return RefreshIndicator(
          onRefresh: () async => ref.invalidate(salaryMonthProvider(_month)),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
                M360Spacing.md, M360Spacing.xs, M360Spacing.md, M360Spacing.lg),
            children: [
              _monthSelector(),
              const SizedBox(height: 12),
              M360SearchField(
                controller: _searchController,
                hint: 'عملہ تلاش کریں…',
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
              FinanceSectionHeader(title: '${monthLabelUrdu(_month)} کا خلاصہ'),
              M360StatGrid(
                children: [
                  M360StatCard(
                    value: formatPK(summary.paidNetPaisa / 100),
                    label: 'ادا شدہ تنخواہ',
                    icon: Icons.payments_outlined,
                  ),
                  M360StatCard(
                    value: formatPK(summary.remainingPaisa / 100),
                    label: 'باقی تنخواہ',
                    icon: Icons.pending_actions_outlined,
                  ),
                  M360StatCard(
                    value: '${summary.paidCount} از '
                        '${summary.paidCount + summary.unpaidCount}',
                    label: 'عملہ ادا شدہ',
                    icon: Icons.people_outline,
                  ),
                ],
              ),
              const FinanceSectionHeader(title: 'عملہ'),
              if (visible.isEmpty)
                const M360EmptyState(
                  title: 'کوئی عملہ نہیں ملا',
                  description: 'عملہ شامل کریں تو یہاں تنخواہ نظر آئے گی۔',
                  icon: Icons.people_outline,
                )
              else
                for (final row in visible) _staffRow(row, canPay: canPay),
            ],
          ),
        );
      },
    );
  }

  Widget _monthSelector() {
    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.chevron_right),
          tooltip: 'پچھلا مہینہ',
          onPressed: () =>
              setState(() => _month = shiftSalaryMonth(_month, -1)),
        ),
        Expanded(
          child: Text(
            monthLabelUrdu(_month),
            textAlign: TextAlign.center,
            textDirection: TextDirection.rtl,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.chevron_left),
          tooltip: 'اگلا مہینہ',
          onPressed: () => setState(() => _month = shiftSalaryMonth(_month, 1)),
        ),
      ],
    );
  }

  Widget _staffRow(StaffSalaryRow row, {required bool canPay}) {
    final staff = row.staff;
    final payment = row.payment;
    return Card(
      child: ListTile(
        title: Text(staff.name, textDirection: TextDirection.rtl),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              joinMeta([
                staff.designation,
                staff.department,
                if (row.isPaid)
                  'ادا شدہ: ${formatPK(payment!.netRupees)}'
                else if (row.configuredPaisa > 0)
                  'تنخواہ: ${formatPK(row.configuredPaisa / 100)}'
                else
                  'تنخواہ درج نہیں',
                if (payment?.payslipNumber != null)
                  'پرچی: ${isolateLatin(payment!.payslipNumber ?? '')}',
              ]),
              textDirection: TextDirection.rtl,
            ),
            const SizedBox(height: 8),
            // Wrap, not Row+Spacer: chip + action must never
            // overflow the tile at 360px (test-font metrics caught
            // a 46px overflow); on a real phone they share one line.
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (row.isPaid)
                  const M360StatusChip.fee(fee: M360FeeStatus.paid)
                else
                  const M360StatusChip.fee(fee: M360FeeStatus.due),
                if (canPay && !row.isPaid)
                  M360PrimaryButton(
                    label: 'ادا کریں',
                    compact: true,
                    onPressed: () => _showPaySheet(row),
                  ),
                if (row.isPaid)
                  IconButton(
                    icon: const Icon(Icons.print_outlined),
                    tooltip: 'پرچی پرنٹ کریں',
                    onPressed: () => _printPayslip(staff, payment!),
                  ),
              ],
            ),
          ],
        ),
        onTap: () => _showHistory(staff),
      ),
    );
  }

  void _showHistory(Staff staff) {
    showM360Dialog(
      context,
      title: '${isolateLatin(staff.name)} — تنخواہ کا ریکارڈ',
      content: Consumer(
        builder: (context, ref, _) {
          final history = ref.watch(salaryHistoryProvider(staff.id));
          return history.when(
            loading: () => const M360LoadingState(),
            error: (e, _) => const Text(
              'ریکارڈ لوڈ نہیں ہو سکا — انٹرنیٹ چیک کریں',
              textDirection: TextDirection.rtl,
            ),
            data: (payments) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  joinMeta([
                    staff.designation,
                    staff.department,
                    if ((staff.salary ?? 0) > 0)
                      'موجودہ تنخواہ: ${formatPK(staff.salary!)}',
                  ]),
                  textDirection: TextDirection.rtl,
                ),
                const SizedBox(height: 12),
                if (payments.isEmpty)
                  const Text('ابھی کوئی تنخواہ ادا نہیں ہوئی',
                      textDirection: TextDirection.rtl)
                else
                  for (final p in payments)
                    ListTile(
                      dense: true,
                      title: Text(
                        '${monthLabelUrdu(p.salaryMonth)} — '
                        '${formatPK(p.netRupees)}',
                        textDirection: TextDirection.rtl,
                      ),
                      subtitle: Text(
                        joinMeta([
                          app_date.DateUtils.formatDateUrdu(p.paidOn),
                          p.method.urduLabel,
                          p.payslipNumber,
                          if (p.totalDeductionPaisa > 0)
                            'کٹوتی: ${formatPK(p.totalDeductionRupees)}',
                        ]),
                        textDirection: TextDirection.rtl,
                      ),
                      trailing: docStatusChip(p.status),
                      onTap: () => _printPayslip(staff, p),
                    ),
              ],
            ),
          );
        },
      ),
      actions: const [],
    );
  }

  void _showPaySheet(StaffSalaryRow row) {
    showM360Dialog(
      context,
      title: '${isolateLatin(row.staff.name)} — تنخواہ ادا کریں',
      content: _PaySalaryForm(
        row: row,
        salaryMonth: _month,
        onPaid: (payment, payslipNo) {
          Navigator.of(context).pop();
          ref.invalidate(salaryMonthProvider(_month));
          ref.invalidate(salaryHistoryProvider(row.staff.id));
          _showPayslip(row.staff, payment, payslipNo);
        },
      ),
      actions: const [],
    );
  }

  void _showPayslip(Staff staff, SalaryPayment payment, String? payslipNo) {
    showM360Dialog(
      context,
      title: 'تنخواہ ادا ہو گئی',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            joinMeta([
              staff.name,
              monthLabelUrdu(payment.salaryMonth),
              formatPK(payment.netRupees),
              if (payslipNo != null) 'پرچی نمبر: ${isolateLatin(payslipNo)}',
            ]),
            textDirection: TextDirection.rtl,
          ),
          const SizedBox(height: 16),
          M360PrimaryButton(
            label: 'پرچی پرنٹ / شیئر کریں',
            icon: Icons.print_outlined,
            onPressed: () => _printPayslip(staff, payment),
          ),
        ],
      ),
      actions: const [],
    );
  }

  Future<void> _printPayslip(Staff staff, SalaryPayment payment) async {
    try {
      final tenantId = ref.read(currentTenantIdProvider);
      final db = ref.read(appDatabaseProvider);
      final branding = await loadReportBranding(db, tenantId ?? '');
      final bytes = await PayslipPdf.build(
        branding: branding,
        urdu: UrduPdf(),
        staff: staff,
        payment: payment,
        payslipNo: payment.payslipNumber ?? '—',
        dateLabel: app_date.DateUtils.formatDateUrdu(payment.paidOn),
      );
      await Printing.layoutPdf(onLayout: (_) async => bytes);
    } catch (e) {
      AppLogger()
          .warning('_FinanceSalaryTabState._printPayslip failed', error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'پرنٹ میں خرابی', isError: true);
    }
  }
}

/// Pay form — gross prefilled from the staff salary record,
/// deductions editable with a note, live net preview.
class _PaySalaryForm extends ConsumerStatefulWidget {
  const _PaySalaryForm({
    required this.row,
    required this.salaryMonth,
    required this.onPaid,
  });

  final StaffSalaryRow row;
  final String salaryMonth;
  final void Function(SalaryPayment payment, String? payslipNo) onPaid;

  @override
  ConsumerState<_PaySalaryForm> createState() => _PaySalaryFormState();
}

class _PaySalaryFormState extends ConsumerState<_PaySalaryForm>
    with M360DirtyFormMixin {
  // UI-H4: unsaved dialog edits ask before discarding.
  @override
  List<TextEditingController> get dirtyControllers => [
        _grossController,
        _advanceController,
        _absenceController,
        _otherController,
        _noteController,
        _notesController
      ];

  @override
  String get dirtySnapshotExtra => '$_method|$_date';

  PaymentMethod _method = PaymentMethod.cash;
  DateTime _date = DateTime.now();
  bool _saving = false;

  /// Stable per form instance: a retry after a timeout reuses the
  /// key, so the RPC returns the original row (no double pay).
  final String _idempotencyKey = const Uuid().v4();

  late final TextEditingController _grossController;
  final _advanceController = TextEditingController();
  final _absenceController = TextEditingController();
  final _otherController = TextEditingController();
  final _noteController = TextEditingController();
  final _notesController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final configured = widget.row.configuredPaisa;
    _grossController = TextEditingController(
      text: configured > 0 ? '${configured ~/ 100}' : '',
    );
    for (final c in [
      _grossController,
      _advanceController,
      _absenceController,
      _otherController,
    ]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _grossController.dispose();
    _advanceController.dispose();
    _absenceController.dispose();
    _otherController.dispose();
    _noteController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  int _paisaOf(TextEditingController c) {
    final v = double.tryParse(c.text.trim().replaceAll(',', ''));
    return v == null ? 0 : (v * 100).round();
  }

  int get _grossPaisa => _paisaOf(_grossController);
  int get _advancePaisa => _paisaOf(_advanceController);
  int get _absencePaisa => _paisaOf(_absenceController);
  int get _otherPaisa => _paisaOf(_otherController);
  int get _netPaisa => SalaryMath.netPaisa(
        grossPaisa: _grossPaisa,
        advancePaisa: _advancePaisa,
        absencePaisa: _absencePaisa,
        otherPaisa: _otherPaisa,
      );

  @override
  Widget build(BuildContext context) {
    final staff = widget.row.staff;
    return guardForm(SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            joinMeta([
              staff.designation,
              staff.department,
              monthLabelUrdu(widget.salaryMonth),
            ]),
            textDirection: TextDirection.rtl,
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'کل تنخواہ (روپے)',
            hint: 'مثال: 25000',
            controller: _grossController,
            keyboardType: TextInputType.number,
            prefixIcon: Icons.payments_outlined,
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'پیشگی کٹوتی (روپے)',
            hint: '0',
            controller: _advanceController,
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'غیر حاضری کٹوتی (روپے)',
            hint: '0',
            controller: _absenceController,
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'دیگر کٹوتی (روپے)',
            hint: '0',
            controller: _otherController,
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'کٹوتی کی تفصیل (اختیاری)',
            controller: _noteController,
          ),
          const SizedBox(height: 12),
          M360Dropdown<PaymentMethod>(
            label: 'ذریعہ',
            value: _method,
            items: [
              for (final m in PaymentMethod.values)
                M360DropdownItem(value: m, label: m.urduLabel),
            ],
            onChanged: (v) => setState(() => _method = v!),
          ),
          const SizedBox(height: 12),
          M360DatePicker(
            label: 'تاریخ ادائیگی',
            value: _date,
            formatter: app_date.DateUtils.formatDateUrdu,
            onChanged: (v) {
              if (v != null) setState(() => _date = v);
            },
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'تفصیل (اختیاری)',
            controller: _notesController,
            maxLines: 2,
          ),
          const SizedBox(height: 12),
          Text(
            'ادا شدہ رقم: ${formatPK(_netPaisa / 100)}',
            textDirection: TextDirection.rtl,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            'ادائیگی حتمی ہو گی اور پرچی نمبر سرور سے ملے گا — '
            'اس کے لیے انٹرنیٹ درکار ہے۔',
            textDirection: TextDirection.rtl,
            style: TextStyle(
              fontSize: 15,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: M360TertiaryButton(
                  label: 'منسوخ کریں',
                  onPressed:
                      _saving ? null : () => Navigator.of(context).maybePop(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: M360PrimaryButton(
                  label: 'تنخواہ ادا کریں',
                  isLoading: _saving,
                  onPressed: _saving ? null : _save,
                ),
              ),
            ],
          ),
        ],
      ),
    ));
  }

  Future<void> _save() async {
    final error = SalaryMath.validate(
      grossPaisa: _grossPaisa,
      advancePaisa: _advancePaisa,
      absencePaisa: _absencePaisa,
      otherPaisa: _otherPaisa,
    );
    if (error != null) {
      showM360SnackBar(context, error, isError: true);
      return;
    }
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) {
      showM360SnackBar(context, 'مدرسہ منتخب نہیں', isError: true);
      return;
    }
    setState(() => _saving = true);
    try {
      final paid = await ref.read(salaryRepositoryProvider).paySalary(
            tenantId: tenantId,
            staffId: widget.row.staff.id,
            salaryMonth: widget.salaryMonth,
            grossPaisa: _grossPaisa,
            advancePaisa: _advancePaisa,
            absencePaisa: _absencePaisa,
            otherPaisa: _otherPaisa,
            deductionNote: _noteController.text.trim(),
            method: _method,
            paidOn: _date,
            notes: _notesController.text.trim(),
            idempotencyKey: _idempotencyKey,
          );
      if (!mounted) return;
      widget.onPaid(
        SalaryPayment(
          id: paid.id,
          tenantId: tenantId,
          staffId: widget.row.staff.id,
          expenseId: paid.expenseId,
          salaryMonth: widget.salaryMonth,
          grossPaisa: _grossPaisa,
          advanceDeductionPaisa: _advancePaisa,
          absenceDeductionPaisa: _absencePaisa,
          otherDeductionPaisa: _otherPaisa,
          deductionNote: _noteController.text.trim(),
          netPaisa: _netPaisa,
          method: _method,
          paidOn: _date,
          payslipNumber: paid.payslipNumber,
          notes: _notesController.text.trim(),
        ),
        paid.payslipNumber,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showM360SnackBar(
        context,
        sharedModuleErrorUrdu(
          e,
          tag: 'finance/paySalary',
          fallbackMessage:
              'تنخواہ ادا نہیں ہو سکی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          domainMessages: const {
            'already paid': 'اس مہینے کی تنخواہ پہلے ادا ہو چکی ہے',
          },
          permissionMessage: 'آپ کو تنخواہ ادا کرنے کی اجازت نہیں',
        ),
        isError: true,
      );
    }
  }
}

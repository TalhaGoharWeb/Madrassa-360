/// فیس وصولی کا رہنما بہاؤ — ۴ مراحل
/// Guided fee-collection flow: تفصیل → رقم → تصدیق → رسید.
///
/// Phase 9 migration: this was `_CollectFeeFlow`, pushed with its own
/// nested `Scaffold` + `AppBar`. It now renders inside [ShellPageBody] —
/// the AppShell keeps the only Scaffold/AppBar — and uses the m360
/// component language. Business rules are byte-identical to the
/// pre-redesign implementation:
///
/// * validation: amount > 0 and ≤ remaining (payment method is chosen
///   on the amount step — [PaymentMethod] — and threaded through
///   [IFeeRepository.applyPayment] into the offline payload, REG-P3-052;
///   the online RPC still hardcodes 'cash' server-side, migration
///   follow-up);
/// * persistence through [FeeNotifier.save]; the DB recalculates status;
/// * paid-date stamp, "فیس کی قسم = ماہانہ فیس" label and the
///   `#FEE-<month>-<id6>` receipt-number format are unchanged;
/// * receipt printing goes through the real branded Urdu PDF pipeline
///   ([FeeReceiptPdf.build] → [Printing.layoutPdf]).
///
/// Works both as a shell-hub route and as a standalone pushed screen
/// (dashboard quick actions): [ShellPageBody] restores the back chevron
/// whenever the route can pop.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../core/utils/input_bounds.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/design/m360.dart';
import '../../../core/errors/module_error_mapper.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/reports/data/report_data.dart';
import '../../../core/reports/documents/fee_receipt.dart';
import '../../../core/reports/report_branding.dart';
import '../../../core/reports/urdu_pdf.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/local/database_provider.dart';
import '../../../core/utils/date_utils.dart' as app_date;
import '../../../core/utils/money_format.dart';
import '../../../core/utils/urdu_number_words.dart';
import '../../../data/models/fee.dart';
import '../../../data/models/finance.dart';
import '../../../data/repositories/fee_repository.dart';
import '../../../providers/fee_provider.dart';
import '../../shell/shell_page_body.dart';
import '../../viewmodels/finance/financial_views.dart';

/// One primary CTA per step. Validation rules, the paid-date stamp, the
/// receipt-number format, and the real PDF print path are all identical to
/// the pre-redesign dialogs — only the presentation changed.
class CollectFeeScreen extends ConsumerStatefulWidget {
  final Fee fee;

  const CollectFeeScreen({super.key, required this.fee});

  @override
  ConsumerState<CollectFeeScreen> createState() => _CollectFeeScreenState();
}

class _CollectFeeScreenState extends ConsumerState<CollectFeeScreen> {
  static const _stepLabels = ['تفصیل', 'رقم', 'تصدیق', 'رسید'];

  int _step = 0;
  late final TextEditingController _amountController;
  bool _saving = false;

  /// Payment recorded in step 2 (identical rules to the old dialog).
  double _paidAmount = 0;

  /// Payment method chosen on the amount step (REG-P3-052). Defaults
  /// to cash; threaded through applyPayment into the offline payload.
  PaymentMethod _method = PaymentMethod.cash;

  /// Fee record as returned by the notifier save (step 2 → receipt).
  Fee? _savedFee;

  /// Server-minted receipt number (FEE-YYYY-NNNNNN). Null until the RPC
  /// returns it; empty-pending when the payment is queued offline.
  String? _receiptNo;

  /// True when the payment was queued offline (receipt minted on sync).
  bool _pendingSync = false;

  /// Father name / roll for the receipt (local record; null = omit).
  String? _fatherName;
  String? _rollNo;

  /// Idempotency key for THIS collection attempt (REG-P1-005): minted
  /// once when the flow opens and reused on every retry of the confirm
  /// step (tap-again after a timeout or error). A fresh key per tap
  /// would defeat the server dedupe and double-charge. A new screen
  /// instance — i.e. a new collection — mints a new key.
  late final String _idempotencyKey;

  @override
  void initState() {
    super.initState();
    _idempotencyKey = const Uuid().v4();
    // Pre-fill with the full outstanding balance — the common case.
    _amountController = TextEditingController(
      text: widget.fee.remaining.toString(),
    );
    _loadStudentParticulars();
  }

  Future<void> _loadStudentParticulars() async {
    try {
      final tenantId = ref.read(currentTenantIdProvider);
      if (tenantId == null) return;
      final student = await ReportData(ref.read(appDatabaseProvider))
          .studentById(tenantId, widget.fee.studentId);
      if (!mounted || student == null) return;
      setState(() {
        _fatherName = student.fatherName;
        _rollNo = student.rollNo;
      });
    } catch (e) {
      AppLogger().warning('_loadStudentParticulars failed', error: e);
    }
  }

  /// One status label for app AND PDF (phase 14c): pending sync is
  /// «زیر التواء» everywhere; otherwise derived from the balance.
  String _statusLabel(Fee record) {
    if (_pendingSync) return FeeStatus.pending.urduLabel;
    if (record.remainingPaisa <= 0) return FeeStatus.paid.urduLabel;
    if (record.amountPaidPaisa > 0) return FeeStatus.partial.urduLabel;
    return record.status.urduLabel;
  }

  bool get _provisional =>
      _pendingSync || _receiptNo == null || _receiptNo!.isEmpty;

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  // ── shared helpers (same business rules as the old dialogs) ──

  /// Validation — identical rules to the pre-redesign collection dialog:
  /// amount must be a positive number and not exceed the remaining balance.
  String? _validateAmount(String? value) {
    if (value == null || value.isEmpty) return 'رقم درج کریں';
    final amount = double.tryParse(value);
    if (amount == null || amount <= 0) return 'درست رقم درج کریں';
    final bound = amountBoundError(amount);
    if (bound != null) return bound;
    if ((amount * 100).round() > widget.fee.remainingPaisa) {
      return 'رقم باقی رقم سے زیادہ نہیں ہو سکتی';
    }
    return null;
  }

  void _snack(String message, {bool isError = true}) {
    if (!mounted) return;
    showM360SnackBar(context, message, isError: isError);
  }

  /// Step 2 → save through the idempotent atomic RPC:
  /// [IFeeRepository.applyPayment] calls `fee_apply_payment` — the server
  /// does the increment, guards overpayment, and mints the receipt number.
  /// No client-side read-modify-write, no client-side receipt numbers.
  /// [_idempotencyKey] is minted once per attempt (see the field) and
  /// passed explicitly, so a retry after a timeout returns the original
  /// payment instead of charging again (REG-P1-005).
  Future<void> _confirmPayment() async {
    final error = _validateAmount(_amountController.text);
    if (error != null) {
      _snack(error);
      return;
    }
    final amount = double.parse(_amountController.text);
    // Integer paisa at the call boundary — no double rounding in transit.
    final amountPaisa = (amount * 100).round();
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) {
      _snack('فعال مدرسہ منتخب کریں');
      return;
    }
    setState(() => _saving = true);
    try {
      final repo = ref.read(feeRepositoryProvider);
      final result = await repo.applyPayment(
        feeId: widget.fee.id,
        studentId: widget.fee.studentId,
        amountPaisa: amountPaisa,
        tenantId: tenantId,
        idempotencyKey: _idempotencyKey,
        paymentMethod: _method,
      );
      if (!mounted) return;
      // Refresh the fee from the server-applied totals. When the
      // payment is pending OR the probe could not fetch the fee row
      // (REG-P3-066 totalsUnknown), keep the previously known paid
      // total — never overwrite it with 0-as-fact, which the receipt
      // step would render as "paid 0 / full remaining".
      final refreshed = widget.fee.copyWith(
        // FeePaymentResult is integer paisa; copyWith converts the
        // rupees value back to paisa exactly (2dp).
        amountPaid: result.pending || result.totalsUnknown
            ? widget.fee.amountPaid
            : result.newAmountPaid / 100,
        paidDate: result.pending
            ? widget.fee.paidDate
            : DateTime.now().toIso8601String().substring(0, 10),
        status: result.pending
            ? FeeStatus.pending
            : (result.newAmountPaid >= widget.fee.amountDuePaisa
                ? FeeStatus.paid
                : FeeStatus.partial),
      );
      setState(() {
        _saving = false;
        _paidAmount = amount;
        _savedFee = refreshed;
        _receiptNo = result.receiptNumber;
        _pendingSync = result.pending;
        _step = 3;
      });
      if (result.wasDuplicate) {
        _snack('یہ ادائیگی پہلے ہی ریکارڈ ہو چکی تھی', isError: false);
      } else if (result.pending) {
        _snack('آف لائن محفوظ — سنک پر رسید نمبر ملے گا', isError: false);
      } else {
        _snack(
          '${formatPK(amount)} کی فیس کامیابی سے وصول کر لی گئی',
          isError: false,
        );
      }
      // Invalidate fee lists so the new balance shows everywhere.
      ref.invalidate(feeRegisterProvider);
      ref.invalidate(allFeesProvider);
      ref.invalidate(outstandingFeesWindowProvider);
      ref.invalidate(outstandingFeesProvider);
      ref.invalidate(feeAggregateProvider);
      ref.invalidate(feeStatusMapProvider);
      ref.invalidate(feesByStudentProvider(widget.fee.studentId));
    } on PostgrestException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      // Server-side guards (overpayment, permission) surface here,
      // via the shared mapper (CODE-M4) which also logs.
      _snack(sharedModuleErrorUrdu(
        e,
        tag: 'finance/collectFee',
        fallbackMessage: 'فیس وصول کرنے میں خطا',
        domainMessages: const {'overpayment': 'رقم باقی رقم سے زیادہ ہے'},
        permissionMessage: 'آپ کو فیس وصول کرنے کی اجازت نہیں',
      ));
    } catch (e) {
      AppLogger()
          .warning('_CollectFeeScreenState._confirmPayment failed', error: e);
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('فیس وصول کرنے میں خطا');
    }
  }

  /// Real receipt printing — identical path to the pre-redesign
  /// implementation: branded Urdu PDF from the fee record's real data.
  Future<void> _printReceipt(Fee record) async {
    try {
      final tenantId = ref.read(currentTenantIdProvider);
      final db = ref.read(appDatabaseProvider);
      final branding = await loadReportBranding(db, tenantId ?? '');
      final bytes = await FeeReceiptPdf.build(
        branding: branding,
        urdu: UrduPdf(),
        record: record,
        receiptNo: _provisional ? null : _receiptNo,
        provisional: _provisional,
        statusLabel: _statusLabel(record),
        fatherName: _fatherName,
        rollNo: _rollNo,
        paidAmount: _paidAmount,
        methodLabel: _method.urduLabel,
        monthLabel: monthLabelUrdu(record.month),
      );
      await Printing.layoutPdf(onLayout: (_) async => bytes);
    } catch (e) {
      AppLogger()
          .warning('_CollectFeeScreenState._printReceipt failed', error: e);
      _snack('پرنٹ میں خرابی');
    }
  }

  // ── build ──

  @override
  Widget build(BuildContext context) {
    return ShellPageBody(
      child: Column(
        children: [
          _stepIndicator(),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(M360Spacing.md),
              child: switch (_step) {
                0 => _detailsStep(),
                1 => _amountStep(),
                2 => _confirmStep(),
                _ => _receiptStep(),
              },
            ),
          ),
          _bottomCta(),
        ],
      ),
    );
  }

  /// Step indicator: تفصیل → رقم → تصدیق → رسید.
  Widget _stepIndicator() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'فیس وصول کریں',
            textDirection: TextDirection.rtl,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (var i = 0; i < _stepLabels.length; i++) ...[
                _stepDot(i),
                if (i < _stepLabels.length - 1) _stepConnector(i),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _stepDot(int i) {
    final done = i < _step;
    final active = i == _step;
    final color =
        (done || active) ? AppColors.primary : Theme.of(context).dividerColor;
    return Column(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: done
                ? AppColors.success
                : active
                    ? AppColors.primary
                    : color.withValues(alpha: 0.25),
            shape: BoxShape.circle,
          ),
          child: Center(
            child: done
                ? const Icon(Icons.check, color: Colors.white, size: 18)
                : Text(
                    '${i + 1}',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: active
                              ? Colors.white
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.bold,
                        ),
                  ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          _stepLabels[i],
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: (done || active)
                    ? context.fg(AppColors.primary)
                    : Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
              ),
        ),
      ],
    );
  }

  Widget _stepConnector(int i) {
    final done = i < _step;
    return Expanded(
      child: Container(
        margin: const EdgeInsets.only(bottom: 26, left: 4, right: 4),
        height: 2,
        color:
            done ? AppColors.success : AppColors.divider.withValues(alpha: 0.5),
      ),
    );
  }

  /// Step 0 — تفصیل: student + fee details, outstanding balance as hero.
  Widget _detailsStep() {
    final fee = widget.fee;
    final view = FeeRecordView(fee);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Student header
        M360Card(
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: context.fg(AppColors.primary.withValues(alpha: 0.12)),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.person,
                    color: context.fg(AppColors.primary), size: 30),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(fee.studentName,
                        style: Theme.of(context).textTheme.titleMedium),
                    Text(
                      '${fee.studentClass} - ${view.monthLabel}',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              M360StatusChip.fee(fee: _m360Fee(view.chipKind)),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Outstanding balance — the hero number
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [AppColors.primary, AppColors.primaryDark],
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
            ),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              Text(
                'بقایا رقم',
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: Colors.white),
              ),
              const SizedBox(height: 4),
              Text(
                view.remainingLabel,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 12),
              // Expanded (not spaceAround): the three stats share the row
              // evenly instead of overflowing at 360px.
              Row(
                children: [
                  Expanded(child: _heroStat('کل فیس', view.amountDueLabel)),
                  Expanded(child: _heroStat('ادا شدہ', view.amountPaidLabel)),
                  Expanded(child: _heroStat('آخری تاریخ', fee.dueDate)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _heroStat(String label, String value) {
    final theme = Theme.of(context).textTheme;
    return Column(
      children: [
        Text(
          value,
          textAlign: TextAlign.center,
          style: theme.titleMedium?.copyWith(color: Colors.white),
        ),
        Text(
          label,
          textAlign: TextAlign.center,
          style: theme.labelSmall?.copyWith(color: Colors.white),
        ),
      ],
    );
  }

  /// Step 1 — رقم: amount entry (pre-filled with remaining).
  Widget _amountStep() {
    final fee = widget.fee;
    final view = FeeRecordView(fee);
    // REG-P4-003: keyboard/focus traversal for the amount step — Tab
    // moves amount → method → full-balance action in order (desktop/web
    // device pass still owed).
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: context.fg(AppColors.error.withValues(alpha: 0.08)),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: context.fg(AppColors.error.withValues(alpha: 0.25))),
            ),
            child: Row(
              children: [
                Icon(Icons.account_balance_wallet,
                    color: context.fg(AppColors.error)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'بقایا: ${view.remainingLabel}',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: context.fg(AppColors.error),
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          M360TextField(
            label: 'وصول کی جانے والی رقم',
            controller: _amountController,
            keyboardType: TextInputType.number,
            autofocus: true,
            prefixIcon: Icons.payments_outlined,
            validator: _validateAmount,
          ),
          const SizedBox(height: 12),
          // REG-P3-052: the collector's actually-selected method —
          // threaded through applyPayment into the offline payload.
          M360Dropdown<PaymentMethod>(
            label: 'ادائیگی کا طریقہ',
            value: _method,
            items: [
              for (final m in PaymentMethod.values)
                M360DropdownItem(value: m, label: m.urduLabel),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _method = v);
            },
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: M360TertiaryButton(
              label: 'پوری بقایا رقم',
              onPressed: () => setState(() {
                _amountController.text = fee.remaining.toString();
              }),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'رقم باقی رقم سے زیادہ نہیں ہو سکتی',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  /// Step 2 — تصدیق: review exactly what will be recorded.
  Widget _confirmStep() {
    final fee = widget.fee;
    final view = FeeRecordView(fee);
    final amount = double.tryParse(_amountController.text) ?? 0;
    final afterRemainingPaisa = fee.remainingPaisa - (amount * 100).round();
    final afterRemaining = afterRemainingPaisa / 100;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        M360Card(
          child: Column(
            children: [
              _infoRow(Icons.person, 'طالب علم', fee.studentName),
              _infoRow(Icons.calendar_month, 'مہینہ', view.monthLabel),
              _infoRow(
                  Icons.payments, 'وصول کی جانے والی رقم', formatPK(amount),
                  iconColor: context.fg(AppColors.success)),
              _infoRow(Icons.account_balance_wallet, 'ادائیگی کا طریقہ',
                  _method.urduLabel),
              _infoRow(
                  Icons.pending, 'اس کے بعد بقایا', formatPK(afterRemaining),
                  iconColor: context.fg(afterRemainingPaisa > 0
                      ? AppColors.error
                      : AppColors.success)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'تصدیق کے بعد یہ ادائیگی فوری طور پر ریکارڈ میں محفوظ ہو جائے گی۔',
          style: Theme.of(context).textTheme.bodySmall,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _infoRow(IconData icon, String label, String value,
      {Color? iconColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(icon,
              color: context.fg(
                  iconColor ?? Theme.of(context).colorScheme.onSurfaceVariant),
              size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          Text(value,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  /// Step 3 — رسید: confirmation + receipt details + print.
  Widget _receiptStep() {
    final record = _savedFee ?? widget.fee;
    // Server-minted receipt number (FEE-YYYY-NNNNNN). For an already-paid
    // fee viewed without a new payment, or a payment still queued offline,
    // there is no receipt number to show — display an honest placeholder,
    // never a fabricated one.
    final receiptNo = _provisional ? 'سنک کے بعد جاری ہوگا' : _receiptNo!;
    final paidAt = DateTime.tryParse(record.paidDate ?? '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: context.fg(AppColors.success.withValues(alpha: 0.1)),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
                color: context.fg(AppColors.success.withValues(alpha: 0.3))),
          ),
          child: Column(
            children: [
              Icon(Icons.check_circle,
                  color: context.fg(AppColors.success), size: 56),
              const SizedBox(height: 8),
              Text(
                'ادائیگی کامیاب',
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(color: context.fg(AppColors.success)),
              ),
              const SizedBox(height: 4),
              Text(
                '${formatPK(_paidAmount)} وصول کر لیے گئے',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        M360Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _provisional ? 'عارضی رسید' : 'فیس کی رسید',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const Divider(height: 24),
              if (_provisional) ...[
                Text(
                  'ادائیگی آف لائن محفوظ ہے — رسید نمبر سنک ہونے کے '
                  'بعد جاری ہوگا۔',
                  textDirection: TextDirection.rtl,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: context.fg(AppColors.warning),
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 8),
              ],
              _receiptRow('رسید نمبر', receiptNo),
              _receiptRow('طالب علم کا نام', record.studentName),
              if (_fatherName != null) _receiptRow('ولدیت', _fatherName!),
              if (_rollNo != null) _receiptRow('رول نمبر', _rollNo!),
              _receiptRow('کلاس', record.studentClass),
              _receiptRow('مہینہ', monthLabelUrdu(record.month)),
              _receiptRow('فیس کی قسم', 'ماہانہ فیس'),
              _receiptRow('طریقہ', _method.urduLabel),
              _receiptRow('وصول شدہ رقم', formatPK(_paidAmount)),
              if (urduNumberWords(_paidAmount.round()) != null)
                _receiptRow('رقم حروف میں',
                    '${urduNumberWords(_paidAmount.round())} روپے'),
              _receiptRow('بقایا', formatPK(record.remaining)),
              _receiptRow('حیثیت', _statusLabel(record)),
              _receiptRow(
                  'تاریخ',
                  paidAt == null
                      ? 'درج نہیں'
                      : app_date.DateUtils.formatDateUrdu(paidAt)),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: M360SecondaryButton(
                label: 'بند کریں',
                icon: Icons.close,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: M360PrimaryButton(
                label: 'پرنٹ کریں',
                icon: Icons.print,
                onPressed: () => _printReceipt(record),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _receiptRow(String label, String value) {
    final theme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              '$label:',
              style: theme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              value,
              style: theme.bodyMedium,
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }

  /// One primary CTA per step (back affordance where it makes sense).
  /// Orange ([M360PrimaryButton]) is reserved for the money-moving action.
  Widget _bottomCta() {
    if (_step == 3) return const SizedBox.shrink();

    final Widget primary = switch (_step) {
      0 => M360PrimaryButton(
          label:
              widget.fee.remainingPaisa > 0 ? 'فیس وصول کریں' : 'رسید دیکھیں',
          icon: Icons.payments,
          fullWidth: true,
          onPressed: () {
            if (widget.fee.remainingPaisa > 0) {
              setState(() => _step = 1);
            } else {
              // Fully paid — jump straight to the receipt view. No new
              // payment, so no new receipt number (shown as '—').
              setState(() {
                _savedFee = widget.fee;
                _paidAmount = widget.fee.amountPaid;
                _receiptNo = null;
                _pendingSync = false;
                _step = 3;
              });
            }
          },
        ),
      1 => M360PrimaryButton(
          label: 'جاری رکھیں',
          icon: Icons.arrow_forward,
          fullWidth: true,
          onPressed: () {
            final error = _validateAmount(_amountController.text);
            if (error != null) {
              _snack(error);
              return;
            }
            setState(() => _step = 2);
          },
        ),
      _ => M360PrimaryButton(
          label: 'ادائیگی کی تصدیق کریں',
          icon: Icons.verified,
          fullWidth: true,
          isLoading: _saving,
          onPressed: _saving ? null : _confirmPayment,
        ),
    };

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
        ),
        child: Row(
          children: [
            if (_step > 0 && _step < 3)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: M360SecondaryButton(
                  label: 'واپس',
                  onPressed:
                      _saving ? null : () => setState(() => _step = _step - 1),
                ),
              ),
            Expanded(child: primary),
          ],
        ),
      ),
    );
  }
}

/// Maps the pure-Dart [FinancialChipKind] onto the canonical fee chip.
M360FeeStatus _m360Fee(FinancialChipKind kind) {
  switch (kind) {
    case FinancialChipKind.paid:
      return M360FeeStatus.paid;
    case FinancialChipKind.partial:
      return M360FeeStatus.partial;
    case FinancialChipKind.due:
      return M360FeeStatus.due;
    case FinancialChipKind.overdue:
      return M360FeeStatus.overdue;
    case FinancialChipKind.draft:
    case FinancialChipKind.posted:
    case FinancialChipKind.cancelled:
      return M360FeeStatus.due;
  }
}

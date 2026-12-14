/// عطیات — چندہ، زکوٰۃ، صدقہ، فطرہ، تعمیر (Phase 14b)
///
/// Fund-wise summary (this month + all-time; zakat/fitrana always
/// labelled separately — amanat, never mixed into general totals),
/// recent donations, donor register with per-donor history, and the
/// record flow: donor picker (existing / new inline / anonymous),
/// fund chips, amount, method, date → atomic `donation_record` RPC
/// → receipt with print/share + WhatsApp thank-you (13b helper).
/// Recording needs connectivity (RPC path, like fee collection) —
/// stated in the form, never a fake offline success.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_permissions.dart';
import '../../../core/design/m360.dart';
import '../../../core/errors/module_error_mapper.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/reports/documents/donation_receipt.dart';
import '../../../core/reports/report_branding.dart';
import '../../../core/reports/urdu_pdf.dart';
import '../../../core/services/tenant_context.dart';
import '../../../core/utils/date_utils.dart' as app_date;
import '../../../core/utils/meta_join.dart';
import '../../../core/utils/money_format.dart';
import '../../../core/utils/whatsapp.dart';
import '../../../data/local/database_provider.dart';
import '../../../data/models/donations.dart';
import '../../../core/utils/input_bounds.dart';
import '../../../data/models/finance.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/donations_provider.dart';
import '../whatsapp/whatsapp_queue_screen.dart' show madrasaNameForMessage;
import 'finance_ui.dart';

class FinanceDonationsTab extends ConsumerStatefulWidget {
  const FinanceDonationsTab({super.key});

  @override
  ConsumerState<FinanceDonationsTab> createState() =>
      _FinanceDonationsTabState();
}

class _FinanceDonationsTabState extends ConsumerState<FinanceDonationsTab> {
  String _query = '';
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canRecord =
        ref.watch(hasPermissionProvider(AppPermissions.recordDonations));
    final data = ref.watch(donationsDataProvider);

    return data.when(
      loading: () => const M360LoadingState(),
      error: (e, _) => M360ErrorState(
        message: 'عطیات لوڈ کرنے میں خطا — انٹرنیٹ چیک کریں',
        onRetry: () => ref.invalidate(donationsDataProvider),
      ),
      data: (d) => RefreshIndicator(
        onRefresh: () async => ref.invalidate(donationsDataProvider),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
              M360Spacing.md, M360Spacing.xs, M360Spacing.md, M360Spacing.lg),
          children: [
            Row(
              children: [
                Expanded(
                  child: M360SearchField(
                    controller: _searchController,
                    hint: 'عطیہ دہندہ تلاش کریں…',
                    onChanged: (v) => setState(() => _query = v.trim()),
                  ),
                ),
                if (canRecord) ...[
                  const SizedBox(width: 8),
                  M360PrimaryButton(
                    label: 'نیا عطیہ',
                    icon: Icons.add,
                    onPressed: () => _showRecordSheet(d.donors),
                  ),
                ],
              ],
            ),
            const FinanceSectionHeader(title: 'اس ماہ کا خلاصہ'),
            _fundGrid(FundTotals.thisMonth(d.donations, DateTime.now())),
            const FinanceSectionHeader(title: 'کل عطیات (اب تک)'),
            _fundGrid(FundTotals.of(d.donations)),
            const FinanceSectionHeader(title: 'حالیہ عطیات'),
            ..._recentList(d.donations, canRecord: canRecord, donors: d.donors),
            const FinanceSectionHeader(title: 'عطیہ دہندگان'),
            ..._donorList(d.donors, d.donations, canRecord: canRecord),
          ],
        ),
      ),
    );
  }

  Widget _fundGrid(FundTotals totals) {
    return M360StatGrid(
      children: [
        for (final fund in DonationFund.values)
          M360StatCard(
            value: formatPK(totals[fund] / 100),
            label: fund.isRestricted
                ? '${fund.urduLabel} (امانت)'
                : fund.urduLabel,
            icon: Icons.volunteer_activism_outlined,
          ),
      ],
    );
  }

  List<Widget> _recentList(
    List<Donation> all, {
    required bool canRecord,
    required List<Donor> donors,
  }) {
    final q = _query.toLowerCase();
    final items = all
        .where(
          (d) =>
              q.isEmpty ||
              d.donorLabel.toLowerCase().contains(q) ||
              (d.receiptNumber ?? '').toLowerCase().contains(q),
        )
        .take(30)
        .toList();
    if (items.isEmpty) {
      return [
        M360EmptyState(
          title: 'ابھی کوئی عطیہ درج نہیں',
          description: canRecord
              ? 'پہلا عطیہ درج کر کے آغاز کریں۔'
              : 'نیا عطیہ درج کریں تو یہاں نظر آئے گا۔',
          icon: Icons.volunteer_activism_outlined,
          actionLabel: canRecord && _query.isEmpty ? 'نیا عطیہ درج کریں' : null,
          onAction: canRecord && _query.isEmpty
              ? () => _showRecordSheet(donors)
              : null,
        ),
      ];
    }
    return [
      for (final d in items)
        Card(
          child: ListTile(
            title: Text(
              '${d.donorLabel} — ${formatPK(d.amountRupees)}',
              textDirection: TextDirection.rtl,
            ),
            subtitle: Text(
              joinMeta([
                d.fund.urduLabel,
                d.method.urduLabel,
                app_date.DateUtils.formatDateUrdu(d.receivedOn),
                if (d.receiptNumber != null)
                  'رسید: ${isolateLatin(d.receiptNumber!)}',
              ]),
              textDirection: TextDirection.rtl,
            ),
            trailing: docStatusChip(d.status),
          ),
        ),
    ];
  }

  List<Widget> _donorList(
    List<Donor> donors,
    List<Donation> donations, {
    required bool canRecord,
  }) {
    final q = _query.toLowerCase();
    final items = donors
        .where(
          (d) =>
              q.isEmpty ||
              d.name.toLowerCase().contains(q) ||
              (d.phone ?? '').contains(q),
        )
        .toList();
    if (items.isEmpty) {
      return [
        M360EmptyState(
          title: 'ابھی کوئی عطیہ دہندہ درج نہیں',
          description: 'عطیہ درج کرتے وقت دہندہ خود شامل ہو جائے گا۔',
          icon: Icons.people_outline,
          actionLabel: canRecord && _query.isEmpty ? 'نیا عطیہ درج کریں' : null,
          onAction: canRecord && _query.isEmpty
              ? () => _showRecordSheet(donors)
              : null,
        ),
      ];
    }
    return [
      for (final donor in items)
        Card(
          child: ListTile(
            title: Text(donor.name, textDirection: TextDirection.rtl),
            subtitle: Text(
              joinMeta([
                donor.phone,
                'کل: ${formatPK(_donorTotalPaisa(donor, donations) / 100)}',
              ]),
              textDirection: TextDirection.rtl,
            ),
            trailing: const Icon(Icons.chevron_left),
            onTap: () => _showDonorDetail(donor, donations),
          ),
        ),
    ];
  }

  int _donorTotalPaisa(Donor donor, List<Donation> donations) => donations
      .where((d) => d.donorId == donor.id && d.status == DocStatus.posted)
      .fold(0, (sum, d) => sum + d.amountPaisa);

  void _showDonorDetail(Donor donor, List<Donation> donations) {
    final history = donations.where((d) => d.donorId == donor.id).toList();
    showM360Dialog(
      context,
      title: donor.name,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            joinMeta([
              donor.phone,
              donor.address,
              'کل عطیات: ${formatPK(_donorTotalPaisa(donor, donations) / 100)}',
            ]),
            textDirection: TextDirection.rtl,
          ),
          const SizedBox(height: 12),
          if (history.isEmpty)
            const Text('ابھی کوئی عطیہ درج نہیں',
                textDirection: TextDirection.rtl)
          else
            for (final d in history.take(20))
              ListTile(
                dense: true,
                title: Text(
                  '${d.fund.urduLabel} — ${formatPK(d.amountRupees)}',
                  textDirection: TextDirection.rtl,
                ),
                subtitle: Text(
                  joinMeta([
                    app_date.DateUtils.formatDateUrdu(d.receivedOn),
                    d.receiptNumber,
                  ]),
                  textDirection: TextDirection.rtl,
                ),
                trailing: docStatusChip(d.status),
              ),
        ],
      ),
      actions: const [],
    );
  }

  void _showRecordSheet(List<Donor> donors) {
    showM360Dialog(
      context,
      title: 'نیا عطیہ درج کریں',
      content: _RecordDonationForm(
        donors: donors,
        onRecorded: (donation, receiptNo, donorPhone) {
          Navigator.of(context).pop();
          ref.invalidate(donationsDataProvider);
          _showReceipt(donation, receiptNo, donorPhone);
        },
      ),
      actions: const [],
    );
  }

  void _showReceipt(Donation donation, String? receiptNo, String? donorPhone) {
    final normalized = normalizeWhatsAppNumber(donorPhone);
    showM360Dialog(
      context,
      title: 'عطیہ وصول ہو گیا',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            joinMeta([
              donation.donorLabel,
              donation.fund.urduLabel,
              formatPK(donation.amountRupees),
              if (receiptNo != null) 'رسید نمبر: ${isolateLatin(receiptNo)}',
            ]),
            textDirection: TextDirection.rtl,
          ),
          const SizedBox(height: 16),
          M360PrimaryButton(
            label: 'رسید پرنٹ / شیئر کریں',
            icon: Icons.print_outlined,
            onPressed: () => _printReceipt(donation, receiptNo ?? '—'),
          ),
          if (normalized != null) ...[
            const SizedBox(height: 8),
            M360SecondaryButton(
              label: 'WhatsApp پر شکریہ بھیجیں',
              icon: Icons.chat_outlined,
              onPressed: () async {
                final launcher = ref.read(whatsAppLauncherProvider);
                final ok = await launcher(whatsAppUri(
                  normalized,
                  donationThanksMessage(
                    donorName: donation.donorLabel,
                    amountRupees: donation.amountRupees,
                    fundLabel: donation.fund.urduLabel,
                    receiptNumber: receiptNo,
                    madrasaName: madrasaNameForMessage(ref),
                  ),
                ));
                if (!mounted) return;
                if (!ok) {
                  showM360SnackBar(context, 'WhatsApp نہیں کھل سکا',
                      isError: true);
                }
              },
            ),
          ],
        ],
      ),
      actions: const [],
    );
  }

  Future<void> _printReceipt(Donation donation, String receiptNo) async {
    try {
      final tenantId = ref.read(currentTenantIdProvider);
      final db = ref.read(appDatabaseProvider);
      final branding = await loadReportBranding(db, tenantId ?? '');
      final bytes = await DonationReceiptPdf.build(
        branding: branding,
        urdu: UrduPdf(),
        donation: donation,
        receiptNo: receiptNo,
        dateLabel: app_date.DateUtils.formatDateUrdu(donation.receivedOn),
      );
      await Printing.layoutPdf(onLayout: (_) async => bytes);
    } catch (e) {
      AppLogger()
          .warning('_FinanceDonationsTabState._printReceipt failed', error: e);
      if (!mounted) return;
      showM360SnackBar(context, 'پرنٹ میں خرابی', isError: true);
    }
  }
}

/// Record form — donor mode: existing / new / anonymous.
class _RecordDonationForm extends ConsumerStatefulWidget {
  const _RecordDonationForm({required this.donors, required this.onRecorded});

  final List<Donor> donors;
  final void Function(Donation donation, String? receiptNo, String? donorPhone)
      onRecorded;

  @override
  ConsumerState<_RecordDonationForm> createState() =>
      _RecordDonationFormState();
}

enum _DonorMode { existing, newDonor, anonymous }

class _RecordDonationFormState extends ConsumerState<_RecordDonationForm>
    with M360DirtyFormMixin {
  // UI-H4: unsaved dialog edits ask before discarding.
  @override
  List<TextEditingController> get dirtyControllers => [
        _nameController,
        _phoneController,
        _addressController,
        _amountController,
        _notesController
      ];

  @override
  String get dirtySnapshotExtra =>
      '${_selectedDonor?.id}|$_fund|$_method|$_date';

  _DonorMode _mode = _DonorMode.newDonor;
  Donor? _selectedDonor;
  DonationFund _fund = DonationFund.donation;
  PaymentMethod _method = PaymentMethod.cash;
  DateTime _date = DateTime.now();
  bool _saving = false;

  /// Stable per form instance: a retry after a timeout reuses the
  /// key, so the RPC returns the original row (no double record).
  final String _idempotencyKey = const Uuid().v4();

  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _addressController = TextEditingController();
  final _amountController = TextEditingController();
  final _notesController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return guardForm(SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('نیا دہندہ'),
                selected: _mode == _DonorMode.newDonor,
                onSelected: (_) => setState(() => _mode = _DonorMode.newDonor),
              ),
              ChoiceChip(
                label: const Text('موجودہ دہندہ'),
                selected: _mode == _DonorMode.existing,
                onSelected: (_) => setState(() => _mode = _DonorMode.existing),
              ),
              ChoiceChip(
                label: const Text('گمنام'),
                selected: _mode == _DonorMode.anonymous,
                onSelected: (_) => setState(() => _mode = _DonorMode.anonymous),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_mode == _DonorMode.existing)
            M360Dropdown<Donor>(
              label: 'عطیہ دہندہ منتخب کریں',
              value: _selectedDonor,
              items: [
                for (final d in widget.donors)
                  M360DropdownItem(
                    value: d,
                    label: joinMeta([d.name, d.phone]),
                  ),
              ],
              onChanged: (v) => setState(() => _selectedDonor = v),
            ),
          if (_mode == _DonorMode.newDonor) ...[
            M360TextField(label: 'دہندہ کا نام', controller: _nameController),
            const SizedBox(height: 12),
            M360TextField(
              label: 'فون نمبر (اختیاری)',
              controller: _phoneController,
              keyboardType: TextInputType.phone,
            ),
            const SizedBox(height: 12),
            M360TextField(
              label: 'پتہ (اختیاری)',
              controller: _addressController,
            ),
          ],
          const SizedBox(height: 12),
          const Text('مد منتخب کریں', textDirection: TextDirection.rtl),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final fund in DonationFund.values)
                ChoiceChip(
                  label: Text(fund.urduLabel),
                  selected: _fund == fund,
                  onSelected: (_) => setState(() => _fund = fund),
                ),
            ],
          ),
          const SizedBox(height: 12),
          M360TextField(
            label: 'رقم (روپے)',
            hint: 'مثال: 5000',
            controller: _amountController,
            keyboardType: TextInputType.number,
            prefixIcon: Icons.payments_outlined,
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
            label: 'تاریخ',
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
          const SizedBox(height: 8),
          Text(
            'اندراج حتمی ہو گا اور رسید نمبر سرور سے ملے گا — '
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
                  label: 'عطیہ درج کریں',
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
    final amountRupees =
        double.tryParse(_amountController.text.trim().replaceAll(',', ''));
    if (amountRupees == null || amountRupees <= 0) {
      showM360SnackBar(context, 'درست رقم درج کریں', isError: true);
      return;
    }
    final boundError = amountBoundError(amountRupees) ?? futureDateError(_date);
    if (boundError != null) {
      showM360SnackBar(context, boundError, isError: true);
      return;
    }
    if (_mode == _DonorMode.newDonor && _nameController.text.trim().isEmpty) {
      showM360SnackBar(context, 'دہندہ کا نام درج کریں', isError: true);
      return;
    }
    if (_mode == _DonorMode.existing && _selectedDonor == null) {
      showM360SnackBar(context, 'عطیہ دہندہ منتخب کریں', isError: true);
      return;
    }
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) {
      showM360SnackBar(context, 'مدرسہ منتخب نہیں', isError: true);
      return;
    }
    setState(() => _saving = true);
    try {
      final recorded = await ref
          .read(donationsRepositoryProvider)
          .recordDonation(
            tenantId: tenantId,
            fund: _fund,
            amountPaisa: (amountRupees * 100).round(),
            method: _method,
            receivedOn: _date,
            donorId: _mode == _DonorMode.existing ? _selectedDonor?.id : null,
            donorName: _mode == _DonorMode.newDonor
                ? _nameController.text.trim()
                : null,
            donorPhone: _mode == _DonorMode.newDonor
                ? _phoneController.text.trim()
                : null,
            donorAddress: _mode == _DonorMode.newDonor
                ? _addressController.text.trim()
                : null,
            anonymous: _mode == _DonorMode.anonymous,
            notes: _notesController.text.trim(),
            idempotencyKey: _idempotencyKey,
          );
      if (!mounted) return;
      final donorName = switch (_mode) {
        _DonorMode.anonymous => null,
        _DonorMode.existing => _selectedDonor?.name,
        _DonorMode.newDonor => _nameController.text.trim(),
      };
      final donorPhone = switch (_mode) {
        _DonorMode.anonymous => null,
        _DonorMode.existing => _selectedDonor?.phone,
        _DonorMode.newDonor => _phoneController.text.trim(),
      };
      widget.onRecorded(
        Donation(
          id: recorded.id,
          tenantId: tenantId,
          fund: _fund,
          donorId: recorded.donorId,
          donorName: donorName,
          amountPaisa: (amountRupees * 100).round(),
          method: _method,
          receivedOn: _date,
          receiptNumber: recorded.receiptNumber,
          notes: _notesController.text.trim(),
        ),
        recorded.receiptNumber,
        donorPhone,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showM360SnackBar(
        context,
        sharedModuleErrorUrdu(
          e,
          tag: 'finance/recordDonation',
          fallbackMessage:
              'عطیہ درج نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں',
          permissionMessage: 'آپ کو عطیہ درج کرنے کی اجازت نہیں',
        ),
        isError: true,
      );
    }
  }
}

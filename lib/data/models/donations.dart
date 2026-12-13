/// عطیات — ماڈلز (Phase 14b, migration 070)
///
/// Donations ride the finance `income` table: `source_type` is the
/// fund, posting writes the canonical ledger row with
/// category = fund, so zakat/fitrana (amanat, restricted use) stay
/// separable in every total. Money is integer paisa end-to-end
/// (REG-P2-022); the DB stores NUMERIC(14,2) rupees.
library;

import '../../core/utils/json_parse.dart';

import 'finance.dart';

/// Donation fund — maps 1:1 to `income.source_type` values.
/// 'fee' income is never a donation fund.
enum DonationFund {
  zakat,
  sadqa,
  fitrana,
  donation,
  construction,
  other;

  static DonationFund? fromDb(String? v) {
    for (final f in DonationFund.values) {
      if (f.name == v) return f;
    }
    return null;
  }

  String get dbValue => name;

  String get urduLabel {
    switch (this) {
      case DonationFund.zakat:
        return 'زکوٰۃ';
      case DonationFund.sadqa:
        return 'صدقہ';
      case DonationFund.fitrana:
        return 'فطرہ';
      case DonationFund.donation:
        return 'چندہ';
      case DonationFund.construction:
        return 'تعمیر';
      case DonationFund.other:
        return 'دیگر';
    }
  }

  /// Zakat/fitrana are amanat with restricted use — totals must
  /// always label them separately, never fold into general income.
  bool get isRestricted =>
      this == DonationFund.zakat || this == DonationFund.fitrana;
}

/// A donor record (`public.donors`).
class Donor {
  final String id;
  final String tenantId;
  final String name;
  final String? phone;
  final String? address;
  final String? notes;

  const Donor({
    required this.id,
    required this.tenantId,
    required this.name,
    this.phone,
    this.address,
    this.notes,
  });

  factory Donor.fromJson(Map<String, dynamic> j) => Donor(
        id: jsonString(j['id']),
        tenantId: jsonString(j['tenant_id']),
        name: jsonString(j['name']),
        phone: jsonStringOrNull(j['phone']),
        address: jsonStringOrNull(j['address']),
        notes: jsonStringOrNull(j['notes']),
      );
}

/// One donation — a posted (or draft/void) `income` row in a
/// donation fund.
class Donation {
  final String id;
  final String tenantId;
  final DonationFund fund;
  final String? donorId;

  /// Snapshot of the donor name at recording time; null = anonymous
  /// («گمنام»).
  final String? donorName;

  /// Integer paisa.
  final int amountPaisa;
  final PaymentMethod method;
  final DateTime receivedOn;
  final String? receiptNumber;
  final String? notes;
  final DocStatus status;

  const Donation({
    required this.id,
    required this.tenantId,
    required this.fund,
    this.donorId,
    this.donorName,
    required this.amountPaisa,
    this.method = PaymentMethod.cash,
    required this.receivedOn,
    this.receiptNumber,
    this.notes,
    this.status = DocStatus.posted,
  });

  double get amountRupees => amountPaisa / 100;

  String get donorLabel =>
      (donorName == null || donorName!.trim().isEmpty) ? 'گمنام' : donorName!;

  factory Donation.fromJson(Map<String, dynamic> j) => Donation(
        id: jsonString(j['id']),
        tenantId: jsonString(j['tenant_id']),
        fund: DonationFund.fromDb(jsonStringOrNull(j['source_type'])) ??
            DonationFund.other,
        donorId: jsonStringOrNull(j['donor_id']),
        donorName: jsonStringOrNull(j['donor_name']),
        amountPaisa: jsonPaisa(j['amount']),
        method: PaymentMethod.fromDb(jsonStringOrNull(j['method'])),
        receivedOn:
            DateTime.tryParse(jsonString(j['received_date'])) ?? DateTime.now(),
        receiptNumber: jsonStringOrNull(j['receipt_number']),
        notes: jsonStringOrNull(j['description']),
        status: DocStatus.fromDb(jsonStringOrNull(j['status'])),
      );
}

/// Result of the `donation_record` RPC (070).
class RecordedDonation {
  final String id;
  final String? receiptNumber;
  final String? donorId;

  /// True when an idempotent retry returned the original row.
  final bool alreadyExisted;

  const RecordedDonation({
    required this.id,
    this.receiptNumber,
    this.donorId,
    this.alreadyExisted = false,
  });

  factory RecordedDonation.fromJson(Map<String, dynamic> j) => RecordedDonation(
        id: jsonString(j['id']),
        receiptNumber: jsonStringOrNull(j['receipt_number']),
        donorId: jsonStringOrNull(j['donor_id']),
        alreadyExisted: j['already_existed'] == true,
      );
}

/// Fund-wise totals over POSTED donations only. Restricted funds
/// (zakat/fitrana) are always their own entries — there is
/// deliberately no single "total income" that mixes them in
/// unlabelled; [generalPaisa] excludes them.
class FundTotals {
  /// fund → paisa, every fund present (0 when none).
  final Map<DonationFund, int> byFund;

  const FundTotals(this.byFund);

  int operator [](DonationFund f) => byFund[f] ?? 0;

  int get restrictedPaisa =>
      this[DonationFund.zakat] + this[DonationFund.fitrana];

  int get generalPaisa => DonationFund.values
      .where((f) => !f.isRestricted)
      .fold(0, (sum, f) => sum + this[f]);

  static FundTotals of(Iterable<Donation> donations,
      {DateTime? from, DateTime? to}) {
    final map = {for (final f in DonationFund.values) f: 0};
    for (final d in donations) {
      if (d.status != DocStatus.posted) continue;
      if (from != null && d.receivedOn.isBefore(from)) continue;
      if (to != null && !d.receivedOn.isBefore(to)) continue;
      map[d.fund] = map[d.fund]! + d.amountPaisa;
    }
    return FundTotals(map);
  }

  /// Totals for the calendar month containing [now].
  static FundTotals thisMonth(Iterable<Donation> donations, DateTime now) =>
      of(donations,
          from: DateTime(now.year, now.month),
          to: DateTime(now.year, now.month + 1));
}

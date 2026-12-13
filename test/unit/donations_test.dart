/// عطیات — یونٹ ٹیسٹ (Phase 14b)
/// Fund separation is the core invariant: zakat/fitrana are amanat
/// and must never fold into general totals unlabelled.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/whatsapp.dart';
import 'package:madrasa_360/data/models/donations.dart';
import 'package:madrasa_360/data/models/finance.dart';

Donation _d(
  DonationFund fund,
  int paisa, {
  DocStatus status = DocStatus.posted,
  DateTime? on,
  String? donorId,
}) =>
    Donation(
      id: 'x-${fund.name}-$paisa-${status.name}',
      tenantId: 't1',
      fund: fund,
      donorId: donorId,
      donorName: 'حاجی صاحب',
      amountPaisa: paisa,
      receivedOn: on ?? DateTime(2026, 12, 10),
      status: status,
    );

void main() {
  group('DonationFund', () {
    test('db values map 1:1 to income.source_type fund set', () {
      expect(
        DonationFund.values.map((f) => f.dbValue).toSet(),
        {'donation', 'zakat', 'sadqa', 'fitrana', 'construction', 'other'},
      );
      expect(DonationFund.fromDb('zakat'), DonationFund.zakat);
      // Fee income is never a donation fund.
      expect(DonationFund.fromDb('fee'), isNull);
      expect(DonationFund.fromDb(null), isNull);
    });

    test('zakat and fitrana are the restricted funds', () {
      expect(DonationFund.zakat.isRestricted, isTrue);
      expect(DonationFund.fitrana.isRestricted, isTrue);
      expect(DonationFund.donation.isRestricted, isFalse);
      expect(DonationFund.sadqa.isRestricted, isFalse);
    });
  });

  group('FundTotals', () {
    final rows = [
      _d(DonationFund.zakat, 10000000), // 100,000
      _d(DonationFund.fitrana, 500000), // 5,000
      _d(DonationFund.donation, 2000000), // 20,000
      _d(DonationFund.sadqa, 300000), // 3,000
      _d(DonationFund.construction, 5000000), // 50,000
      _d(DonationFund.zakat, 99900, status: DocStatus.draft),
      _d(DonationFund.donation, 88800, status: DocStatus.voided),
    ];

    test('posted only; restricted kept out of general total', () {
      final t = FundTotals.of(rows);
      expect(t[DonationFund.zakat], 10000000);
      expect(t[DonationFund.fitrana], 500000);
      expect(t.restrictedPaisa, 10500000);
      // General = chanda + sadqa + construction (+ other 0).
      expect(t.generalPaisa, 2000000 + 300000 + 5000000);
      expect(t[DonationFund.other], 0);
    });

    test('thisMonth windows by received date', () {
      final rows2 = [
        _d(DonationFund.donation, 10000, on: DateTime(2026, 12, 1)),
        _d(DonationFund.donation, 20000, on: DateTime(2026, 11, 30)),
        _d(DonationFund.donation, 40000, on: DateTime(2027, 1, 1)),
      ];
      final t = FundTotals.thisMonth(rows2, DateTime(2026, 12, 13));
      expect(t[DonationFund.donation], 10000);
    });
  });

  group('Donation.fromJson', () {
    test('parses income row; anonymous label; paisa exact', () {
      final d = Donation.fromJson({
        'id': 'i1',
        'tenant_id': 't1',
        'source_type': 'fitrana',
        'donor_id': null,
        'donor_name': null,
        'amount': 1234.56,
        'method': 'easypaisa',
        'received_date': '2026-12-10',
        'receipt_number': 'RCP-00000042',
        'description': 'رمضان فطرہ',
        'status': 'posted',
      });
      expect(d.fund, DonationFund.fitrana);
      expect(d.amountPaisa, 123456);
      expect(d.method, PaymentMethod.easypaisa);
      expect(d.donorLabel, 'گمنام');
      expect(d.receiptNumber, 'RCP-00000042');
    });
  });

  group('donationThanksMessage', () {
    test('carries fund, amount, receipt and madrasa', () {
      final msg = donationThanksMessage(
        donorName: 'حاجی محمد رمضان',
        amountRupees: 50000,
        fundLabel: 'زکوٰۃ',
        receiptNumber: 'RCP-00000007',
        madrasaName: 'جامعہ اسلامیہ',
      );
      expect(msg, contains('حاجی محمد رمضان'));
      expect(msg, contains('زکوٰۃ'));
      expect(msg, contains('50,000 روپے'));
      expect(msg, contains('RCP-00000007'));
      expect(msg, contains('جامعہ اسلامیہ'));
    });
  });
}

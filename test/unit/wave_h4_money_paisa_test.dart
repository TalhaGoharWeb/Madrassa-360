/// Wave H4 (Code N4): fee-core money is integer paisa. These tests
/// pin the exact-payment boundary where double rupees drifted:
/// status must flip on paisa equality, never on float residue.
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/observability/app_logger.dart';
import 'package:madrasa_360/core/reports/data/report_models.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/repositories/fee_repository.dart';

Fee _fee({required double due, required double paid}) => Fee(
      id: 'f1',
      tenantId: 't1',
      studentId: 's1',
      studentName: 'طالب علم',
      studentClass: 'درجہ',
      month: '2026-12',
      amountDue: due,
      amountPaid: paid,
      dueDate: '2026-12-10',
      status: FeeStatus.pending,
    );

void main() {
  group('Fee paisa core', () {
    test('exact payment in awkward decimals is paid, remaining 0 paisa', () {
      // 100.10 + 200.20 style sums drift in doubles; paisa must not.
      final fee = _fee(due: 300.30, paid: 100.10 + 200.20);
      expect(fee.amountDuePaisa, 30030);
      expect(fee.amountPaidPaisa, 30030);
      expect(fee.remainingPaisa, 0);
      expect(
        Fee.deriveStatusPaisa(
          amountDuePaisa: fee.amountDuePaisa,
          amountPaidPaisa: fee.amountPaidPaisa,
          dueDate: '2020-01-01',
          today: DateTime(2026, 12, 14),
        ),
        FeeStatus.paid,
      );
    });

    test('one paisa short is NOT paid (past due / partial flip)', () {
      expect(
        Fee.deriveStatusPaisa(
          amountDuePaisa: 100000,
          amountPaidPaisa: 99999,
          dueDate: '2020-01-01',
          today: DateTime(2026, 12, 14),
        ),
        FeeStatus.pastDue,
      );
      expect(
        Fee.deriveStatusPaisa(
          amountDuePaisa: 100000,
          amountPaidPaisa: 99999,
          dueDate: '2099-01-01',
          today: DateTime(2026, 12, 14),
        ),
        FeeStatus.partial,
      );
      expect(
        Fee.deriveStatusPaisa(
          amountDuePaisa: 100000,
          amountPaidPaisa: 100000,
          dueDate: '2020-01-01',
          today: DateTime(2026, 12, 14),
        ),
        FeeStatus.paid,
      );
    });

    test('rupees deriveStatus boundary converts before comparing', () {
      expect(
        Fee.deriveStatus(
          amountDue: 0.30,
          amountPaid: 0.10 + 0.20,
          dueDate: '2020-01-01',
          today: DateTime(2026, 12, 14),
        ),
        FeeStatus.paid,
      );
      expect(
        Fee.deriveStatus(
          amountDue: 1000,
          amountPaid: 999.99,
          dueDate: '2099-01-01',
          today: DateTime(2026, 12, 14),
        ),
        FeeStatus.partial,
      );
    });

    test('fromJson parses numeric strings to paisa; toJson stays rupees', () {
      final fee = Fee.fromJson({
        'id': 'f1',
        'tenant_id': 't1',
        'student_id': 's1',
        'month': '2026-12',
        'amount_due': '1500.50',
        'amount_paid': 1500.50,
        'due_date': '2026-12-10',
      });
      expect(fee.amountDuePaisa, 150050);
      expect(fee.remainingPaisa, 0);
      expect(fee.status, FeeStatus.paid);
      expect(fee.toJson()['amount_due'], 1500.50);
      expect(fee.toJson()['amount_paid'], 1500.50);
    });

    test('copyWith amountPaid rounds to paisa exactly', () {
      final fee = _fee(due: 100, paid: 0).copyWith(amountPaid: 33.33 + 66.67);
      expect(fee.amountPaidPaisa, 10000);
      expect(fee.remainingPaisa, 0);
    });
  });

  group('Report money paisa', () {
    test('balanceDuePaisa exact; outstanding sums paisa', () {
      final inv = ReportInvoice(
        id: 'i1',
        studentId: 's1',
        status: 'issued',
        total: 300.30,
        amountPaid: 100.10 + 200.20,
      );
      expect(inv.balanceDuePaisa, 0);
      final owing = ReportInvoice(
        id: 'i2',
        studentId: 's1',
        status: 'overdue',
        total: 1000,
        amountPaid: 999.99,
      );
      expect(outstandingBalancePaisa([inv, owing]), 1);
      expect(outstandingBalance([inv, owing]), 0.01);
    });

    test('duesLineUrdu threshold is paisa-exact at 50 paisa', () {
      expect(duesLineUrdu(0.50), contains('تمام واجبات ادا ہو چکے ہیں'));
      expect(duesLineUrdu(0.51), contains('بقایا ہیں'));
    });
  });

  group('FeeAggregates paisa', () {
    test('fromJson tolerates string numerics and bad rows', () {
      final agg = FeeAggregates.fromJson({
        'pending': '250.25',
        'pending_count': '3',
        'month_target': 1000,
        'month_collected': 999.99,
        'today_collected': null,
        'outstanding': 0.01,
        'outstanding_records': 1,
        'overdue_records': 0,
        'summary_students': 10,
        'summary_paid_count': 9,
        'summary_pending_count': 1,
        'summary_total_collected': 5000,
        'summary_total_due': 5000.01,
        'top_pending': [
          {'student_name': 'احمد', 'month': '2026-12', 'remaining': '0.01'},
          'bad-row',
        ],
        'recent_paid': const [],
      });
      expect(agg.pendingPaisa, 25025);
      expect(agg.pendingCount, 3);
      expect(agg.monthCollectedPaisa, 99999);
      expect(agg.outstandingPaisa, 1);
      expect(agg.topPending.single.remainingPaisa, 1);
    });
  });

  group('diagnostics export', () {
    test('assembleDiagnostics re-redacts and caps to recent lines', () {
      final out = AppLogger.assembleDiagnostics(
        header: 'h token=abc123',
        chunks: ['old line\n', 'mail a@b.com phone 0300-1234567\n'],
        maxChars: 40,
      );
      expect(out, isNot(contains('abc123')));
      expect(out, isNot(contains('a@b.com')));
      expect(out, isNot(contains('0300-1234567')));
      expect(out, contains('older log lines omitted'));
    });
  });
}

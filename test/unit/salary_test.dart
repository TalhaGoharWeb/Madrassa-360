/// تنخواہ — یونٹ ٹیسٹ (Phase 14e)
/// Net-pay/deduction math, month summary, month shifting,
/// fromJson paisa conversion, paid-row duplicate guard seam.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/models/salary.dart';
import 'package:madrasa_360/data/models/staff.dart';

Staff _staff(String id, {double? salary, bool active = true}) => Staff(
      id: id,
      tenantId: 't1',
      name: 'استاد $id',
      fatherName: 'والد $id',
      designation: 'مدرس',
      phone: '03000000000',
      joiningDate: '2024-01-01',
      salary: salary,
      isActive: active,
    );

SalaryPayment _payment(String staffId, {int netPaisa = 2300000}) =>
    SalaryPayment(
      id: 'sp-$staffId',
      tenantId: 't1',
      staffId: staffId,
      salaryMonth: '2026-12',
      grossPaisa: 2500000,
      advanceDeductionPaisa: 200000,
      netPaisa: netPaisa,
      paidOn: DateTime(2026, 12, 5),
      payslipNumber: 'PAY-00000001',
    );

void main() {
  group('SalaryMath', () {
    test('net = gross − advance − absence − other', () {
      expect(
        SalaryMath.netPaisa(
          grossPaisa: 2500000,
          advancePaisa: 200000,
          absencePaisa: 50000,
          otherPaisa: 25000,
        ),
        2225000,
      );
    });

    test('validate accepts a normal payment', () {
      expect(
        SalaryMath.validate(grossPaisa: 2500000, advancePaisa: 200000),
        isNull,
      );
    });

    test('validate rejects zero/negative gross', () {
      expect(SalaryMath.validate(grossPaisa: 0), isNotNull);
      expect(SalaryMath.validate(grossPaisa: -100), isNotNull);
    });

    test('validate rejects negative deductions', () {
      expect(
        SalaryMath.validate(grossPaisa: 2500000, absencePaisa: -1),
        isNotNull,
      );
    });

    test('validate rejects deductions meeting or exceeding gross', () {
      expect(
        SalaryMath.validate(grossPaisa: 100000, advancePaisa: 100000),
        isNotNull,
      );
      expect(
        SalaryMath.validate(
            grossPaisa: 100000, advancePaisa: 60000, otherPaisa: 50000),
        isNotNull,
      );
    });
  });

  group('SalaryMonthSummary', () {
    test('paid net + remaining configured + counts', () {
      final rows = [
        StaffSalaryRow(
            staff: _staff('a', salary: 25000), payment: _payment('a')),
        StaffSalaryRow(staff: _staff('b', salary: 30000)),
        StaffSalaryRow(staff: _staff('c')),
      ];
      final s = SalaryMonthSummary.of(rows);
      expect(s.paidNetPaisa, 2300000);
      expect(s.remainingPaisa, 3000000);
      expect(s.paidCount, 1);
      expect(s.unpaidCount, 2);
    });

    test('void payment does not count as paid (duplicate guard seam)', () {
      final voided = SalaryPayment(
        id: 'sp-x',
        tenantId: 't1',
        staffId: 'a',
        salaryMonth: '2026-12',
        grossPaisa: 2500000,
        netPaisa: 2500000,
        paidOn: DateTime(2026, 12, 5),
        status: DocStatus.voided,
      );
      final row =
          StaffSalaryRow(staff: _staff('a', salary: 25000), payment: voided);
      expect(row.isPaid, isFalse);
    });
  });

  group('month helpers', () {
    test('salaryMonthOf formats YYYY-MM', () {
      expect(salaryMonthOf(DateTime(2026, 9, 5)), '2026-09');
      expect(salaryMonthOf(DateTime(2026, 12, 31)), '2026-12');
    });

    test('shiftSalaryMonth crosses year boundaries', () {
      expect(shiftSalaryMonth('2026-12', 1), '2027-01');
      expect(shiftSalaryMonth('2026-01', -1), '2025-12');
      expect(shiftSalaryMonth('2026-06', 0), '2026-06');
    });
  });

  group('SalaryPayment.fromJson', () {
    test('rupees → paisa, method/status/month mapped', () {
      final p = SalaryPayment.fromJson({
        'id': 'sp1',
        'tenant_id': 't1',
        'staff_id': 'a',
        'expense_id': 'e1',
        'salary_month': '2026-12',
        'gross_amount': 25000,
        'advance_deduction': 2000.50,
        'absence_deduction': 0,
        'other_deduction': 0,
        'deduction_note': 'پیشگی واپسی',
        'net_amount': 22999.50,
        'method': 'bank_transfer',
        'paid_on': '2026-12-05',
        'status': 'posted',
        'payslip_number': 'PAY-00000003',
        'notes': null,
      });
      expect(p.grossPaisa, 2500000);
      expect(p.advanceDeductionPaisa, 200050);
      expect(p.netPaisa, 2299950);
      expect(p.method, PaymentMethod.bankTransfer);
      expect(p.status, DocStatus.posted);
      expect(p.isPosted, isTrue);
      expect(p.payslipNumber, 'PAY-00000003');
    });
  });
}

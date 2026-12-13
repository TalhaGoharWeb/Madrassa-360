/// Phase 14c: certificates + ID/admit/merit documents.
/// Urdu date words, dues truthfulness, merit ties.
import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/reports/data/report_models.dart';
import 'package:madrasa_360/core/reports/documents/fee_receipt.dart';
import 'package:madrasa_360/core/reports/pdf_kit.dart';
import 'package:madrasa_360/core/reports/report_branding.dart';
import 'package:madrasa_360/core/reports/urdu_pdf.dart';
import 'package:madrasa_360/core/utils/urdu_number_words.dart';
import 'package:madrasa_360/data/models/fee.dart';

ReportInvoice _inv({
  required String status,
  required double total,
  double paid = 0,
  double discount = 0,
}) =>
    ReportInvoice(
      id: 'i-$status-$total-$paid',
      studentId: 's1',
      status: status,
      total: total,
      amountPaid: paid,
      discountTotal: discount,
    );

void main() {
  group('urduNumberWords', () {
    test('units, tens, hundreds, thousands, lakh', () {
      expect(urduNumberWords(0), 'صفر');
      expect(urduNumberWords(1), 'ایک');
      expect(urduNumberWords(15), 'پندرہ');
      expect(urduNumberWords(99), 'ننانوے');
      expect(urduNumberWords(100), 'ایک سو');
      expect(urduNumberWords(115), 'ایک سو پندرہ');
      expect(urduNumberWords(2026), 'دو ہزار چھبیس');
      expect(urduNumberWords(2015), 'دو ہزار پندرہ');
      expect(urduNumberWords(100000), 'ایک لاکھ');
      expect(urduNumberWords(150000), 'ایک لاکھ پچاس ہزار');
    });

    test('out of range returns null, never a wrong word', () {
      expect(urduNumberWords(-1), isNull);
      expect(urduNumberWords(100000000), isNull);
    });
  });

  group('urduDateWords / urduDateShort', () {
    test('DOB in words', () {
      expect(urduDateWords('2015-01-15'), 'پندرہ جنوری دو ہزار پندرہ');
      expect(urduDateWords('2026-12-13'), 'تیرہ دسمبر دو ہزار چھبیس');
      expect(urduDateShort('2026-12-13'), '13 دسمبر 2026');
    });

    test('invalid dates return null / raw, never invented', () {
      expect(urduDateWords(null), isNull);
      expect(urduDateWords(''), isNull);
      expect(urduDateWords('2026-02-30'), isNull);
      expect(urduDateWords('not-a-date'), isNull);
      expect(urduDateShort(null), isNull);
    });
  });

  group('outstandingBalance truthfulness', () {
    test('only issued/partially_paid/overdue count', () {
      final dues = outstandingBalance([
        _inv(status: 'issued', total: 1000),
        _inv(status: 'partially_paid', total: 1000, paid: 400),
        _inv(status: 'overdue', total: 500),
        _inv(status: 'draft', total: 9000),
        _inv(status: 'cancelled', total: 9000),
        _inv(status: 'void', total: 9000),
        _inv(status: 'paid', total: 9000, paid: 9000),
      ]);
      expect(dues, 2100);
    });

    test('discount is not subtracted twice (total is already net)', () {
      // Server: total = subtotal − discount + tax; balance = total − paid.
      final dues = outstandingBalance([
        _inv(status: 'issued', total: 800, paid: 0, discount: 200),
      ]);
      expect(dues, 800);
    });

    test('overpaid invoice floors at zero, never offsets others', () {
      final dues = outstandingBalance([
        _inv(status: 'issued', total: 100, paid: 500),
        _inv(status: 'issued', total: 300),
      ]);
      expect(dues, 300);
    });

    test('clearance sentence only when actually clear', () {
      expect(duesLineUrdu(0), contains('تمام واجبات ادا ہو چکے ہیں'));
      final owing = duesLineUrdu(1500);
      expect(owing, contains('1500'));
      expect(owing, contains('بقایا'));
      expect(owing, isNot(contains('تمام واجبات ادا')));
    });
  });

  group('fee receipt (phase 14c)', () {
    test('amount in Urdu words', () {
      expect(FeeReceiptPdf.amountInWords(1500), 'ایک ہزار پانچ سو روپے');
      expect(FeeReceiptPdf.amountInWords(4050), 'چار ہزار پچاس روپے');
      expect(FeeReceiptPdf.amountInWords(0), 'صفر روپے');
    });

    test('no tofu glyphs survive the PDF rendering boundary', () {
      expect(PdfBuildScope.sanitize('رسید نمبر: —'), 'رسید نمبر: -');
      expect(PdfBuildScope.sanitize('a–b'), 'a-b');
    });

    Fee fee() => const Fee(
          id: 'f1',
          tenantId: 't1',
          studentId: 's1',
          studentName: 'احمد',
          studentClass: 'جماعت الف',
          month: '2026-12',
          amountDue: 1500,
          amountPaid: 1500,
          dueDate: '2026-12-10',
          paidDate: '2026-12-13',
          status: FeeStatus.paid,
        );

    const branding = ReportBranding(
      name: 'Test Madrassa',
      nameUrdu: 'ٹیسٹ مدرسہ',
      primary: Color(0xFF0E7C5B),
      secondary: Color(0xFF14532D),
      accent: Color(0xFFF59E0B),
    );

    test('provisional receipt PDF builds without a receipt number', () async {
      final bytes = await FeeReceiptPdf.build(
        branding: branding,
        urdu: UrduPdf(),
        record: fee(),
        receiptNo: null,
        provisional: true,
        statusLabel: 'زیر التواء',
        fatherName: 'محمد اسلم',
        rollNo: 'D-2026-001',
        paidAmount: 1500,
        monthLabel: 'دسمبر 2026',
      );
      expect(bytes.length, greaterThan(1000));
    });

    test('posted receipt PDF builds with server receipt number', () async {
      final bytes = await FeeReceiptPdf.build(
        branding: branding,
        urdu: UrduPdf(),
        record: fee(),
        receiptNo: 'FEE-2026-000123',
        statusLabel: 'ادا شدہ',
        fatherName: 'محمد اسلم',
        rollNo: 'D-2026-001',
        paidAmount: 1500,
        monthLabel: 'دسمبر 2026',
      );
      expect(bytes.length, greaterThan(1000));
    });
  });

  group('merit ranking ties', () {
    ExamOutcome o(String id, double obtained, double total) {
      final e = ExamOutcome(studentId: id, studentName: id, rollNo: id);
      e.obtained = obtained;
      e.total = total;
      e.hasMarks = total > 0;
      return e;
    }

    test('equal totals share a position; next rank is dense', () {
      final a = o('a', 90, 100);
      final b = o('b', 90, 100);
      final c = o('c', 80, 100);
      final d = o('d', 0, 0); // no marks — unranked
      assignDensePositions([a, b, c, d]);
      expect(a.position, 1);
      expect(b.position, 1);
      expect(c.position, 2);
      expect(d.position, 0);
    });
  });
}

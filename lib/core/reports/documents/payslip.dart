/// تنخواہ کی پرچی — PDF بلڈر (Phase 14e)
/// Payslip PDF builder (offline, tenant-branded), mirroring the
/// donation receipt pipeline. Every row comes from the real
/// recorded salary payment — payslip number is the server-minted
/// one from the `salary_pay` RPC, never invented client-side.

import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;

import '../../../core/utils/money_format.dart';
import '../../../core/utils/urdu_number_words.dart';
import '../../../data/models/finance.dart';
import '../../../data/models/salary.dart';
import '../../../data/models/staff.dart';
import '../../../presentation/viewmodels/finance/financial_views.dart'
    show monthLabelUrdu;
import '../pdf_kit.dart';
import '../report_branding.dart';
import '../urdu_pdf.dart';
import 'document_helpers.dart';

class PayslipPdf {
  PayslipPdf._();

  /// Net amount in Urdu words: «پچیس ہزار روپے». Null when out of
  /// the converter's range (row then omitted, never wrong).
  static String? amountInWords(int netPaisa) {
    final words = urduNumberWords((netPaisa / 100).round());
    return words == null ? null : '$words روپے';
  }

  static Future<Uint8List> build({
    required ReportBranding branding,
    required UrduPdf urdu,
    required Staff staff,
    required SalaryPayment payment,
    required String payslipNo,
    required String dateLabel,
  }) async {
    final words = amountInWords(payment.netPaisa);
    return PdfKit.build(
      branding: branding,
      urdu: urdu,
      titleUr: 'تنخواہ کی پرچی',
      titleEn: 'Salary Payslip',
      subtitleUr: payslipNo,
      body: (s) async {
        return <pw.Widget>[
          await s.sectionTitle('پرچی کی تفصیل', 'Payslip details'),
          await fieldRow(s, 'پرچی نمبر', payslipNo),
          await fieldRow(s, 'نام', staff.name),
          await fieldRow(s, 'عہدہ', staff.designation),
          if (staff.department != null && staff.department!.trim().isNotEmpty)
            await fieldRow(s, 'شعبہ', staff.department!),
          await fieldRow(
              s, 'تنخواہ کا مہینہ', monthLabelUrdu(payment.salaryMonth)),
          await fieldRow(s, 'کل تنخواہ', formatPK(payment.grossRupees)),
          if (payment.advanceDeductionPaisa > 0)
            await fieldRow(s, 'پیشگی کٹوتی',
                formatPK(payment.advanceDeductionPaisa / 100)),
          if (payment.absenceDeductionPaisa > 0)
            await fieldRow(s, 'غیر حاضری کٹوتی',
                formatPK(payment.absenceDeductionPaisa / 100)),
          if (payment.otherDeductionPaisa > 0)
            await fieldRow(
                s, 'دیگر کٹوتی', formatPK(payment.otherDeductionPaisa / 100)),
          if (payment.deductionNote != null &&
              payment.deductionNote!.trim().isNotEmpty)
            await fieldRow(s, 'کٹوتی کی تفصیل', payment.deductionNote!),
          await fieldRow(s, 'ادا شدہ رقم', formatPK(payment.netRupees)),
          if (words != null) await fieldRow(s, 'رقم حروف میں', words),
          await fieldRow(s, 'ذریعہ', payment.method.urduLabel),
          await fieldRow(s, 'تاریخ ادائیگی', dateLabel),
          if (payment.notes != null && payment.notes!.trim().isNotEmpty)
            await fieldRow(s, 'تفصیل', payment.notes!),
          pw.SizedBox(height: 28),
          await s.signatureRow(['دستخط وصول کنندہ', 'مہر']),
        ];
      },
    );
  }
}

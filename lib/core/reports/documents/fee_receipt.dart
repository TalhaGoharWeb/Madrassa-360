/// فیس رسید — PDF بلڈر
/// Fee receipt PDF builder (offline, tenant-branded).
///
/// Every row comes from the real [Fee] record — never invented names,
/// dates or amounts. A payment still queued offline has NO server
/// receipt number yet: the document is then titled «عارضی رسید» and
/// says the number will be issued after sync — never a blank or
/// placeholder number pretending to be final (phase 14c).

import 'dart:typed_data';

import 'package:flutter/material.dart' show Color;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/utils/money_format.dart';
import '../../../core/utils/urdu_number_words.dart';
import '../../../data/models/fee.dart';
import '../pdf_kit.dart';
import '../report_branding.dart';
import '../urdu_pdf.dart';
import 'document_helpers.dart';

class FeeReceiptPdf {
  FeeReceiptPdf._();

  /// Money on the receipt — canonical [formatPK], identical to every
  /// other financial surface.
  static String _rs(double v) => formatPK(v);

  /// Amount in Urdu words: «ایک ہزار پانچ سو روپے». Null when the
  /// amount is out of the converter's range (row then omitted).
  static String? amountInWords(double v) {
    final words = urduNumberWords(v.round());
    return words == null ? null : '$words روپے';
  }

  /// Builds a one-page branded fee receipt for [record].
  ///
  /// [receiptNo] is the server-minted number; pass null with
  /// [provisional] true for an offline-queued payment. [statusLabel]
  /// is the SAME label the app shows for this payment — app and PDF
  /// must never disagree.
  static Future<Uint8List> build({
    required ReportBranding branding,
    required UrduPdf urdu,
    required Fee record,
    required String? receiptNo,
    required String monthLabel,
    bool provisional = false,
    String? statusLabel,
    String? fatherName,
    String? rollNo,
    double? paidAmount,
    String? methodLabel,
  }) async {
    final paid = paidAmount ?? record.amountPaid;
    final words = amountInWords(paid);
    return PdfKit.build(
      branding: branding,
      urdu: urdu,
      titleUr: provisional ? 'عارضی رسید' : 'فیس کی رسید',
      titleEn: provisional ? 'Provisional Receipt' : 'Fee Receipt',
      subtitleUr: provisional ? null : receiptNo,
      body: (s) async {
        final rows = <pw.Widget>[
          await s.sectionTitle('رسید کی تفصیل', 'Receipt details'),
          if (provisional) ...[
            pw.Container(
              padding:
                  const pw.EdgeInsets.symmetric(vertical: 8, horizontal: 12),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromInt(0xFFFFF3E0),
                border: pw.Border.all(color: s.accent, width: 1),
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: await s.u(
                'عارضی رسید — ادائیگی آف لائن محفوظ ہے۔ رسید نمبر سنک '
                'ہونے کے بعد جاری ہوگا۔',
                size: 12,
                bold: true,
                maxWidth: 440,
              ),
            ),
            pw.SizedBox(height: 12),
          ],
          await fieldRow(
            s,
            'رسید نمبر',
            provisional ? 'سنک کے بعد جاری ہوگا' : receiptNo,
          ),
          await fieldRow(s, 'طالب علم کا نام', record.studentName),
          await fieldRow(s, 'ولدیت', fatherName),
          await fieldRow(s, 'رول نمبر', rollNo),
          await fieldRow(s, 'جماعت', record.studentClass),
          await fieldRow(s, 'مہینہ', monthLabel),
          await fieldRow(s, 'فیس کی قسم', 'ماہانہ فیس'),
          if (methodLabel != null)
            await fieldRow(s, 'طریقہ ادائیگی', methodLabel),
          await fieldRow(s, 'واجب الادا', _rs(record.amountDue)),
          await fieldRow(s, 'وصول شدہ رقم', _rs(paid)),
          if (words != null) await fieldRow(s, 'رقم حروف میں', words),
          await fieldRow(s, 'بقایا', _rs(record.remaining)),
          await fieldRow(s, 'حیثیت', statusLabel ?? record.status.urduLabel),
          await fieldRow(
            s,
            'ادائیگی کی تاریخ',
            (record.paidDate == null || record.paidDate!.isEmpty)
                ? null
                : urduDateShort(record.paidDate),
          ),
        ];
        return <pw.Widget>[
          pw.Container(
            padding: const pw.EdgeInsets.all(16),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: s.primary, width: 1.2),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Column(children: rows),
          ),
          pw.SizedBox(height: 28),
          await signatureSealRow(s, ['دستخط وصول کنندہ']),
          pw.SizedBox(height: 12),
          await s.u(
            provisional
                ? 'نوٹ: یہ عارضی رسید ہے۔ حتمی رسید نمبر سنک کے بعد '
                    'ایپ میں نظر آئے گا۔'
                : 'نوٹ: یہ رسید کمپیوٹر سے جاری ہوئی ہے۔',
            size: 9,
            color: const Color(0xFF616161),
            maxWidth: 470,
          ),
        ];
      },
    );
  }
}

/// عطیہ رسید — PDF بلڈر (Phase 14b)
/// Donation receipt PDF builder (offline, tenant-branded), mirroring
/// the fee receipt pipeline. Every row comes from the real recorded
/// donation — receipt number is the server-minted one from the
/// `donation_record` RPC, never invented client-side.

import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;

import '../../../core/utils/money_format.dart';
import '../../../data/models/donations.dart';
import '../../../data/models/finance.dart';
import '../pdf_kit.dart';
import '../report_branding.dart';
import '../urdu_pdf.dart';
import 'document_helpers.dart';

class DonationReceiptPdf {
  DonationReceiptPdf._();

  static Future<Uint8List> build({
    required ReportBranding branding,
    required UrduPdf urdu,
    required Donation donation,
    required String receiptNo,
    required String dateLabel,
  }) async {
    return PdfKit.build(
      branding: branding,
      urdu: urdu,
      titleUr: 'عطیہ کی رسید',
      titleEn: 'Donation Receipt',
      subtitleUr: receiptNo,
      body: (s) async {
        return <pw.Widget>[
          await s.sectionTitle('رسید کی تفصیل', 'Receipt details'),
          await fieldRow(s, 'رسید نمبر', receiptNo),
          await fieldRow(s, 'عطیہ دہندہ', donation.donorLabel),
          await fieldRow(s, 'مد', donation.fund.urduLabel),
          await fieldRow(s, 'رقم', formatPK(donation.amountRupees)),
          await fieldRow(s, 'ذریعہ', donation.method.urduLabel),
          await fieldRow(s, 'تاریخ', dateLabel),
          if (donation.notes != null && donation.notes!.trim().isNotEmpty)
            await fieldRow(s, 'تفصیل', donation.notes!),
          pw.SizedBox(height: 28),
          await s.signatureRow(['دستخط وصول کنندہ', 'مہر']),
        ];
      },
    );
  }
}

/// طلبہ دستاویزات — PDF بلڈرز
/// Student documents — PDF builders (offline, tenant-branded).
///
/// Builders receive a [ReportContext] and return finished PDF bytes.
/// Missing students → a clean one-page notice, never fabricated data.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show Color;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../qr/student_qr.dart';
import '../../utils/urdu_number_words.dart';
import '../data/report_models.dart';
import '../pdf_kit.dart';
import '../report_context.dart';
import '../urdu_pdf.dart';
import 'document_helpers.dart';

class StudentDocuments {
  StudentDocuments._();

  // ── شناختی کارڈ / ID card ─────────────────────────────────────

  /// Single CR80 card, or (wholeClass + classId) an A4 sheet of
  /// cards, 8 per page (2 × 4), for cutting.
  static Future<Uint8List> idCard(ReportContext ctx) async {
    final p = ctx.params;
    if (p.wholeClass && p.classId != null) {
      final roster = await ctx.data.students(p.tenantId, classId: p.classId);
      return PdfKit.build(
        branding: ctx.branding,
        urdu: ctx.urdu,
        titleUr: 'شناختی کارڈ',
        titleEn: 'ID Cards',
        subtitleUr: roster.isEmpty ? null : roster.first.className,
        body: (s) async {
          if (roster.isEmpty) {
            return [
              await s.emptyNotice(
                'اس جماعت میں کوئی طالب علم نہیں ملا۔',
                'No students found in this class.',
              ),
            ];
          }
          final w = <pw.Widget>[];
          for (var i = 0; i < roster.length; i += 2) {
            final row = <pw.Widget>[
              pw.Expanded(child: await _idCardWidget(s, ctx, roster[i])),
              pw.SizedBox(width: 12),
              pw.Expanded(
                child: i + 1 < roster.length
                    ? await _idCardWidget(s, ctx, roster[i + 1])
                    : pw.SizedBox(),
              ),
            ];
            w.add(pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: row));
            w.add(pw.SizedBox(height: 12));
          }
          // Backs sheet (same order) so cards print double-sided.
          w.add(pw.NewPage());
          w.add(await s.u('کارڈ کی پشت', size: 12, bold: true));
          w.add(pw.SizedBox(height: 8));
          for (var i = 0; i < roster.length; i += 2) {
            final row = <pw.Widget>[
              pw.Expanded(child: await _idCardBackWidget(s, ctx, roster[i])),
              pw.SizedBox(width: 12),
              pw.Expanded(
                child: i + 1 < roster.length
                    ? await _idCardBackWidget(s, ctx, roster[i + 1])
                    : pw.SizedBox(),
              ),
            ];
            w.add(pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: row));
            w.add(pw.SizedBox(height: 12));
          }
          return w;
        },
      );
    }
    final student = await ctx.data
        .studentById(ctx.params.tenantId, ctx.params.studentId ?? '');
    if (student == null) {
      return _missingStudent(ctx, 'طالب علم کا شناختی کارڈ', 'Student ID Card');
    }
    // CR80: 85.60 × 53.98 mm → points.
    const card = PdfPageFormat(242.65, 153.0);
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'شناختی کارڈ',
      titleEn: 'ID Card',
      pageFormat: card,
      margin: const pw.EdgeInsets.all(4),
      bare: true,
      body: (s) async => [
        await _idCardWidget(s, ctx, student),
        pw.NewPage(),
        await _idCardBackWidget(s, ctx, student),
      ],
    );
  }

  /// Card back (owner screenshots 13 Dec: first a blank half-card,
  /// then «card axha nhi lag raha» — cramped seal/signature, dead
  /// space). Balanced: identity header, contact block, found-card
  /// line in a tinted strip, signature + seal side by side with
  /// breathing room.
  static Future<pw.Widget> _idCardBackWidget(
    PdfBuildScope s,
    ReportContext ctx,
    ReportStudent student,
  ) async {
    const white = Color(0xFFFFFFFF);
    final b = ctx.branding;
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfBuildScope.line),
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          await _cardHeader(s, ctx),
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(10, 4, 10, 5),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                if (b.addressLine != null &&
                    !(student.dateOfBirth != null &&
                        ctx.params.showGuardianPhone &&
                        student.phone != null))
                  pw.Align(
                    alignment: pw.Alignment.centerRight,
                    child: await s.u(b.addressLine!, size: 7.5),
                  ),
                // Madrasa contact rides the front footer; on the
                // back it yields to the guardian phone when shown
                // (CR80 height budget).
                if (b.contactLine != null &&
                    !(ctx.params.showGuardianPhone && student.phone != null))
                  pw.Align(
                    alignment: pw.Alignment.centerRight,
                    child: await s.auto(
                        b.contactLine!.replaceAll('فون: ', 'Ph: '),
                        size: 8),
                  ),
                if (b.registrationNumber != null &&
                    b.registrationNumber!.trim().isNotEmpty)
                  pw.Align(
                    alignment: pw.Alignment.centerRight,
                    child: await s.auto(
                        'Reg. No: ${b.registrationNumber!.trim()}',
                        size: 8),
                  ),
                if (student.dateOfBirth != null &&
                    student.dateOfBirth!.trim().isNotEmpty)
                  await _idLine(s, 'تاریخ پیدائش', student.dateOfBirth!.trim()),
                if (ctx.params.showGuardianPhone && student.phone != null)
                  pw.Align(
                    alignment: pw.Alignment.centerRight,
                    child: await _fitUrdu(s, 'والد کا فون: ${student.phone!}',
                        size: 7.5, maxWidth: 200),
                  ),
                pw.SizedBox(height: 4),
                pw.Container(
                  padding:
                      const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: pw.BoxDecoration(
                    color: s.primary,
                    borderRadius: pw.BorderRadius.circular(4),
                  ),
                  child: pw.Center(
                    child: await _fitUrdu(
                      s,
                      'کارڈ ملے تو اطلاع دیں',
                      size: 7.5,
                      maxWidth: 205,
                      bold: true,
                      color: white,
                      align: ui.TextAlign.center,
                    ),
                  ),
                ),
                pw.SizedBox(height: 5),
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                        children: [
                          pw.Container(
                            height: 12,
                            decoration: pw.BoxDecoration(
                              border: pw.Border(
                                bottom:
                                    pw.BorderSide(color: PdfBuildScope.line),
                              ),
                            ),
                          ),
                          pw.SizedBox(height: 3),
                          pw.Align(
                            alignment: pw.Alignment.centerRight,
                            child: await s.u('دستخط مہتمم', size: 7.5),
                          ),
                        ],
                      ),
                    ),
                    pw.SizedBox(width: 10),
                    // Phase 15e: QR attendance code (same payload as
                    // the student profile QR).
                    pw.Column(
                      children: [
                        pw.BarcodeWidget(
                          barcode: pw.Barcode.qrCode(),
                          data: StudentQr.encode(
                              ctx.params.tenantId, student.id),
                          width: 30,
                          height: 30,
                        ),
                        pw.SizedBox(height: 1),
                        await s.u('QR حاضری', size: 6),
                      ],
                    ),
                    pw.SizedBox(width: 10),
                    pw.Container(
                      width: 54,
                      height: 26,
                      decoration: pw.BoxDecoration(
                        border: pw.Border.all(color: PdfBuildScope.line),
                        borderRadius: pw.BorderRadius.circular(6),
                      ),
                      child: pw.Center(
                        child: await s.u('مہر مدرسہ',
                            size: 8, color: const Color(0xFF757575)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Shared card header: logo, madrasa name prominent on its own
  /// line, card title as a smaller separate line under it — never
  /// run together (owner screenshot: «شناختی کارڈڈیمو مدرسہ»).
  static Future<pw.Widget> _cardHeader(
    PdfBuildScope s,
    ReportContext ctx, {
    String? subtitleUr,
  }) async {
    const white = Color(0xFFFFFFFF);
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: pw.BoxDecoration(
        color: s.primary,
        borderRadius: const pw.BorderRadius.only(
          topLeft: pw.Radius.circular(8),
          topRight: pw.Radius.circular(8),
        ),
      ),
      child: pw.Row(
        children: [
          s.logoOrEmblem(size: 24),
          pw.SizedBox(width: 8),
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                await _fitUrdu(
                  s,
                  ctx.branding.nameUrdu ?? ctx.branding.name,
                  size: 11,
                  maxWidth: 150,
                  bold: true,
                  color: white,
                  align: ui.TextAlign.right,
                ),
                if (subtitleUr != null) ...[
                  pw.SizedBox(height: 1),
                  await s.u(subtitleUr,
                      size: 7, color: const Color(0xFFD7ECE9)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static Future<pw.Widget> _idCardWidget(
    PdfBuildScope s,
    ReportContext ctx,
    ReportStudent student,
  ) async {
    const white = Color(0xFFFFFFFF);
    final p = ctx.params;
    final cls = classLabel(
      darjaName: student.darjaName,
      className: student.className,
      section: student.section,
    );
    final initial = student.name.trim().isEmpty
        ? '؟'
        : String.fromCharCode(student.name.trim().runes.first);
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfBuildScope.line),
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          await _cardHeader(
            s,
            ctx,
            subtitleUr:
                (p.sessionYear != null && p.sessionYear!.trim().isNotEmpty)
                    ? 'شناختی کارڈ | سیشن ${p.sessionYear!.trim()}'
                    : 'شناختی کارڈ',
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(10, 5, 10, 5),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // Photo area: bordered box, centred initial badge —
                // never a lone glyph in a corner (owner screenshot).
                pw.Container(
                  width: 56,
                  height: 58,
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfBuildScope.line),
                    borderRadius: pw.BorderRadius.circular(6),
                  ),
                  child: pw.Column(
                    mainAxisAlignment: pw.MainAxisAlignment.center,
                    children: [
                      pw.Container(
                        width: 38,
                        height: 38,
                        decoration: pw.BoxDecoration(
                          color: s.primary,
                          shape: pw.BoxShape.circle,
                        ),
                        child: pw.Center(
                          child: await s.u(initial,
                              size: 18, bold: true, color: white),
                        ),
                      ),
                      pw.SizedBox(height: 3),
                      await s.u('تصویر',
                          size: 7.5, color: const Color(0xFF757575)),
                    ],
                  ),
                ),
                pw.SizedBox(width: 12),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      await _idLine(s, 'نام', student.name),
                      await _idLine(s, 'ولدیت', student.fatherName ?? '—'),
                      await _idLine(s, 'رول نمبر', student.rollNo ?? '—'),
                      await _idLine(s, 'جماعت', cls ?? '—'),
                      // CR80 height budget: DOB + guardian phone
                      // live on the back; session rides the header
                      // subtitle. Four lines fit the card.
                    ],
                  ),
                ),
              ],
            ),
          ),
          pw.Container(
            padding:
                const pw.EdgeInsets.symmetric(vertical: 3.5, horizontal: 8),
            decoration: pw.BoxDecoration(
              color: s.primary,
              borderRadius: const pw.BorderRadius.only(
                bottomLeft: pw.Radius.circular(8),
                bottomRight: pw.Radius.circular(8),
              ),
            ),
            child: pw.Column(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                if (ctx.branding.contactLine != null)
                  pw.Center(
                    child: await s.auto(
                      ctx.branding.contactLine!.replaceAll('فون: ', 'Ph: '),
                      size: 8,
                      color: white,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── کردار سرٹیفکیٹ / Character certificate ────────────────────

  static Future<Uint8List> characterCertificate(ReportContext ctx) async {
    final student = await ctx.data
        .studentById(ctx.params.tenantId, ctx.params.studentId ?? '');
    if (student == null) {
      return _missingStudent(ctx, 'کردار سرٹیفکیٹ', 'Character Certificate');
    }
    final p = ctx.params;
    final issueIso = p.issueDate == null ? todayIso() : isoOf(p.issueDate!);
    final conduct = (p.conductGrade?.trim().isNotEmpty ?? false)
        ? p.conductGrade!.trim()
        : 'تسلی بخش';
    // Real attendance testimony from local records (collapsed per day
    // across timings); omitted entirely when nothing is recorded.
    final summaries = await ctx.data.attendanceSummary(ctx.params.tenantId);
    AttendanceSummary? att;
    for (final a in summaries) {
      if (a.studentId == student.id) att = a;
    }
    final cls = classLabel(
      darjaName: student.darjaName,
      className: student.className,
      section: student.section,
    );
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'کردار سرٹیفکیٹ',
      titleEn: 'Character Certificate',
      body: (s) async {
        final w = <pw.Widget>[
          pw.SizedBox(height: 10),
          pw.Center(
            child: await s.u('کردار سرٹیفکیٹ',
                size: 22, bold: true, color: ctx.branding.primary),
          ),
          pw.SizedBox(height: 4),
          pw.Center(
              child: s.e('CHARACTER CERTIFICATE',
                  size: 10, color: PdfBuildScope.muted)),
          pw.SizedBox(height: 14),
          await _serialRow(s, p.serialNo, issueIso),
          pw.SizedBox(height: 10),
          await s.u(
            'تصدیق کی جاتی ہے کہ مذکورہ طالب علم اس مدرسے کے طالب علم '
            'رہے ہیں۔ ان کے کوائف درج ذیل ہیں:',
            size: 13,
            maxWidth: 470,
          ),
          pw.SizedBox(height: 12),
          await fieldRow(s, 'نام طالب علم', student.name),
          await fieldRow(s, 'ولدیت', student.fatherName),
          await fieldRow(s, 'داخلہ / رول نمبر', student.rollNo),
          await fieldRow(s, 'درجہ / جماعت', cls),
          await fieldRow(s, 'تاریخ داخلہ', urduDateShort(student.dateOfAdmit)),
          await fieldRow(s, 'زیرِ تعلیم عرصہ',
              _studyPeriod(student.dateOfAdmit, issueIso)),
          pw.SizedBox(height: 8),
          await s.u(
            'ان کا اخلاق و کردار اور چال چلن $conduct رہا ہے اور '
            'اساتذہ کے ساتھ ان کا رویہ اچھا رہا ہے۔',
            size: 13,
            maxWidth: 470,
          ),
        ];
        if (att != null && att.marked > 0) {
          final pct = att.percentage;
          w.add(pw.SizedBox(height: 8));
          w.add(await s.u(
            'حاضری: کل ${att.marked} دنوں میں سے ${att.present + att.late} '
            'دن حاضر رہے'
            '${pct == null ? '' : ' (فیصد حاضری: ${pct.toStringAsFixed(1)}٪)'}'
            ' — حاضری تسلی بخش رہی ہے۔',
            size: 13,
            maxWidth: 470,
          ));
        }
        w.addAll([
          pw.SizedBox(height: 10),
          await s.u(
            'ہم ان کے روشن مستقبل کے لیے دعا گو ہیں اور جہاں بھی '
            'جائیں کامیابی ان کا مقدر ہو۔',
            size: 13,
            maxWidth: 470,
          ),
          pw.SizedBox(height: 26),
          await signatureSealRow(s, ['دستخط ناظم تعلیمات', 'دستخط مہتمم']),
        ]);
        return w;
      },
    );
  }

  /// «13 اپریل 2026 تا 13 دسمبر 2026» study period; null (blank line)
  /// when the admission date is not recorded.
  static String? _studyPeriod(String? admitIso, String endIso) {
    final admit = parseIsoDate(admitIso);
    if (admit == null) return null;
    return '${urduDateShort(admitIso)} تا ${urduDateShort(endIso)}';
  }

  /// Serial + issue-date row shared by both certificates.
  static Future<pw.Widget> _serialRow(
      PdfBuildScope s, String? serialNo, String issueIso) async {
    return pw.Row(
      children: [
        pw.Expanded(
            child: await fieldRow(s, 'تاریخ اجراء', urduDateShort(issueIso))),
        pw.SizedBox(width: 16),
        pw.Expanded(child: await fieldRow(s, 'سند نمبر', serialNo)),
      ],
    );
  }

  // ── منتقلی سرٹیفکیٹ / Transfer certificate ─────────────────────

  static Future<Uint8List> transferCertificate(ReportContext ctx) async {
    final student = await ctx.data
        .studentById(ctx.params.tenantId, ctx.params.studentId ?? '');
    if (student == null) {
      return _missingStudent(ctx, 'منتقلی سرٹیفکیٹ', 'Transfer Certificate');
    }
    final p = ctx.params;
    final issueIso = p.issueDate == null ? todayIso() : isoOf(p.issueDate!);
    final leavingIso = p.leavingDate == null ? issueIso : isoOf(p.leavingDate!);
    // Truthful dues from invoice balances only (see
    // outstandingBalance) — the clearance sentence prints ONLY when
    // the local record is actually clear.
    final invoices = await ctx.data.invoices(p.tenantId, studentId: student.id);
    final dues = outstandingBalance(invoices);
    final cls = classLabel(
      darjaName: student.darjaName,
      className: student.className,
      section: student.section,
    );
    final conduct = (p.conductGrade?.trim().isNotEmpty ?? false)
        ? p.conductGrade!.trim()
        : 'تسلی بخش';
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'منتقلی سرٹیفکیٹ',
      titleEn: 'Transfer / School Leaving Certificate',
      body: (s) async {
        return [
          pw.SizedBox(height: 10),
          pw.Center(
            child: await s.u('مدرسہ چھوڑنے کا سرٹیفکیٹ',
                size: 22, bold: true, color: ctx.branding.primary),
          ),
          pw.SizedBox(height: 4),
          pw.Center(
              child: s.e('SCHOOL LEAVING CERTIFICATE',
                  size: 10, color: PdfBuildScope.muted)),
          pw.SizedBox(height: 14),
          await fieldRow(
              s, 'نام مدرسہ', ctx.branding.nameUrdu ?? ctx.branding.name),
          await fieldRow(s, 'پتہ', ctx.branding.addressLine),
          await fieldRow(s, 'رجسٹریشن نمبر', ctx.branding.registrationNumber),
          await _serialRow(s, p.serialNo, issueIso),
          pw.SizedBox(height: 8),
          await s.u('تصدیق کی جاتی ہے کہ:', size: 13, maxWidth: 470),
          pw.SizedBox(height: 10),
          await fieldRow(s, 'نام طالب/طالبہ', student.name),
          await fieldRow(s, 'ولدیت', student.fatherName),
          await fieldRow(s, 'داخلہ / رول نمبر', student.rollNo),
          await fieldRow(s, 'تاریخ پیدائش (ہندسوں میں)',
              urduDateShort(student.dateOfBirth)),
          await fieldRow(
              s, 'تاریخ پیدائش (حروف میں)', urduDateWords(student.dateOfBirth)),
          await fieldRow(
              s, 'داخلہ کی تاریخ', urduDateShort(student.dateOfAdmit)),
          await fieldRow(
              s, 'اخراج / چھوڑنے کی تاریخ', urduDateShort(leavingIso)),
          await fieldRow(s, 'آخری جماعت / درجہ', cls),
          await fieldRow(s, 'اخلاق و کردار', conduct),
          await fieldRow(s, 'وجہ اخراج / منتقلی', p.leavingReason),
          pw.SizedBox(height: 10),
          await s.u(duesLineUrdu(dues), size: 13, maxWidth: 470),
          pw.SizedBox(height: 8),
          await s.u(
            'ہم ان کے روشن مستقبل کے لیے دعا گو ہیں۔',
            size: 13,
            maxWidth: 470,
          ),
          pw.SizedBox(height: 26),
          await signatureSealRow(s, ['دستخط ناظم', 'دستخط مہتمم']),
        ];
      },
    );
  }

  // ── helpers ────────────────────────────────────────────────────

  /// Urdu text constrained to [maxWidth] on the CR80 card.
  ///
  /// A rasterised line keeps its natural width, so a long name would
  /// overflow the card (or trip the Flex debug assert) — shrink the
  /// font until it fits; wrap only when even [minSize] is too wide.
  /// (pw.FittedBox can't be used here: inside an Expanded it inherits
  /// a tight page-height and blows up vertically.)
  static Future<pw.Widget> _fitUrdu(
    PdfBuildScope s,
    String text, {
    required double size,
    required double maxWidth,
    double minSize = 7,
    Color? color,
    bool bold = false,
    ui.TextAlign align = ui.TextAlign.right,
  }) async {
    final wide = await s.urdu.render(text, fontSize: size, bold: bold);
    if (wide.widthPt <= maxWidth) {
      return s.u(text, size: size, color: color, bold: bold, align: align);
    }
    final shrunk = (size * maxWidth / wide.widthPt).clamp(minSize, size);
    return s.u(
      text,
      size: shrunk,
      // Still too wide at minSize → wrap instead of overflowing.
      maxWidth: shrunk <= minSize ? maxWidth : null,
      color: color,
      bold: bold,
      align: align,
    );
  }

  static Future<Uint8List> _missingStudent(
      ReportContext ctx, String titleUr, String titleEn) {
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: titleUr,
      titleEn: titleEn,
      body: (s) async => [
        await s.emptyNotice(
          'مطلوبہ طالب علم کا ریکارڈ مقامی ڈیٹا بیس میں نہیں ملا۔',
          'The requested student was not found in the local database.',
        ),
      ],
    );
  }

  /// One label/value line on the card: RTL two-column — label in a
  /// fixed-width right column, clear gap, value beside it. The old
  /// LTR row jammed value and label into one run («محمد احمنام:»,
  /// owner screenshot 13 Dec); never concatenate the two.
  static Future<pw.Widget> _idLine(
      PdfBuildScope s, String labelUr, String value) async {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 3),
      // pw Flex has no RTL: explicit order — value, gap, label at
      // the right edge (fieldRow pattern).
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Expanded(
            child: pw.Align(
              alignment: pw.Alignment.centerRight,
              child: UrduPdf.isUrdu(value)
                  ? await _fitUrdu(s, value, size: 8.5, maxWidth: 105)
                  : await s.auto(value, size: 8.5),
            ),
          ),
          pw.SizedBox(width: 8),
          pw.SizedBox(
            width: 64,
            child: pw.Align(
              alignment: pw.Alignment.centerRight,
              child: await s.u(labelUr,
                  size: 8, bold: true, color: const Color(0xFF616161)),
            ),
          ),
        ],
      ),
    );
  }
}

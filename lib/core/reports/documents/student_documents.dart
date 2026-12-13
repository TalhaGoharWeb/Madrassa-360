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

import '../../utils/urdu_number_words.dart';
import '../data/report_models.dart';
import '../pdf_kit.dart';
import '../report_context.dart';
import '../urdu_pdf.dart';
import 'document_helpers.dart';

class StudentDocuments {
  StudentDocuments._();

  // ── داخلہ فارم / Admission form ────────────────────────────────

  static Future<Uint8List> admissionForm(ReportContext ctx) async {
    final student = await ctx.data
        .studentById(ctx.params.tenantId, ctx.params.studentId ?? '');
    if (student == null) {
      return _missingStudent(ctx, 'داخلہ فارم', 'Admission Form');
    }
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'داخلہ فارم',
      titleEn: 'Admission Form',
      body: (s) async {
        final w = <pw.Widget>[
          await s.sectionTitle('کوائفِ طالب علم', 'Student particulars'),
          // Photo placeholder (right) + key fields (left).
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(children: [
                  await fieldRow(s, 'نام', student.name),
                  await fieldRow(s, 'ولدیت', student.fatherName),
                  await fieldRow(s, 'تاریخ پیدائش', student.dateOfBirth),
                  await fieldRow(s, 'تاریخ داخلہ', student.dateOfAdmit),
                ]),
              ),
              pw.SizedBox(width: 16),
              pw.Container(
                width: 96,
                height: 112,
                decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfBuildScope.line)),
                child: pw.Center(
                  child: await s.u('تصویر',
                      size: 10, color: const Color(0xFF9E9E9E)),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 6),
          await fieldRow(s, 'رول نمبر', student.rollNo),
          await fieldRow(s, 'جماعت', student.className),
          await fieldRow(s, 'درجہ', student.darjaName),
          await fieldRow(s, 'فون', student.phone),
          await fieldRow(s, 'پتہ', student.address),
          pw.SizedBox(height: 14),
          await s.sectionTitle('اقرار نامہ', 'Declaration'),
          await s.u(
            'میں اقرار کرتا/کرتی ہوں کہ درج بالا کوائف درست ہیں اور ادارے کے '
            'قواعد و ضوابط کی پابندی کروں گا/گی۔',
            size: 11,
            maxWidth: 480,
          ),
          pw.SizedBox(height: 24),
          await s.signatureRow(
              ['دستخط طالب علم', 'دستخط والد/سرپرست', 'دستخط پرنسپل مع مہر']),
        ];
        return w;
      },
    );
  }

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
      margin: const pw.EdgeInsets.all(8),
      bare: true,
      body: (s) async => [
        await _idCardWidget(s, ctx, student),
        pw.NewPage(),
        await _idCardBackWidget(s, ctx, student),
      ],
    );
  }

  /// Card back (owner screenshot 13 Dec: the old back was a blank
  /// half-card): madrasa identity + contact, found-card line,
  /// session/validity, signature + seal space.
  static Future<pw.Widget> _idCardBackWidget(
    PdfBuildScope s,
    ReportContext ctx,
    ReportStudent student,
  ) async {
    const white = Color(0xFFFFFFFF);
    final b = ctx.branding;
    final session = ctx.params.sessionYear?.trim();
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfBuildScope.line),
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: pw.BoxDecoration(color: s.primary),
            child: pw.Row(
              children: [
                s.logoOrEmblem(size: 20),
                pw.SizedBox(width: 6),
                pw.Expanded(
                  child: await _fitUrdu(
                    s,
                    b.nameUrdu ?? b.name,
                    size: 11,
                    maxWidth: 90,
                    bold: true,
                    color: white,
                    align: ui.TextAlign.left,
                  ),
                ),
              ],
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (b.addressLine != null) await s.u(b.addressLine!, size: 8),
                if (b.contactLine != null)
                  await s.auto(b.contactLine!.replaceAll('فون: ', 'Ph: '),
                      size: 8),
                if (b.registrationNumber != null &&
                    b.registrationNumber!.trim().isNotEmpty)
                  await s.auto('Reg. No: ${b.registrationNumber!.trim()}',
                      size: 8),
                pw.SizedBox(height: 3),
                await s.u(
                  'اگر یہ کارڈ ملے تو براہ کرم مدرسے کو اطلاع دیں۔',
                  size: 8,
                  bold: true,
                ),
                if (session != null && session.isNotEmpty)
                  await _idLine(s, 'سیشن / میعاد', session),
                pw.SizedBox(height: 4),
                pw.Row(
                  children: [
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Container(
                            height: 16,
                            decoration: pw.BoxDecoration(
                              border: pw.Border(
                                bottom:
                                    pw.BorderSide(color: PdfBuildScope.line),
                              ),
                            ),
                          ),
                          await s.u('دستخط مہتمم', size: 7),
                        ],
                      ),
                    ),
                    pw.SizedBox(width: 10),
                    pw.Container(
                      width: 52,
                      height: 34,
                      decoration: pw.BoxDecoration(
                        border: pw.Border.all(color: PdfBuildScope.line),
                        borderRadius: pw.BorderRadius.circular(4),
                      ),
                      child: pw.Center(
                        child: await s.u('مہر مدرسہ', size: 7),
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
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: pw.BoxDecoration(color: s.primary),
            child: pw.Row(
              children: [
                s.logoOrEmblem(size: 22),
                pw.SizedBox(width: 6),
                pw.Expanded(
                  child: await _fitUrdu(
                    s,
                    ctx.branding.nameUrdu ?? ctx.branding.name,
                    size: 11,
                    maxWidth: 65,
                    bold: true,
                    color: white,
                    align: ui.TextAlign.left,
                  ),
                ),
                await s.u('شناختی کارڈ', size: 10, bold: true, color: white),
              ],
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Container(
                  width: 50,
                  height: 46,
                  decoration: pw.BoxDecoration(
                      border: pw.Border.all(color: PdfBuildScope.line)),
                  child: pw.Center(
                    child: await s.u(initial,
                        size: 22, bold: true, color: ctx.branding.primary),
                  ),
                ),
                pw.SizedBox(width: 10),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      await _idLine(s, 'نام', student.name),
                      await _idLine(s, 'ولدیت', student.fatherName ?? '—'),
                      await _idLine(s, 'رول نمبر', student.rollNo ?? '—'),
                      await _idLine(s, 'جماعت', cls ?? '—'),
                      if (student.dateOfBirth != null &&
                          student.dateOfBirth!.trim().isNotEmpty)
                        await _idLine(
                            s, 'تاریخ پیدائش', student.dateOfBirth!.trim()),
                      if (p.sessionYear != null &&
                          p.sessionYear!.trim().isNotEmpty)
                        await _idLine(s, 'سیشن', p.sessionYear!.trim()),
                      if (p.showGuardianPhone && student.phone != null)
                        await _idLine(s, 'والد کا فون', student.phone!),
                    ],
                  ),
                ),
              ],
            ),
          ),
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 4),
            decoration: pw.BoxDecoration(color: s.primary),
            child: pw.Column(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                if (ctx.branding.addressLine != null)
                  pw.Center(
                    child: await s.u(
                      ctx.branding.addressLine!,
                      size: 6,
                      color: white,
                    ),
                  ),
                pw.Center(
                  child: await s.auto(
                    ctx.branding.contactLine?.replaceAll('فون: ', 'Ph: ') ?? '',
                    size: 7,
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

  static Future<pw.Widget> _idLine(
      PdfBuildScope s, String labelUr, String value) async {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 2),
      child: pw.Row(
        children: [
          pw.SizedBox(
            width: 62,
            child: await s.u('$labelUr :',
                size: 8, bold: true, color: const Color(0xFF616161)),
          ),
          pw.Expanded(
            child: UrduPdf.isUrdu(value)
                ? await _fitUrdu(s, value, size: 9, maxWidth: 95)
                : await s.auto(value, size: 9),
          ),
        ],
      ),
    );
  }
}

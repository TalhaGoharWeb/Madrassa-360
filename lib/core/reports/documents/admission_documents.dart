/// داخلہ دستاویزات — PDF بلڈرز (phase 14d)
/// Admission documents — PDF builders (offline, tenant-branded).
///
/// Built to the field standard of the real templates the owner
/// supplied (Wifaq ul Madaris exam admission form + sharait,
/// Tadrees ul Quran Academy and Jamia tus Salihat admission forms),
/// in Madrassa360's own layout and wording — no template artwork or
/// text is copied. The sharait text is tenant-editable
/// (`tenant_settings.admission_rules`, migration 071) with an
/// original default in `lib/core/admission/admission_rules.dart`.
///
/// Documents:
///  * داخلہ فارم — filled from the student record, or blank for
///    hand-filling (same layout, empty lines).
///  * شرائط داخلہ و ہدایات — rules page + signature/seal lines.
///  * وفاق امتحانی داخلہ فارم — board exam form from the record,
///    one student or whole-class batch (one form per page).

import 'dart:typed_data';

import 'package:flutter/material.dart' show Color;
import 'package:pdf/widgets.dart' as pw;

import '../../admission/admission_rules.dart';
import '../../utils/cnic_format.dart';
import '../../utils/money_format.dart';
import '../../utils/urdu_number_words.dart';
import '../data/report_models.dart';
import '../pdf_kit.dart';
import '../report_context.dart';
import 'document_helpers.dart';

class AdmissionDocuments {
  AdmissionDocuments._();

  static const _grey = Color(0xFF616161);
  static const _label = Color(0xFF424242);

  // ── shared field widgets ──────────────────────────────────────

  /// Compact labeled field: value (left, underlined) + Urdu label
  /// (right). Null value = blank line for handwriting.
  static Future<pw.Widget> _field(
    PdfBuildScope s,
    String labelUr,
    String? value, {
    double labelWidth = 118,
    double valueMaxWidth = 340,
  }) async {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 9),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Expanded(
            child: pw.Container(
              padding: const pw.EdgeInsets.only(bottom: 3, left: 4),
              decoration: pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(color: PdfBuildScope.line, width: 0.8),
                ),
              ),
              child: pw.Align(
                alignment: pw.Alignment.centerLeft,
                child: (value == null || value.trim().isEmpty)
                    ? pw.SizedBox(height: 15)
                    : await s.auto(value.trim(),
                        size: 11, maxWidth: valueMaxWidth),
              ),
            ),
          ),
          pw.SizedBox(width: 8),
          pw.SizedBox(
            width: labelWidth,
            child: pw.Align(
              alignment: pw.Alignment.centerRight,
              child: await s.u('$labelUr :',
                  size: 11, bold: true, color: _label, maxWidth: labelWidth),
            ),
          ),
        ],
      ),
    );
  }

  /// Two compact fields side by side (RTL: first pair on the right).
  static Future<pw.Widget> _pair(
    PdfBuildScope s,
    (String, String?) right,
    (String, String?) left,
  ) async {
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Expanded(
          child: await _field(s, left.$1, left.$2,
              labelWidth: 92, valueMaxWidth: 150),
        ),
        pw.SizedBox(width: 18),
        pw.Expanded(
          child: await _field(s, right.$1, right.$2,
              labelWidth: 92, valueMaxWidth: 150),
        ),
      ],
    );
  }

  /// CNIC/B-form as 13 digit boxes (5-7-1), the shape every real
  /// form uses. A legacy non-13-digit value prints as plain text —
  /// never mangled into boxes.
  static Future<pw.Widget> _cnicBoxes(
    PdfBuildScope s,
    String labelUr,
    String? value,
  ) async {
    final digits = value == null ? '' : cnicDigits(value);
    if (value != null && value.trim().isNotEmpty && digits.length != 13) {
      return _field(s, labelUr, value);
    }
    final boxes = <pw.Widget>[];
    for (var i = 0; i < 13; i++) {
      if (i == 5 || i == 12) boxes.add(pw.SizedBox(width: 8));
      boxes.add(pw.Container(
        width: 19,
        height: 24,
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: PdfBuildScope.line, width: 0.8),
        ),
        child: pw.Center(
          child: digits.length == 13
              ? s.e(digits[i], size: 12, bold: true)
              : pw.SizedBox(),
        ),
      ));
      boxes.add(pw.SizedBox(width: 2));
    }
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 9),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Expanded(
            child: pw.Align(
              alignment: pw.Alignment.centerLeft,
              child: pw.Row(mainAxisSize: pw.MainAxisSize.min, children: boxes),
            ),
          ),
          pw.SizedBox(width: 8),
          pw.SizedBox(
            width: 118,
            child: pw.Align(
              alignment: pw.Alignment.centerRight,
              child: await s.u('$labelUr :',
                  size: 11, bold: true, color: _label, maxWidth: 118),
            ),
          ),
        ],
      ),
    );
  }

  /// Tick-box line for the documents checklist / subject list.
  static Future<pw.Widget> _checkItem(
    PdfBuildScope s,
    String labelUr, {
    required bool ticked,
    String? statusUr,
  }) async {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 7),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          if (statusUr != null) ...[
            await s.u(statusUr, size: 10, color: _grey),
            pw.SizedBox(width: 8),
          ],
          pw.Expanded(
            child: pw.Align(
              alignment: pw.Alignment.centerRight,
              child: await s.u(labelUr, size: 11, maxWidth: 400),
            ),
          ),
          pw.SizedBox(width: 8),
          pw.Container(
            width: 17,
            height: 17,
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfBuildScope.line, width: 1),
            ),
            child: ticked
                ? pw.Center(child: s.e('X', size: 11, bold: true))
                : null,
          ),
        ],
      ),
    );
  }

  static Future<pw.Widget> _photoBox(
    PdfBuildScope s,
    ReportStudent? student,
  ) async {
    final name = student?.name.trim() ?? '';
    return pw.Container(
      width: 96,
      height: 118,
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfBuildScope.line, width: 1),
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Center(
        child: pw.Column(
          mainAxisAlignment: pw.MainAxisAlignment.center,
          children: [
            if (name.isNotEmpty)
              await s.u(String.fromCharCode(name.runes.first),
                  size: 30, bold: true, color: _grey),
            await s.u('تصویر', size: 10, color: _grey),
            await s.u('پاسپورٹ سائز', size: 8, color: _grey),
          ],
        ),
      ),
    );
  }

  static String? _money(double? v) => v == null ? null : formatPK(v);

  static Future<Uint8List> _notice(
    ReportContext ctx,
    String titleUr,
    String titleEn,
    String messageUr,
    String messageEn,
  ) {
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: titleUr,
      titleEn: titleEn,
      body: (s) async => [await s.emptyNotice(messageUr, messageEn)],
    );
  }

  // ── داخلہ فارم / Admission form (filled or blank) ─────────────

  static Future<Uint8List> admissionForm(
    ReportContext ctx, {
    bool blank = false,
  }) async {
    final isBlank = blank || ctx.params.blankForm;
    ReportStudent? student;
    if (!isBlank) {
      student = await ctx.data
          .studentById(ctx.params.tenantId, ctx.params.studentId ?? '');
      if (student == null) {
        return _notice(ctx, 'داخلہ فارم', 'Admission Form',
            'طالب علم نہیں ملا۔', 'Student not found in local records.');
      }
    }
    final st = student;
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'داخلہ فارم',
      titleEn: 'Admission Form',
      subtitleUr: isBlank ? 'خالی فارم — ہاتھ سے پُر کریں' : null,
      body: (s) async {
        final dobWords = urduDateWords(st?.dateOfBirth);
        final w = <pw.Widget>[
          await s.sectionTitle('کوائفِ طالب علم', 'Student particulars'),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(children: [
                  await _field(s, 'نام طالب علم', st?.name, valueMaxWidth: 240),
                  await _field(s, 'ولدیت', st?.fatherName, valueMaxWidth: 240),
                  await _field(s, 'تاریخ پیدائش (ہندسوں میں)', st?.dateOfBirth,
                      valueMaxWidth: 240),
                  await _field(s, 'تاریخ پیدائش (لفظوں میں)', dobWords,
                      valueMaxWidth: 240),
                ]),
              ),
              pw.SizedBox(width: 16),
              await _photoBox(s, st),
            ],
          ),
          await _cnicBoxes(s, 'ب فارم نمبر', st?.bFormNo),
          await _pair(
            s,
            ('مطلوبہ درجہ/جماعت', st?.desiredClass),
            (
              'جماعت (الاٹ شدہ)',
              classLabel(
                darjaName: st?.darjaName,
                className: st?.className,
                section: st?.section,
              )
            ),
          ),
          await _field(s, 'موجودہ پتہ', st?.effectivePresentAddress),
          await _field(s, 'مستقل پتہ', st?.permanentAddress),
          await _pair(
            s,
            ('ضلع', st?.district),
            ('رابطہ نمبر', st?.phone),
          ),
          pw.SizedBox(height: 6),
          await s.sectionTitle('والدین و سرپرست', 'Parents / guardian'),
          await _pair(
            s,
            ('والد کا نام', st?.fatherName),
            ('والد کا پیشہ', st?.fatherOccupation),
          ),
          await _cnicBoxes(s, 'والد کا شناختی کارڈ', st?.fatherCnic),
          await _field(s, 'والدہ کا نام', st?.motherName),
          await _cnicBoxes(s, 'والدہ کا شناختی کارڈ', st?.motherCnic),
          await _pair(
            s,
            ('سرپرست کا نام', st?.guardianName),
            ('طالب علم سے رشتہ', st?.guardianRelation),
          ),
          await _cnicBoxes(s, 'سرپرست کا شناختی کارڈ', st?.guardianCnic),
          await _pair(
            s,
            ('رابطہ نمبر', st?.phone),
            ('واٹس ایپ نمبر', st?.whatsappNo ?? st?.phone),
          ),
          pw.SizedBox(height: 6),
          await s.sectionTitle('سابقہ تعلیم', 'Previous education'),
          await _pair(
            s,
            ('سابقہ تعلیم', st?.previousEducation),
            ('عرصہ تعلیم', st?.previousDuration),
          ),
          await _field(s, 'سابقہ مدرسہ/ادارہ', st?.previousInstitution),
          pw.SizedBox(height: 6),
          await s.sectionTitle('درکار کوائف', 'Documents checklist'),
          await _checkItem(s, 'والد کے شناختی کارڈ کی نقل',
              ticked: st?.docFatherCnicReceived ?? false,
              statusUr: isBlank
                  ? null
                  : (st!.docFatherCnicReceived ? 'موصول' : 'نامکمل')),
          await _checkItem(s, 'ب فارم کی نقل',
              ticked: st?.docBFormReceived ?? false,
              statusUr:
                  isBlank ? null : (st!.docBFormReceived ? 'موصول' : 'نامکمل')),
          await _checkItem(s, 'سابقہ ادارے کا سرٹیفکیٹ',
              ticked: st?.docPreviousCertificateReceived ?? false,
              statusUr: isBlank
                  ? null
                  : (st!.docPreviousCertificateReceived ? 'موصول' : 'نامکمل')),
          pw.SizedBox(height: 6),
          // ── office use box ──
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfBuildScope.line, width: 1),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Column(children: [
              pw.Align(
                alignment: pw.Alignment.centerRight,
                child: await s.u('برائے دفتری استعمال',
                    size: 12, bold: true, color: _label),
              ),
              pw.SizedBox(height: 8),
              await _pair(
                s,
                ('رجسٹریشن/داخلہ نمبر', st?.rollNo),
                ('خاندان نمبر', st?.familyNo),
              ),
              await _pair(
                s,
                ('تاریخ داخلہ', st?.dateOfAdmit),
                (
                  'جماعت/سیکشن',
                  classLabel(
                    darjaName: st?.darjaName,
                    className: st?.className,
                    section: st?.section,
                  )
                ),
              ),
              await _pair(
                s,
                ('داخلہ فیس', _money(st?.admissionFee)),
                ('ماہانہ فیس', _money(st?.monthlyFee)),
              ),
            ]),
          ),
          pw.SizedBox(height: 12),
          await s.sectionTitle('اقرار نامہ', 'Declaration'),
          await s.u(
            'میں اقرار کرتا/کرتی ہوں کہ درج بالا کوائف درست ہیں۔ میں نے '
            'مدرسے کی شرائط داخلہ و ہدایات پڑھ لی ہیں اور ان کی پابندی '
            'کروں گا/گی۔',
            size: 11,
            maxWidth: 500,
          ),
          pw.SizedBox(height: 18),
          await signatureSealRow(
              s, ['دستخط طالب علم', 'دستخط والد/سرپرست', 'دستخط مہتمم']),
        ];
        return w;
      },
    );
  }

  // ── شرائط داخلہ و ہدایات / Admission rules ────────────────────

  static Future<Uint8List> admissionRules(ReportContext ctx) async {
    final rules = admissionRuleLines(
      ctx.params.rulesOverride ?? ctx.branding.admissionRules,
    );
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'شرائط داخلہ و ہدایات',
      titleEn: 'Admission Rules & Instructions',
      body: (s) async {
        final w = <pw.Widget>[
          await s.u(
            'داخلے سے پہلے درج ذیل شرائط و ہدایات غور سے پڑھ لیں۔ '
            'داخلہ فارم پر دستخط کا مطلب ان شرائط کی قبولیت ہے۔',
            size: 11,
            color: _label,
            maxWidth: 500,
          ),
          pw.SizedBox(height: 14),
        ];
        for (var i = 0; i < rules.length; i++) {
          w.add(pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 9),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Align(
                    alignment: pw.Alignment.centerRight,
                    child: await s.u(rules[i], size: 11.5, maxWidth: 470),
                  ),
                ),
                pw.SizedBox(width: 10),
                pw.Container(
                  width: 26,
                  height: 26,
                  decoration: pw.BoxDecoration(
                    border:
                        pw.Border.all(color: PdfBuildScope.line, width: 0.8),
                    borderRadius: pw.BorderRadius.circular(13),
                  ),
                  child: pw.Center(
                    child: await s.u(urduNumeral(i + 1),
                        size: 11, bold: true, color: _label),
                  ),
                ),
              ],
            ),
          ));
        }
        w.addAll([
          pw.SizedBox(height: 16),
          await s.u(
            'میں نے شرائط داخلہ و ہدایات پڑھ اور سمجھ لی ہیں اور ان کی '
            'پابندی کا اقرار کرتا/کرتی ہوں۔',
            size: 11,
            maxWidth: 500,
          ),
          pw.SizedBox(height: 20),
          await _pair(
            s,
            ('نام طالب علم', null),
            ('جماعت/درجہ', null),
          ),
          await _pair(
            s,
            ('نام والد/سرپرست', null),
            ('رابطہ نمبر', null),
          ),
          pw.SizedBox(height: 14),
          await signatureSealRow(
              s, ['دستخط طالب علم', 'دستخط والد/سرپرست', 'دستخط مہتمم']),
          pw.SizedBox(height: 10),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: await s.u('تاریخ: ${todayIso()}', size: 10, color: _grey),
          ),
        ]);
        return w;
      },
    );
  }

  // ── وفاق امتحانی داخلہ فارم / Wifaq exam admission form ───────

  static Future<Uint8List> wifaqAdmissionForm(ReportContext ctx) async {
    final p = ctx.params;
    final List<ReportStudent> students;
    if (p.wholeClass && p.classId != null) {
      students = await ctx.data.students(p.tenantId, classId: p.classId);
      if (students.isEmpty) {
        return _notice(
            ctx,
            'وفاق امتحانی داخلہ فارم',
            'Wifaq Exam Admission Form',
            'اس جماعت میں کوئی طالب علم نہیں ملا۔',
            'No students found in this class.');
      }
    } else {
      final student = await ctx.data.studentById(p.tenantId, p.studentId ?? '');
      if (student == null) {
        return _notice(
            ctx,
            'وفاق امتحانی داخلہ فارم',
            'Wifaq Exam Admission Form',
            'طالب علم نہیں ملا۔',
            'Student not found in local records.');
      }
      students = [student];
    }

    // Subjects: editable list wins; else subjects recorded for the
    // selected exam; else blank lines to tick by hand.
    var subjects = (p.subjectsText ?? '')
        .split(RegExp(r'[\n,]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    String? examName;
    if (p.examId != null) {
      final exam = await ctx.data.examById(p.tenantId, p.examId!);
      examName = exam?.name;
      if (subjects.isEmpty) {
        subjects = await ctx.data.examSubjects(p.tenantId, p.examId!);
      }
    }
    final examTitle = (p.examTitle != null && p.examTitle!.trim().isNotEmpty)
        ? p.examTitle!.trim()
        : examName;

    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'وفاق امتحانی داخلہ فارم',
      titleEn: 'Wifaq Exam Admission Form',
      subtitleUr: examTitle,
      body: (s) async {
        final w = <pw.Widget>[];
        for (var i = 0; i < students.length; i++) {
          if (i > 0) w.add(pw.NewPage());
          w.addAll(await _wifaqForm(
            s,
            ctx,
            students[i],
            examTitle: examTitle,
            subjects: subjects,
          ));
        }
        return w;
      },
    );
  }

  static Future<List<pw.Widget>> _wifaqForm(
    PdfBuildScope s,
    ReportContext ctx,
    ReportStudent st, {
    required String? examTitle,
    required List<String> subjects,
  }) async {
    final p = ctx.params;
    final darja = examTitle ??
        classLabel(
          darjaName: st.darjaName,
          className: st.className,
          section: st.section,
        );
    final w = <pw.Widget>[
      await _pair(
        s,
        ('مدرسہ/جامعہ رجسٹریشن نمبر', ctx.branding.registrationNumber),
        ('امتحانی رول نمبر (دفتری)', null),
      ),
      await _pair(
        s,
        ('امتحان/درجہ', darja),
        ('سابقہ سال کا رول نمبر', p.previousRollNo),
      ),
      pw.SizedBox(height: 4),
      await s.sectionTitle('کوائفِ امیدوار', 'Candidate particulars'),
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: pw.Column(children: [
              await _field(s, 'نام امیدوار', st.name, valueMaxWidth: 240),
              await _field(s, 'ولدیت', st.fatherName, valueMaxWidth: 240),
              await _field(s, 'تاریخ پیدائش (ہندسوں میں)', st.dateOfBirth,
                  valueMaxWidth: 240),
              await _field(
                  s, 'تاریخ پیدائش (لفظوں میں)', urduDateWords(st.dateOfBirth),
                  valueMaxWidth: 240),
            ]),
          ),
          pw.SizedBox(width: 16),
          await _photoBox(s, st),
        ],
      ),
      await _cnicBoxes(s, 'ب فارم نمبر', st.bFormNo),
      await _pair(
        s,
        ('ضلع', p.district ?? st.district),
        ('رابطہ نمبر', st.phone),
      ),
      await _field(s, 'موجودہ پتہ', st.effectivePresentAddress),
      await _field(s, 'مستقل پتہ', st.permanentAddress),
      pw.SizedBox(height: 6),
      await s.sectionTitle('سابقہ تعلیم', 'Previous education'),
      await _field(s, 'سابقہ مدرسہ/جامعہ', st.previousInstitution),
      await _pair(
        s,
        ('سابقہ درجہ/تعلیم', st.previousEducation),
        ('عرصہ تعلیم', st.previousDuration),
      ),
      pw.SizedBox(height: 6),
      await s.sectionTitle('مضامین', 'Subjects'),
    ];
    if (subjects.isEmpty) {
      for (var i = 0; i < 6; i++) {
        w.add(
            await _checkItem(s, 'مضمون ${urduNumeral(i + 1)}', ticked: false));
      }
    } else {
      // Two columns of ticked subjects (candidate appears in these).
      for (var i = 0; i < subjects.length; i += 2) {
        w.add(pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              child: i + 1 < subjects.length
                  ? await _checkItem(s, subjects[i + 1], ticked: true)
                  : pw.SizedBox(),
            ),
            pw.SizedBox(width: 18),
            pw.Expanded(
              child: await _checkItem(s, subjects[i], ticked: true),
            ),
          ],
        ));
      }
    }
    w.addAll([
      pw.SizedBox(height: 10),
      // ── attestation box ──
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: PdfBuildScope.line, width: 1),
          borderRadius: pw.BorderRadius.circular(8),
        ),
        child: pw.Column(children: [
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: await s.u('تصدیق مدرسہ/جامعہ',
                size: 12, bold: true, color: _label),
          ),
          pw.SizedBox(height: 8),
          await s.u(
            'تصدیق کی جاتی ہے کہ مذکورہ امیدوار اس مدرسہ/جامعہ کا باقاعدہ '
            'طالب علم ہے، درج بالا کوائف ادارے کے ریکارڈ کے مطابق ہیں اور '
            'یہ امیدوار مذکورہ امتحان میں شرکت کا اہل ہے۔',
            size: 11,
            maxWidth: 490,
          ),
          pw.SizedBox(height: 16),
          await signatureSealRow(s, ['دستخط مہتمم', 'دستخط ناظم تعلیمات']),
        ]),
      ),
      pw.SizedBox(height: 14),
      await s.signatureRow(['دستخط امیدوار', 'دستخط والد/سرپرست']),
      pw.SizedBox(height: 10),
      pw.Align(
        alignment: pw.Alignment.centerRight,
        child: await s.u('تاریخ: ${todayIso()}', size: 10, color: _grey),
      ),
    ]);
    return w;
  }
}

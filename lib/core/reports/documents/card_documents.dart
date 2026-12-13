/// کارڈ و میرٹ دستاویزات — PDF بلڈرز
/// Admit card + merit list PDF builders (offline, tenant-branded).
///
/// Every name/mark comes from real local records — missing data
/// renders an honest notice or blank line, never invented values.
/// No per-subject paper dates exist in the schema, so the admit card
/// lists subjects without dates rather than fabricating a schedule.

import 'dart:typed_data';

import 'package:flutter/material.dart' show Color;
import 'package:pdf/widgets.dart' as pw;

import '../../utils/urdu_number_words.dart';
import '../data/report_models.dart';
import '../pdf_kit.dart';
import '../report_context.dart';
import 'document_helpers.dart';

class CardDocuments {
  CardDocuments._();

  // ── داخلہ کارڈ / Admit card ───────────────────────────────────

  /// One student, or (wholeClass) every student of the exam's class,
  /// two cards per row on A4 for cutting.
  static Future<Uint8List> admitCard(ReportContext ctx) async {
    final p = ctx.params;
    final exam = p.examId == null
        ? null
        : await ctx.data.examById(p.tenantId, p.examId!);
    if (exam == null) {
      return PdfKit.build(
        branding: ctx.branding,
        urdu: ctx.urdu,
        titleUr: 'داخلہ کارڈ',
        titleEn: 'Admit Card',
        body: (s) async => [
          await s.emptyNotice(
            'امتحان منتخب نہیں یا مقامی ریکارڈ میں نہیں ملا۔',
            'No exam selected, or the exam was not found locally.',
          ),
        ],
      );
    }
    final subjects = await ctx.data.examSubjects(p.tenantId, exam.id);
    final List<ReportStudent> roster;
    if (p.wholeClass) {
      roster = await ctx.data
          .students(p.tenantId, classId: p.classId ?? exam.classId);
    } else {
      final one = await ctx.data.studentById(p.tenantId, p.studentId ?? '');
      roster = one == null ? [] : [one];
    }
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'داخلہ کارڈ',
      titleEn: 'Admit Card',
      subtitleUr: exam.name,
      body: (s) async {
        if (roster.isEmpty) {
          return [
            await s.emptyNotice(
              'کوئی طالب علم نہیں ملا۔',
              'No student found for this admit card.',
            ),
          ];
        }
        final w = <pw.Widget>[];
        for (var i = 0; i < roster.length; i += 2) {
          w.add(pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                  child: await _admitCardWidget(
                      s, ctx, exam, roster[i], subjects)),
              pw.SizedBox(width: 12),
              pw.Expanded(
                child: i + 1 < roster.length
                    ? await _admitCardWidget(
                        s, ctx, exam, roster[i + 1], subjects)
                    : pw.SizedBox(),
              ),
            ],
          ));
          w.add(pw.SizedBox(height: 12));
        }
        return w;
      },
    );
  }

  static Future<pw.Widget> _admitCardWidget(
    PdfBuildScope s,
    ReportContext ctx,
    ReportExam exam,
    ReportStudent student,
    List<String> subjects,
  ) async {
    const white = Color(0xFFFFFFFF);
    final cls = classLabel(
      darjaName: student.darjaName,
      className: student.className ?? exam.className,
      section: student.section,
    );
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfBuildScope.line),
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: pw.BoxDecoration(color: s.primary),
            child: pw.Row(
              children: [
                s.logoOrEmblem(size: 24),
                pw.SizedBox(width: 6),
                pw.Expanded(
                  child: await s.u(
                    ctx.branding.nameUrdu ?? ctx.branding.name,
                    size: 11,
                    bold: true,
                    color: white,
                    maxWidth: 130,
                  ),
                ),
                await s.u('داخلہ کارڈ', size: 10, bold: true, color: white),
              ],
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.all(8),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                await fieldRow(s, 'امتحان', exam.name),
                if (exam.examDate != null)
                  await fieldRow(
                      s, 'تاریخ امتحان', urduDateShort(exam.examDate)),
                await fieldRow(s, 'نام طالب علم', student.name),
                await fieldRow(s, 'ولدیت', student.fatherName),
                await fieldRow(s, 'رول نمبر', student.rollNo),
                await fieldRow(s, 'جماعت / درجہ', cls),
                if (subjects.isNotEmpty) ...[
                  pw.SizedBox(height: 4),
                  await s.u('مضامین:', size: 10, bold: true, maxWidth: 200),
                  pw.SizedBox(height: 2),
                  await s.u(subjects.join('، '), size: 10, maxWidth: 220),
                ],
                pw.SizedBox(height: 10),
                await signatureSealRow(s, ['دستخط ناظم امتحانات']),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── میرٹ لسٹ / Merit list ─────────────────────────────────────

  /// Ranked list for one exam (optionally one class). Dense ranking:
  /// equal totals share a position. Top three rows highlighted.
  /// Students without usable marks are listed unranked at the end —
  /// never ranked on synthetic zeroes.
  static Future<Uint8List> meritList(ReportContext ctx) async {
    final p = ctx.params;
    final exam = p.examId == null
        ? null
        : await ctx.data.examById(p.tenantId, p.examId!);
    if (exam == null) {
      return PdfKit.build(
        branding: ctx.branding,
        urdu: ctx.urdu,
        titleUr: 'میرٹ لسٹ',
        titleEn: 'Merit List',
        body: (s) async => [
          await s.emptyNotice(
            'امتحان منتخب نہیں یا مقامی ریکارڈ میں نہیں ملا۔',
            'No exam selected, or the exam was not found locally.',
          ),
        ],
      );
    }
    var outcomes = await ctx.data.examOutcomes(p.tenantId, exam.id);
    if (p.classId != null) {
      final roster = await ctx.data.students(p.tenantId, classId: p.classId);
      final ids = {for (final s in roster) s.id};
      outcomes = outcomes.where((o) => ids.contains(o.studentId)).toList();
      // Re-rank within the class (positions from the whole exam would
      // mislead on a class merit list).
      for (final o in outcomes) {
        o.position = 0;
      }
      assignDensePositions(outcomes);
      outcomes.sort((a, b) {
        if (a.position == 0 && b.position == 0) {
          return (a.rollNo ?? '').compareTo(b.rollNo ?? '');
        }
        if (a.position == 0) return 1;
        if (b.position == 0) return -1;
        return a.position.compareTo(b.position);
      });
    }
    return PdfKit.build(
      branding: ctx.branding,
      urdu: ctx.urdu,
      titleUr: 'میرٹ لسٹ',
      titleEn: 'Merit List',
      subtitleUr: exam.name,
      subtitleEn: exam.className,
      body: (s) async {
        final ranked = outcomes.where((o) => o.hasMarks).toList();
        if (ranked.isEmpty) {
          return [
            await s.emptyNotice(
              'اس امتحان کے نمبرات ابھی درج نہیں ہوئے۔',
              'No marks recorded for this exam yet.',
            ),
          ];
        }
        final rows = <List<String>>[
          for (final o in outcomes)
            [
              o.position == 0 ? '—' : '${o.position}',
              o.studentName,
              o.rollNo ?? '—',
              o.hasMarks
                  ? '${fmtMoney(o.obtained)} / ${fmtMoney(o.total)}'
                  : 'نمبر درج نہیں',
              o.percentage == null
                  ? '—'
                  : '${o.percentage!.toStringAsFixed(1)}٪',
              gradeFor(o.percentage),
            ],
        ];
        return [
          await s.dataTable(
            headers: const [
              'پوزیشن',
              'نام طالب علم',
              'رول نمبر',
              'حاصل / کل نمبر',
              'فیصد',
              'گریڈ',
            ],
            rows: rows,
            highlightRows: {
              for (var i = 0; i < outcomes.length; i++)
                if (outcomes[i].position >= 1 && outcomes[i].position <= 3) i,
            },
          ),
          pw.SizedBox(height: 24),
          await signatureSealRow(s, ['دستخط ناظم امتحانات', 'دستخط مہتمم']),
        ];
      },
    );
  }
}

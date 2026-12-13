/// نظام الاوقات — PDF بلڈر (Phase 15a)
/// Class timetable PDF (offline rendering of already-loaded rows,
/// tenant-branded), mirroring the payslip pipeline. Every cell
/// comes from real timetable entries — an empty cell prints «—»,
/// never an invented lesson.
library;

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../data/models/timetable.dart';
import '../pdf_kit.dart';
import '../report_branding.dart';
import '../urdu_pdf.dart';

class TimetablePdf {
  TimetablePdf._();

  static Future<Uint8List> build({
    required ReportBranding branding,
    required UrduPdf urdu,
    required String classLabel,
    required List<TimetablePeriod> periods,
    required List<TimetableEntry> entries,
  }) async {
    final grid = timetableGrid(entries);
    return PdfKit.build(
      branding: branding,
      urdu: urdu,
      titleUr: 'نظام الاوقات',
      titleEn: 'Timetable',
      subtitleUr: classLabel,
      pageFormat: PdfPageFormat.a4.landscape,
      body: (s) async {
        if (periods.isEmpty) {
          return [
            await s.emptyNotice(
              'ابھی پیریڈ ترتیب نہیں دیے گئے۔',
              'No periods have been set up yet.',
            ),
          ];
        }
        final headers = <String>[
          'پیریڈ',
          for (final d in timetableWeekdayOrder) timetableWeekdayUrdu[d]!,
        ];
        final rows = <List<String>>[
          for (final p in periods)
            [
              '${p.name}\n${p.timeRangeLabel}',
              for (final d in timetableWeekdayOrder)
                if (p.isBreak) 'وقفہ' else _cell(grid['${p.id}|$d']),
            ],
        ];
        return <pw.Widget>[
          await s.dataTable(
            headers: headers,
            rows: rows,
            headerSize: 10,
            cellSize: 9,
          ),
          pw.SizedBox(height: 24),
          await s.signatureRow(['دستخط ناظم تعلیمات', 'دستخط مہتمم']),
        ];
      },
    );
  }

  static String _cell(TimetableEntry? e) {
    if (e == null) return '—';
    final parts = <String>[
      e.subject,
      if (e.teacherName != null && e.teacherName!.trim().isNotEmpty)
        e.teacherName!.trim(),
      if (e.room != null && e.room!.trim().isNotEmpty) 'کمرہ ${e.room!.trim()}',
    ];
    return parts.join('\n');
  }
}

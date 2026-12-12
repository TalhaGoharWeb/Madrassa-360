import 'dart:convert';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/import/bulk_import.dart';
import 'package:madrasa_360/core/import/import_fields.dart';
import 'package:madrasa_360/core/import/tabular_file.dart';
import 'package:madrasa_360/data/models/darja.dart';
import 'package:madrasa_360/data/models/staff.dart';
import 'package:madrasa_360/data/repositories/student_repository.dart'
    show DuplicateStudentException;

/// Phase 13d: Excel/CSV bulk import core — parser, header detection,
/// row validation, execution honesty. No database anywhere: savers
/// are fakes, files are built in memory.
void main() {
  group('CSV parsing', () {
    test('BOM + Urdu headers + rows', () {
      final bytes = utf8.encode(
          '\uFEFFنام,والد کا نام,جماعت\r\nاحمد رضا,محمد اسلم,درجہ سوم\r\n');
      final table = parseTabularFile('talaba.csv', bytes);
      expect(table.headers, ['نام', 'والد کا نام', 'جماعت']);
      expect(table.rows, [
        ['احمد رضا', 'محمد اسلم', 'درجہ سوم'],
      ]);
      expect(table.rowNumbers, [2]);
    });

    test('quoting: commas, escaped quotes, embedded newline', () {
      final bytes = utf8.encode('Name,Address\n'
          '"Ahmed, Raza","House ""A"", Lahore"\n'
          'Bilal,"Line1\nLine2"\n');
      final table = parseTabularFile('a.csv', bytes);
      expect(table.rows[0], ['Ahmed, Raza', 'House "A", Lahore']);
      expect(table.rows[1], ['Bilal', 'Line1\nLine2']);
    });

    test('semicolon delimiter is sniffed', () {
      final table =
          parseTabularFile('a.csv', utf8.encode('Name;Father\nAhmed;Aslam\n'));
      expect(table.headers, ['Name', 'Father']);
      expect(table.rows.single, ['Ahmed', 'Aslam']);
    });

    test('empty rows dropped, spreadsheet row numbers kept', () {
      final table =
          parseTabularFile('a.csv', utf8.encode('Name\n\nAhmed\n\n\nBilal\n'));
      expect(table.rows, [
        ['Ahmed'],
        ['Bilal'],
      ]);
      expect(table.rowNumbers, [3, 6]);
    });

    test('short rows padded to header width', () {
      final table = parseTabularFile('a.csv', utf8.encode('A,B,C\nonly\n'));
      expect(table.rows.single, ['only', '', '']);
    });

    test('empty file, header-only file, wrong extension all fail honestly', () {
      expect(() => parseTabularFile('a.csv', utf8.encode('')),
          throwsA(isA<ImportParseException>()));
      expect(() => parseTabularFile('a.csv', utf8.encode('Name,Father\n')),
          throwsA(isA<ImportParseException>()));
      expect(() => parseTabularFile('a.pdf', utf8.encode('x')),
          throwsA(isA<ImportParseException>()));
      expect(() => parseTabularFile('a.xlsx', utf8.encode('not a zip')),
          throwsA(isA<ImportParseException>()));
    });

    test('row cap rejects the whole file', () {
      final sb = StringBuffer('Name\n');
      for (var i = 0; i < kMaxImportRows + 1; i++) {
        sb.writeln('Student $i');
      }
      expect(
        () => parseTabularFile('big.csv', utf8.encode(sb.toString())),
        throwsA(predicate<ImportParseException>(
            (e) => e.messageUrdu.contains('$kMaxImportRows'))),
      );
    });
  });

  group('XLSX parsing', () {
    test('text, numeric phone, salary double and date cells', () {
      final workbook = Excel.createExcel();
      final sheet = workbook[workbook.getDefaultSheet()!];
      sheet.appendRow([
        TextCellValue('نام'),
        TextCellValue('فون'),
        TextCellValue('تنخواہ'),
        TextCellValue('تاریخ پیدائش'),
      ]);
      sheet.appendRow([
        TextCellValue('احمد رضا'),
        IntCellValue(3001234567),
        DoubleCellValue(30000.5),
        DateCellValue(year: 2015, month: 3, day: 12),
      ]);
      final table = parseTabularFile('a.xlsx', workbook.encode()!);
      expect(table.headers, ['نام', 'فون', 'تنخواہ', 'تاریخ پیدائش']);
      // No scientific notation for the phone, ISO date out.
      expect(table.rows.single,
          ['احمد رضا', '3001234567', '30000.5', '2015-03-12']);
    });
  });

  group('header auto-detection', () {
    test('English headers map to student fields', () {
      final mapping = autoDetectMapping(kStudentImportFields,
          ['Student Name', 'Father Name', 'Class', 'Roll No', 'Mobile']);
      expect(mapping, {
        'name': 0,
        'father_name': 1,
        'class': 2,
        'roll_no': 3,
        'phone': 4,
      });
    });

    test('Urdu headers map to student fields', () {
      final mapping = autoDetectMapping(kStudentImportFields,
          ['طالب علم کا نام', 'والد کا نام', 'جماعت', 'رول نمبر', 'فون نمبر']);
      expect(mapping['name'], 0);
      expect(mapping['father_name'], 1);
      expect(mapping['class'], 2);
      expect(mapping['roll_no'], 3);
      expect(mapping['phone'], 4);
    });

    test('containment match, one column per field', () {
      final mapping = autoDetectMapping(
          kStaffImportFields, ['Employee Name (Full)', 'Monthly Salary']);
      expect(mapping['name'], 0);
      expect(mapping['salary'], 1);
    });

    test('template headers auto-map every field (round trip)', () {
      for (final kind in ImportKind.values) {
        final table = parseTabularFile(
            'template.csv', utf8.encode(buildImportTemplateCsv(kind)));
        final mapping = autoDetectMapping(importFieldsFor(kind), table.headers);
        expect(mapping.length, importFieldsFor(kind).length,
            reason: '$kind template must map fully');
        final xlsx =
            parseTabularFile('template.xlsx', buildImportTemplateXlsx(kind));
        expect(xlsx.rowCount, 2);
      }
    });
  });

  group('cell value parsing', () {
    test('dates: ISO, day-first, Urdu digits, impossible rejected', () {
      expect(parseImportDate('2015-03-12'), '2015-03-12');
      expect(parseImportDate('12/03/2015'), '2015-03-12');
      expect(parseImportDate('12-3-15'), '2015-03-12');
      expect(parseImportDate('۱۲/۰۳/۲۰۱۵'), '2015-03-12');
      expect(parseImportDate('31/02/2015'), isNull);
      expect(parseImportDate('not a date'), isNull);
      expect(parseImportDate(''), isNull);
    });

    test('money: commas, Rs, Urdu digits', () {
      expect(parseImportMoney('30,000'), 30000);
      expect(parseImportMoney('Rs 35000'), 35000);
      expect(parseImportMoney('۳۰۰۰۰ روپے'), 30000);
      expect(parseImportMoney('abc'), isNull);
    });

    test('sections', () {
      expect(parseImportSection('الف'), 'الف');
      expect(parseImportSection('B'), 'ب');
      expect(parseImportSection('3'), 'ج');
      expect(parseImportSection('سیکشن د'), 'د');
      expect(parseImportSection('ز'), isNull);
    });
  });

  group('student row preparation', () {
    final darjas = [
      const Darja(
          id: 'd1',
          tenantId: 't1',
          nameUrdu: 'درجہ سوم',
          nameEnglish: 'Class 3',
          level: 'dars_e_nizami'),
      const Darja(
          id: 'd2',
          tenantId: 't1',
          nameUrdu: 'حفظ',
          nameEnglish: 'Hifz',
          level: 'hifz'),
    ];

    ParsedTable tableOf(String csv) =>
        parseTabularFile('s.csv', utf8.encode(csv));

    List<PreparedRow<StudentDraft>> prepare(
      String csv, {
      Set<String> rolls = const {},
      Darja? defaultDarja,
      bool createMissing = false,
    }) {
      final table = tableOf(csv);
      return prepareStudentRows(
        table: table,
        mapping: autoDetectMapping(kStudentImportFields, table.headers),
        darjas: darjas,
        existingRollNos: rolls,
        defaultDarja: defaultDarja,
        createMissingDarja: createMissing,
        todayIso: '2026-12-12',
      );
    }

    test('happy path: class matched by Urdu and English name', () {
      final rows = prepare('نام,والد کا نام,جماعت,فون نمبر\n'
          'احمد,اسلم,درجہ سوم,03001234567\n'
          'بلال,رحمٰن,Hifz,03219876543\n');
      expect(rows.every((r) => r.isReady), isTrue);
      expect(rows[0].draft!.darjaId, 'd1');
      expect(rows[1].draft!.darjaId, 'd2');
      expect(rows[0].draft!.section, 'الف');
      expect(rows[0].draft!.dateOfAdmit, '2026-12-12');
    });

    test('section suffix in class name is honoured', () {
      final rows = prepare('نام,والد کا نام,جماعت\nاحمد,اسلم,درجہ سوم (ب)\n');
      expect(rows.single.draft!.darjaId, 'd1');
      expect(rows.single.draft!.section, 'ب');
    });

    test('missing name/father/class are row errors with row numbers', () {
      final rows = prepare('نام,والد کا نام,جماعت\n'
          ',اسلم,درجہ سوم\n'
          'احمد,,درجہ سوم\n'
          'بلال,رحمٰن,\n');
      expect(rows.map((r) => r.error!.rowNumber), [2, 3, 4]);
      expect(rows[0].error!.reasonUrdu, contains('نام'));
      expect(rows[2].error!.reasonUrdu, contains('جماعت'));
    });

    test('unmatched class errors; create-missing makes it pending', () {
      const csv = 'نام,والد کا نام,جماعت\nاحمد,اسلم,درجہ نہم\n';
      final strict = prepare(csv);
      expect(strict.single.error!.reasonUrdu, contains('درجہ نہم'));

      final creating = prepare(csv, createMissing: true);
      expect(creating.single.isReady, isTrue);
      expect(creating.single.draft!.pendingDarjaName, 'درجہ نہم');
      expect(creating.single.draft!.darjaId, '');
    });

    test('default darja covers classless files', () {
      final rows =
          prepare('نام,والد کا نام\nاحمد,اسلم\n', defaultDarja: darjas.first);
      expect(rows.single.draft!.darjaId, 'd1');
    });

    test('duplicate roll (existing and in-file) skipped, never reused', () {
      final rows = prepare(
        'نام,والد کا نام,جماعت,رول نمبر\n'
        'احمد,اسلم,درجہ سوم,101\n'
        'بلال,رحمٰن,درجہ سوم,102\n'
        'زید,اکرم,حفظ,102\n',
        rolls: {'101'},
      );
      expect(rows[0].error!.reasonUrdu, contains('رول نمبر'));
      expect(rows[1].isReady, isTrue);
      expect(rows[2].error!.reasonUrdu, contains('رول نمبر'));
    });

    test('in-file duplicate identity skipped', () {
      final rows = prepare('نام,والد کا نام,جماعت\n'
          'احمد رضا,محمد اسلم,درجہ سوم\n'
          'احمد رضا,محمد اسلم,درجہ سوم\n'
          'احمد رضا,محمد اسلم,حفظ\n');
      expect(rows[0].isReady, isTrue);
      expect(rows[1].error!.reasonUrdu, contains('پہلے آ چکا'));
      expect(rows[2].isReady, isTrue); // different class = different student
    });

    test('bad date is a row error, good date normalised', () {
      final rows = prepare('نام,والد کا نام,جماعت,تاریخ پیدائش\n'
          'احمد,اسلم,درجہ سوم,31/02/2015\n'
          'بلال,رحمٰن,حفظ,12/03/2015\n');
      expect(rows[0].error!.reasonUrdu, contains('تاریخ پیدائش'));
      expect(rows[1].draft!.dateOfBirth, '2015-03-12');
    });
  });

  group('staff row preparation', () {
    List<PreparedRow<Staff>> prepare(String csv,
        {Set<String> existing = const {}}) {
      final table = parseTabularFile('s.csv', utf8.encode(csv));
      return prepareStaffRows(
        table: table,
        mapping: autoDetectMapping(kStaffImportFields, table.headers),
        tenantId: 't1',
        existingKeys: existing,
        todayIso: '2026-12-12',
      );
    }

    test('happy path with salary formats and department default', () {
      final rows = prepare('نام,والد کا نام,عہدہ,فون نمبر,تنخواہ\n'
          'مولانا یوسف,عبداللہ,استاد حفظ,03001234567,"35,000"\n');
      final staff = rows.single.draft!;
      expect(staff.salary, 35000);
      expect(staff.department, 'تعلیمی');
      expect(staff.joiningDate, '2026-12-12');
    });

    test('required fields enforced like the form', () {
      final rows = prepare('نام,والد کا نام,عہدہ,فون نمبر,تنخواہ\n'
          'یوسف,عبداللہ,,03001234567,35000\n'
          'احمد,رمضان,استاد,,30000\n'
          'بلال,اکرم,استاد,03219876543,\n'
          'زید,حسن,استاد,03331234567,abc\n');
      expect(rows.every((r) => !r.isReady), isTrue);
      expect(rows[0].error!.reasonUrdu, contains('عہدہ'));
      expect(rows[1].error!.reasonUrdu, contains('فون'));
      expect(rows[2].error!.reasonUrdu, contains('تنخواہ'));
      expect(rows[3].error!.reasonUrdu, contains('تنخواہ'));
    });

    test('existing and in-file duplicates skipped', () {
      const csv = 'نام,والد کا نام,عہدہ,فون نمبر,تنخواہ\n'
          'یوسف,عبداللہ,استاد,03001234567,35000\n'
          'یوسف,عبداللہ,استاد,0300-1234567,35000\n';
      final inFile = prepare(csv);
      expect(inFile[0].isReady, isTrue);
      expect(inFile[1].error!.reasonUrdu, contains('پہلے سے موجود'));

      final existing = prepare(csv,
          existing: {staffImportKey('یوسف', 'عبداللہ', '03001234567')});
      expect(existing[0].error!.reasonUrdu, contains('پہلے سے موجود'));
    });

    test('department aliases map, unknown kept as written', () {
      final rows = prepare('نام,والد کا نام,عہدہ,فون نمبر,تنخواہ,شعبہ\n'
          'یوسف,عبداللہ,استاد,03001234567,35000,admin\n'
          'احمد,رمضان,خادم,03219876543,20000,باورچی خانہ\n');
      expect(rows[0].draft!.department, 'انتظامیہ');
      expect(rows[1].draft!.department, 'باورچی خانہ');
    });
  });

  group('execution', () {
    PreparedRow<String> ok(int n, String v) => PreparedRow.ok(n, v);
    PreparedRow<String> bad(int n) => PreparedRow.failed(
        n, ImportRowError(rowNumber: n, reasonUrdu: 'خرابی'));

    test('failed row never aborts the rest; tally is exact', () async {
      final saved = <String>[];
      final outcome = await runImport<String>(
        rows: [ok(2, 'a'), bad(3), ok(4, 'b'), ok(5, 'c')],
        save: (v) async {
          if (v == 'b') throw const DuplicateStudentException();
          saved.add(v);
        },
        isCancelled: () => false,
        errorReason: studentSaveErrorReason,
      );
      expect(saved, ['a', 'c']);
      expect(outcome.imported, 2);
      expect(outcome.skipped.length, 2);
      expect(outcome.skipped[1].reasonUrdu, contains('پہلے سے موجود'));
      expect(outcome.cancelled, isFalse);
      expect(outcome.notProcessed, 0);
    });

    test('cancel stops cleanly and reports the remainder honestly', () async {
      var cancel = false;
      final saved = <String>[];
      final outcome = await runImport<String>(
        rows: [ok(2, 'a'), ok(3, 'b'), ok(4, 'c'), ok(5, 'd')],
        save: (v) async {
          saved.add(v);
          if (v == 'b') cancel = true;
        },
        isCancelled: () => cancel,
      );
      expect(saved, ['a', 'b']);
      expect(outcome.imported, 2);
      expect(outcome.cancelled, isTrue);
      expect(outcome.notProcessed, 2);
      expect(outcome.skipped, isEmpty);
    });

    test('progress reports every processed row', () async {
      final progress = <int>[];
      await runImport<String>(
        rows: [ok(2, 'a'), bad(3), ok(4, 'b')],
        save: (_) async {},
        isCancelled: () => false,
        onProgress: (done, total) => progress.add(done),
      );
      expect(progress, [1, 2, 3]);
    });
  });
}

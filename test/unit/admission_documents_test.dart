/// Phase 14d: admission fields, CNIC formatting, sharait rules,
/// import columns, migration 071, and printable admission PDFs.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart' show Color, TextEditingValue;
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/admission/admission_rules.dart';
import 'package:madrasa_360/core/import/bulk_import.dart';
import 'package:madrasa_360/core/import/import_fields.dart';
import 'package:madrasa_360/core/import/tabular_file.dart';
import 'package:madrasa_360/core/reports/data/report_data.dart';
import 'package:madrasa_360/core/reports/documents/admission_documents.dart';
import 'package:madrasa_360/core/reports/report_branding.dart';
import 'package:madrasa_360/core/reports/report_context.dart';
import 'package:madrasa_360/core/reports/report_params.dart';
import 'package:madrasa_360/core/reports/urdu_pdf.dart';
import 'package:madrasa_360/core/utils/cnic_format.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/models/darja.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/students/admission_fields_section.dart';

Student _student() => const Student(
      id: 's1',
      tenantId: 't1',
      rollNo: 'R-101',
      name: 'احمد رضا',
      fatherName: 'محمد اسلم',
      darjaId: 'd1',
      darjaName: 'درجہ سوم',
      classId: 'c1',
      className: 'جماعت الف',
      section: 'الف',
      dateOfBirth: '2015-01-15',
      dateOfAdmit: '2026-12-01',
      phone: '03001234567',
      bFormNo: '35202-1234567-1',
      fatherCnic: '35202-7654321-2',
      motherName: 'فاطمہ بی بی',
      motherCnic: '35202-1111111-3',
      fatherOccupation: 'مزدور',
      guardianName: 'محمد اکرم',
      guardianRelation: 'چچا',
      guardianCnic: '35202-2222222-4',
      presentAddress: 'محلہ اسلام آباد، لاہور',
      permanentAddress: 'گاؤں چک 12، قصور',
      district: 'لاہور',
      whatsappNo: '03211234567',
      previousEducation: 'ناظرہ قرآن',
      previousInstitution: 'جامعہ اسلامیہ لاہور',
      previousDuration: 'دو سال',
      desiredClass: 'درجہ سوم',
      familyNo: 'F-7',
      admissionFee: 2000,
      monthlyFee: 1500,
      docFatherCnicReceived: true,
      docBFormReceived: true,
    );

void main() {
  group('CNIC / B-form formatting', () {
    test('13 digits format 5-7-1 from any spacing', () {
      expect(formatCnic('3520212345671'), '35202-1234567-1');
      expect(formatCnic('35202 1234567 1'), '35202-1234567-1');
      expect(formatCnic('35202-1234567-1'), '35202-1234567-1');
      expect(formatCnic('۳۵۲۰۲۱۲۳۴۵۶۷۱'), '35202-1234567-1');
    });

    test('legacy shapes pass through untouched, empty is null', () {
      expect(formatCnic('OLD-123'), 'OLD-123');
      expect(formatCnic(' 12345 '), '12345');
      expect(formatCnic(''), isNull);
      expect(formatCnic(null), isNull);
    });

    test('validator: new bad value blocked, legacy untouched allowed', () {
      expect(cnicValidator(''), isNull);
      expect(cnicValidator('35202-1234567-1'), isNull);
      expect(cnicValidator('12345'), isNotNull);
      expect(cnicValidator('OLD-123', initial: 'OLD-123'), isNull);
      expect(cnicValidator('OLD-124', initial: 'OLD-123'), isNotNull);
    });

    test('input formatter inserts dashes live and caps at 13', () {
      const f = CnicInputFormatter();
      final v = f.formatEditUpdate(
        TextEditingValue.empty,
        const TextEditingValue(text: '3520212345671999'),
      );
      expect(v.text, '35202-1234567-1');
    });
  });

  group('sharait rules', () {
    test('default rules are original, simple, one per line', () {
      final lines = admissionRuleLines(null);
      expect(lines.length, greaterThanOrEqualTo(10));
      expect(lines.first, contains('داخلہ فارم'));
    });

    test('tenant text: numbering/bullets stripped, blanks dropped', () {
      final lines = admissionRuleLines('1. پہلی شرط\n\n- دوسری شرط\n۳۔ تیسری');
      expect(lines, ['پہلی شرط', 'دوسری شرط', 'تیسری']);
    });

    test('blank tenant text falls back to default', () {
      expect(admissionRuleLines('   \n '), admissionRuleLines(null));
      expect(urduNumeral(12), '۱۲');
    });
  });

  group('Student admission fields', () {
    test('toJson/fromJson round-trip preserves every field', () {
      final s = _student();
      final back = Student.fromJson({
        'id': s.id,
        ...s.toJson(),
        'darjas': {'name': s.darjaName},
        'classes': {'name': s.className},
      });
      expect(back.bFormNo, s.bFormNo);
      expect(back.fatherCnic, s.fatherCnic);
      expect(back.motherName, s.motherName);
      expect(back.motherCnic, s.motherCnic);
      expect(back.fatherOccupation, s.fatherOccupation);
      expect(back.guardianName, s.guardianName);
      expect(back.guardianRelation, s.guardianRelation);
      expect(back.guardianCnic, s.guardianCnic);
      expect(back.presentAddress, s.presentAddress);
      expect(back.permanentAddress, s.permanentAddress);
      expect(back.district, s.district);
      expect(back.whatsappNo, s.whatsappNo);
      expect(back.previousEducation, s.previousEducation);
      expect(back.previousInstitution, s.previousInstitution);
      expect(back.previousDuration, s.previousDuration);
      expect(back.desiredClass, s.desiredClass);
      expect(back.familyNo, s.familyNo);
      expect(back.admissionFee, 2000);
      expect(back.monthlyFee, 1500);
      expect(back.docFatherCnicReceived, isTrue);
      expect(back.docBFormReceived, isTrue);
      expect(back.docPreviousCertificateReceived, isFalse);
      // Legacy address mirrors the present address.
      expect(back.address, s.presentAddress);
      expect(back.effectiveWhatsappNo, '03211234567');
    });

    test('legacy row: address becomes present address, rest null', () {
      final s = Student.fromJson({
        'id': 'old',
        'tenant_id': 't1',
        'name': 'پرانا طالب علم',
        'father_name': 'والد',
        'address': 'پرانا پتہ',
      });
      expect(s.presentAddress, 'پرانا پتہ');
      expect(s.effectivePresentAddress, 'پرانا پتہ');
      expect(s.bFormNo, isNull);
      expect(s.docBFormReceived, isFalse);
    });

    test('copyWith can clear nullable fields, omitted keeps them', () {
      final s = _student();
      expect(s.copyWith().motherName, 'فاطمہ بی بی');
      expect(s.copyWith(motherName: null).motherName, isNull);
      expect(s.copyWith(monthlyFee: null).monthlyFee, isNull);
      expect(s.copyWith(phone: null).phone, isNull);
    });

    test('AdmissionFormValues apply + clear round-trip', () {
      final s = _student();
      final values = AdmissionFormValues.fromStudent(s);
      final applied = values.applyTo(s);
      expect(applied.bFormNo, s.bFormNo);
      expect(applied.familyNo, 'F-7');
      const cleared = AdmissionFormValues(dateOfAdmit: '2026-12-01');
      final after = cleared.applyTo(s);
      expect(after.motherName, isNull);
      expect(after.presentAddress, isNull);
      expect(after.address, isNull);
      expect(after.docBFormReceived, isFalse);
    });
  });

  group('migration 071 file', () {
    test('idempotent columns + ledger stamp, no RLS/policy change', () {
      final sql = File('supabase/migrations/071_admission_fields.sql')
          .readAsStringSync();
      for (final col in [
        'b_form_no',
        'father_cnic',
        'mother_name',
        'mother_cnic',
        'father_occupation',
        'guardian_name',
        'guardian_relation',
        'guardian_cnic',
        'present_address',
        'permanent_address',
        'district',
        'whatsapp_no',
        'previous_education',
        'previous_institution',
        'previous_duration',
        'desired_class',
        'family_no',
        'admission_fee',
        'monthly_fee',
        'doc_father_cnic_received',
        'doc_b_form_received',
        'doc_previous_certificate_received',
        'admission_rules',
      ]) {
        expect(sql, contains('ADD COLUMN IF NOT EXISTS $col'), reason: col);
      }
      expect(sql, contains("'071_admission_fields'"));
      expect(sql, contains('ON CONFLICT DO NOTHING'));
      // Row-level RLS already covers new columns; no policy churn.
      expect(sql.toUpperCase(), isNot(contains('CREATE POLICY')));
      expect(sql.toUpperCase(), isNot(contains('DROP POLICY')));
    });
  });

  group('Excel import admission columns', () {
    const darjas = [
      Darja(
          id: 'd1',
          tenantId: 't1',
          nameUrdu: 'درجہ سوم',
          nameEnglish: 'Class 3',
          level: 'dars_e_nizami'),
    ];

    List<PreparedRow<StudentDraft>> prepare(String csv) {
      final table = parseTabularFile('s.csv', utf8.encode(csv));
      return prepareStudentRows(
        table: table,
        mapping: autoDetectMapping(kStudentImportFields, table.headers),
        darjas: darjas,
        existingRollNos: const {},
        todayIso: '2026-12-13',
      );
    }

    test('Urdu headers auto-detect and values land on the draft', () {
      final rows = prepare(
        'نام,والد کا نام,جماعت,ب فارم نمبر,والد کا شناختی کارڈ,والدہ کا نام,'
        'موجودہ پتہ,مستقل پتہ,ضلع,واٹس ایپ نمبر,سابقہ تعلیم,سابقہ مدرسہ,'
        'خاندان نمبر,داخلہ فیس,ماہانہ فیس\n'
        'احمد رضا,محمد اسلم,درجہ سوم,3520212345671,3520276543212,فاطمہ بی بی,'
        'لاہور,قصور,لاہور,03211234567,ناظرہ,جامعہ اسلامیہ,F-7,2000,1500\n',
      );
      final d = rows.single.draft!;
      expect(d.bFormNo, '35202-1234567-1');
      expect(d.fatherCnic, '35202-7654321-2');
      expect(d.motherName, 'فاطمہ بی بی');
      expect(d.presentAddress, 'لاہور');
      expect(d.permanentAddress, 'قصور');
      expect(d.district, 'لاہور');
      expect(d.whatsappNo, '03211234567');
      // WhatsApp-only sheet still yields a contact number.
      expect(d.phone, '03211234567');
      expect(d.previousEducation, 'ناظرہ');
      expect(d.previousInstitution, 'جامعہ اسلامیہ');
      expect(d.familyNo, 'F-7');
      expect(d.admissionFee, 2000);
      expect(d.monthlyFee, 1500);
      final student = d.toStudent(tenantId: 't1', darjaId: 'd1');
      expect(student.bFormNo, '35202-1234567-1');
      expect(student.address, 'لاہور');
    });

    test('guardian header maps to guardian, not father', () {
      final table = parseTabularFile(
        's.csv',
        utf8.encode('نام,والد کا نام,جماعت,سرپرست کا نام,سرپرست کا رشتہ\n'
            'احمد,اسلم,درجہ سوم,اکرم,چچا\n'),
      );
      final mapping = autoDetectMapping(kStudentImportFields, table.headers);
      expect(mapping['guardian_name'], 3);
      expect(mapping['father_name'], 1);
      expect(mapping['guardian_relation'], 4);
    });

    test('unreadable fee is a row error, legacy CNIC never rejected', () {
      final badFee = prepare('نام,والد کا نام,جماعت,ماہانہ فیس\n'
          'احمد,اسلم,درجہ سوم,abc\n');
      expect(badFee.single.isReady, isFalse);
      expect(badFee.single.error!.reasonUrdu, contains('ماہانہ فیس'));

      final legacy = prepare('نام,والد کا نام,جماعت,ب فارم نمبر\n'
          'احمد,اسلم,درجہ سوم,OLD-123\n');
      expect(legacy.single.draft!.bFormNo, 'OLD-123');
    });

    test('template rows align with header count and auto-map back', () {
      final rows = importTemplateRows(ImportKind.students);
      for (final row in rows) {
        expect(row.length, rows.first.length);
      }
      final mapping = autoDetectMapping(kStudentImportFields, rows.first);
      for (final key in [
        'name',
        'father_name',
        'class',
        'b_form_no',
        'father_cnic',
        'mother_name',
        'present_address',
        'permanent_address',
        'whatsapp_no',
        'previous_education',
        'family_no',
        'admission_fee',
        'monthly_fee',
      ]) {
        expect(mapping.containsKey(key), isTrue, reason: key);
      }
    });
  });

  group('admission PDFs (smoke, real builders)', () {
    late AppDatabase db;
    const tenant = 't1';

    ReportContext ctx(ReportParams params) => ReportContext(
          data: ReportData(db),
          branding: const ReportBranding(
            name: 'Test Madrassa',
            nameUrdu: 'ٹیسٹ مدرسہ',
            addressLine: 'ٹیسٹ پتہ، لاہور',
            phone: '03001234567',
            registrationNumber: 'REG-123',
            admissionRules: 'پہلی شرط\nدوسری شرط',
            primary: Color(0xFF0E7C5B),
            secondary: Color(0xFF14532D),
            accent: Color(0xFFF59E0B),
          ),
          urdu: UrduPdf(),
          params: params,
          definition: const ReportDefinition(
            id: 'admission_form',
            titleEn: 'Admission Form',
            titleUr: 'داخلہ فارم',
            descriptionEn: '',
            descriptionUr: '',
            category: ReportCategory.student,
          ),
        );

    int pageCount(Uint8List bytes) => RegExp(r'/Type\s*/Page([^s]|$)')
        .allMatches(latin1.decode(bytes))
        .length;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await db.customStatement(
        'INSERT INTO darjas (id, tenant_id, name, updated_at, data) '
        'VALUES (?, ?, ?, ?, ?)',
        ['d1', tenant, 'درجہ سوم', 0, '{}'],
      );
      await db.customStatement(
        'INSERT INTO classes (id, tenant_id, name, darja_id, updated_at, data) '
        'VALUES (?, ?, ?, ?, ?, ?)',
        ['c1', tenant, 'جماعت الف', 'd1', 0, '{}'],
      );
      for (final (id, name, roll) in [
        ('s1', 'احمد رضا', 'R-101'),
        ('s2', 'بلال احمد', 'R-102'),
      ]) {
        final s = _student();
        await db.customStatement(
          'INSERT INTO students (id, tenant_id, name, roll_no, class_id, '
          'updated_at, data) VALUES (?, ?, ?, ?, ?, ?, ?)',
          [
            id,
            tenant,
            name,
            roll,
            'c1',
            0,
            jsonEncode({...s.toJson(), 'name': name, 'roll_no': roll}),
          ],
        );
      }
    });

    tearDown(() => db.close());

    test('ReportData maps admission fields from the envelope', () async {
      final s = await ReportData(db).studentById(tenant, 's1');
      expect(s, isNotNull);
      expect(s!.bFormNo, '35202-1234567-1');
      expect(s.motherName, 'فاطمہ بی بی');
      expect(s.familyNo, 'F-7');
      expect(s.monthlyFee, 1500);
      expect(s.docBFormReceived, isTrue);
      expect(s.effectivePresentAddress, 'محلہ اسلام آباد، لاہور');
    });

    test('filled داخلہ فارم builds', () async {
      final bytes = await AdmissionDocuments.admissionForm(
        ctx(const ReportParams(tenantId: tenant, studentId: 's1')),
      );
      expect(bytes.length, greaterThan(2000));
    });

    test('blank داخلہ فارم builds with no student', () async {
      final bytes = await AdmissionDocuments.admissionForm(
        ctx(const ReportParams(tenantId: tenant)),
        blank: true,
      );
      expect(bytes.length, greaterThan(2000));
    });

    test('شرائط page builds (tenant rules + override)', () async {
      final saved = await AdmissionDocuments.admissionRules(
        ctx(const ReportParams(tenantId: tenant)),
      );
      expect(saved.length, greaterThan(1000));
      final preview = await AdmissionDocuments.admissionRules(
        ctx(const ReportParams(
          tenantId: tenant,
          rulesOverride: 'نئی شرط ایک\nنئی شرط دو',
        )),
      );
      expect(preview.length, greaterThan(1000));
    });

    test('Wifaq form single + whole-class batch (one page each)', () async {
      final single = await AdmissionDocuments.wifaqAdmissionForm(
        ctx(const ReportParams(
          tenantId: tenant,
          studentId: 's1',
          examTitle: 'درجہ عالیہ بنات سال دوم',
          subjectsText: 'فقہ\nاصول فقہ\nعربی ادب',
          previousRollNo: 'W-555',
        )),
      );
      expect(single.length, greaterThan(2000));

      final batch = await AdmissionDocuments.wifaqAdmissionForm(
        ctx(const ReportParams(
          tenantId: tenant,
          classId: 'c1',
          wholeClass: true,
          subjectsText: 'فقہ\nاصول فقہ',
        )),
      );
      expect(batch.length, greaterThan(single.length ~/ 2));
      expect(pageCount(batch), greaterThanOrEqualTo(2));
    });

    test('missing student yields notice PDF, never a crash', () async {
      final bytes = await AdmissionDocuments.admissionForm(
        ctx(const ReportParams(tenantId: tenant, studentId: 'nope')),
      );
      expect(bytes.length, greaterThan(500));
    });
  });
}

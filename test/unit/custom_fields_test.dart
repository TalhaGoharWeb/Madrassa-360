/// اپنے خانے — یونٹ ٹیسٹ
/// Custom fields unit tests (phase 14g): definition parsing,
/// per-type validation/coercion/display, merge semantics
/// (deactivated values retained), model round-trip, and import
/// preparation with custom columns.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/import/bulk_import.dart';
import 'package:madrasa_360/core/import/import_fields.dart';
import 'package:madrasa_360/core/import/tabular_file.dart';
import 'package:madrasa_360/data/models/custom_field.dart';
import 'package:madrasa_360/data/models/darja.dart';
import 'package:madrasa_360/data/models/staff.dart';
import 'package:madrasa_360/data/models/student.dart';

CustomFieldDefinition def(
  String id,
  CustomFieldType type, {
  bool required = false,
  List<String> options = const [],
  bool active = true,
  int sortOrder = 0,
}) =>
    CustomFieldDefinition(
      id: id,
      tenantId: 't1',
      entity: CustomFieldEntity.student,
      labelUrdu: 'خانہ $id',
      type: type,
      options: options,
      isRequired: required,
      sortOrder: sortOrder,
      isActive: active,
    );

void main() {
  group('definition parsing', () {
    test('fromJson tolerates missing/odd values', () {
      final d = CustomFieldDefinition.fromJson({
        'id': 'f1',
        'tenant_id': 't1',
        'entity': 'staff',
        'label_urdu': ' بلڈ گروپ ',
        'label_english': '  ',
        'field_type': 'select',
        'options': ['A+', ' B+ ', ''],
        'is_required': true,
        'sort_order': 3,
        'is_active': false,
      });
      expect(d.entity, CustomFieldEntity.staff);
      expect(d.labelUrdu, 'بلڈ گروپ');
      expect(d.labelEnglish, isNull);
      expect(d.type, CustomFieldType.select);
      expect(d.options, ['A+', 'B+']);
      expect(d.isRequired, isTrue);
      expect(d.sortOrder, 3);
      expect(d.isActive, isFalse);
    });

    test('unknown type/entity fall back safely', () {
      final d = CustomFieldDefinition.fromJson(const {
        'id': 'f1',
        'field_type': 'bogus',
        'entity': 'bogus',
      });
      expect(d.type, CustomFieldType.text);
      expect(d.entity, CustomFieldEntity.student);
      expect(d.isActive, isTrue);
    });

    test('activeCustomFields filters + orders', () {
      final list = activeCustomFields([
        def('b', CustomFieldType.text, sortOrder: 2),
        def('a', CustomFieldType.text, sortOrder: 1),
        def('c', CustomFieldType.text, active: false),
      ]);
      expect(list.map((d) => d.id), ['a', 'b']);
    });
  });

  group('validation', () {
    test('required absent fails, optional absent passes', () {
      expect(
        validateCustomValue(
            def('a', CustomFieldType.text, required: true), null),
        isNotNull,
      );
      expect(
        validateCustomValue(
            def('a', CustomFieldType.text, required: true), '  '),
        isNotNull,
      );
      expect(validateCustomValue(def('a', CustomFieldType.text), null), isNull);
    });

    test('number/date/select/yes_no shapes', () {
      expect(validateCustomValue(def('n', CustomFieldType.number), '12.5'),
          isNull);
      expect(validateCustomValue(def('n', CustomFieldType.number), 'abc'),
          isNotNull);
      expect(validateCustomValue(def('d', CustomFieldType.date), '2026-01-15'),
          isNull);
      expect(validateCustomValue(def('d', CustomFieldType.date), '15/01/2026'),
          isNotNull);
      final sel = def('s', CustomFieldType.select, options: ['A+', 'B+']);
      expect(validateCustomValue(sel, 'A+'), isNull);
      expect(validateCustomValue(sel, 'C+'), isNotNull);
      // yes_no false is a recorded answer, satisfies required.
      expect(
        validateCustomValue(
            def('y', CustomFieldType.yesNo, required: true), false),
        isNull,
      );
      expect(validateCustomValue(def('y', CustomFieldType.yesNo), 'ہاں'),
          isNotNull);
    });
  });

  group('coercion (form/import cells)', () {
    test('per-type normalisation', () {
      expect(
          coerceCustomValue(def('t', CustomFieldType.text), '  abc '), 'abc');
      expect(coerceCustomValue(def('t', CustomFieldType.text), ' '), isNull);
      expect(
          coerceCustomValue(def('n', CustomFieldType.number), '1,250'), 1250);
      expect(coerceCustomValue(def('d', CustomFieldType.date), '2026-02-01'),
          '2026-02-01');
      expect(
        coerceCustomValue(
            def('s', CustomFieldType.select, options: ['A+']), 'A+'),
        'A+',
      );
      expect(coerceCustomValue(def('y', CustomFieldType.yesNo), 'ہاں'), isTrue);
      expect(
          coerceCustomValue(def('y', CustomFieldType.yesNo), 'نہیں'), isFalse);
      expect(coerceCustomValue(def('y', CustomFieldType.yesNo), 'yes'), isTrue);
    });

    test('invalid present values throw Urdu FormatException', () {
      expect(
        () => coerceCustomValue(def('n', CustomFieldType.number), 'abc'),
        throwsFormatException,
      );
      expect(
        () => coerceCustomValue(
            def('s', CustomFieldType.select, options: ['A+']), 'Z+'),
        throwsFormatException,
      );
      expect(
        () => coerceCustomValue(def('y', CustomFieldType.yesNo), 'شاید'),
        throwsFormatException,
      );
    });
  });

  group('display + merge', () {
    test('display per type', () {
      expect(customValueDisplay(def('y', CustomFieldType.yesNo), true), 'ہاں');
      expect(
          customValueDisplay(def('y', CustomFieldType.yesNo), false), 'نہیں');
      expect(
          customValueDisplay(def('n', CustomFieldType.number), 1250.0), '1250');
      expect(customValueDisplay(def('t', CustomFieldType.text), null), '—');
    });

    test('merge replaces rendered, retains deactivated', () {
      final merged = mergeCustomValues(
        stored: {'a': 'old', 'gone': 'keep', 'b': 'x'},
        rendered: [
          def('a', CustomFieldType.text),
          def('b', CustomFieldType.text)
        ],
        edited: {'a': 'new', 'b': null},
      );
      expect(merged, {'a': 'new', 'gone': 'keep'});
    });

    test('decodeCustomValues tolerates non-map', () {
      expect(decodeCustomValues(null), isEmpty);
      expect(decodeCustomValues('junk'), isEmpty);
      expect(decodeCustomValues({'a': 1}), {'a': 1});
    });
  });

  group('model round-trip', () {
    test('student + staff custom_values survive toJson/fromJson', () {
      const student = Student(
        id: 's1',
        tenantId: 't1',
        rollNo: '1',
        name: 'احمد',
        fatherName: 'علی',
        darjaId: 'd1',
        darjaName: '',
        classId: 'c1',
        className: '',
        customValues: {'f1': 'A+', 'f2': true},
      );
      final back = Student.fromJson({
        'id': 's1',
        'name': 'احمد',
        'father_name': 'علی',
        ...student.toJson(),
      });
      expect(back.customValues, {'f1': 'A+', 'f2': true});

      const staff = Staff(
        id: 'st1',
        tenantId: 't1',
        name: 'استاد',
        fatherName: 'والد',
        designation: 'استاد',
        phone: '0300',
        joiningDate: '2026-01-01',
        customValues: {'f9': 42},
      );
      final staffBack = Staff.fromJson({'id': 'st1', ...staff.toJson()});
      expect(staffBack.customValues, {'f9': 42});
      expect(staff.copyWith(customValues: const {}).customValues, isEmpty);
    });
  });

  group('import preparation with custom columns', () {
    ParsedTable table(List<String> headers, List<List<String>> rows) =>
        ParsedTable(
          fileName: 'test.csv',
          headers: headers,
          rows: rows,
          rowNumbers: [for (var i = 0; i < rows.length; i++) i + 2],
        );

    final blood = CustomFieldDefinition(
      id: 'blood',
      tenantId: 't1',
      entity: CustomFieldEntity.student,
      labelUrdu: 'بلڈ گروپ',
      type: CustomFieldType.select,
      options: const ['A+', 'B+'],
      isRequired: true,
    );

    test('student row carries coerced custom value', () {
      final t = table(
        ['نام', 'والد کا نام', 'جماعت', 'بلڈ گروپ'],
        [
          ['احمد', 'علی', 'درجہ اول', 'A+'],
          ['بلال', 'حسن', 'درجہ اول', 'Z+'],
          ['خالد', 'عمر', 'درجہ اول', ''],
        ],
      );
      final mapping = {
        ...autoDetectMapping(importFieldsFor(ImportKind.students), t.headers),
        customImportKey('blood'): 3,
      };
      final prepared = prepareStudentRows(
        table: t,
        mapping: mapping,
        darjas: const [
          Darja(
            id: 'd1',
            tenantId: 't1',
            nameUrdu: 'درجہ اول',
            nameEnglish: 'First',
            level: 'dars_e_nizami',
            orderIndex: 1,
          ),
        ],
        existingRollNos: const {},
        todayIso: '2026-12-13',
        customFields: [blood],
      );
      expect(prepared[0].isReady, isTrue);
      expect(prepared[0].draft!.customValues, {'blood': 'A+'});
      expect(
          prepared[0]
              .draft!
              .toStudent(tenantId: 't1', darjaId: 'd1')
              .customValues,
          {'blood': 'A+'});
      // Invalid option + empty required = row errors, not drops.
      expect(prepared[1].isReady, isFalse);
      expect(prepared[1].error!.reasonUrdu, contains('بلڈ گروپ'));
      expect(prepared[2].isReady, isFalse);
      expect(prepared[2].error!.reasonUrdu, contains('بلڈ گروپ'));
    });

    test('unmapped custom field is skipped, rows stay ready', () {
      final t = table(
        ['نام', 'والد کا نام', 'جماعت'],
        [
          ['احمد', 'علی', 'درجہ اول'],
        ],
      );
      final prepared = prepareStudentRows(
        table: t,
        mapping:
            autoDetectMapping(importFieldsFor(ImportKind.students), t.headers),
        darjas: const [
          Darja(
            id: 'd1',
            tenantId: 't1',
            nameUrdu: 'درجہ اول',
            nameEnglish: 'First',
            level: 'dars_e_nizami',
            orderIndex: 1,
          ),
        ],
        existingRollNos: const {},
        todayIso: '2026-12-13',
        customFields: [blood],
      );
      expect(prepared.single.isReady, isTrue);
      expect(prepared.single.draft!.customValues, isEmpty);
    });

    test('staff row carries custom value; invalid fails the row', () {
      final room = CustomFieldDefinition(
        id: 'room',
        tenantId: 't1',
        entity: CustomFieldEntity.staff,
        labelUrdu: 'کمرہ نمبر',
        type: CustomFieldType.number,
      );
      final t = table(
        ['نام', 'والد کا نام', 'عہدہ', 'فون نمبر', 'تنخواہ', 'کمرہ نمبر'],
        [
          ['استاد احمد', 'علی', 'استاد', '03001112223', '30000', '12'],
          ['استاد بلال', 'حسن', 'استاد', '03001112224', '30000', 'abc'],
        ],
      );
      final mapping = {
        ...autoDetectMapping(importFieldsFor(ImportKind.staff), t.headers),
        customImportKey('room'): 5,
      };
      final prepared = prepareStaffRows(
        table: t,
        mapping: mapping,
        tenantId: 't1',
        existingKeys: const {},
        todayIso: '2026-12-13',
        customFields: [room],
      );
      expect(prepared[0].isReady, isTrue);
      expect(prepared[0].draft!.customValues, {'room': 12});
      expect(prepared[1].isReady, isFalse);
    });
  });
}

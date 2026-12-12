import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/import/import_fields.dart';
import 'package:madrasa_360/core/import/tabular_file.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/darja.dart';
import 'package:madrasa_360/data/models/staff.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/repositories/staff_repository.dart';
import 'package:madrasa_360/data/repositories/student_repository.dart';
import 'package:madrasa_360/presentation/screens/import/import_screen.dart';
import 'package:madrasa_360/providers/dashboard_data_provider.dart'
    show safeDarjaListProvider;
import 'package:madrasa_360/providers/staff_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';

/// Phase 13d: import screen flow with a fake file picker and fake
/// repositories — no real dialog, no database. The result report
/// must stay honest: imported, skipped with reasons, cancelled
/// remainder.
class _FakeStudentRepo extends Fake implements IStudentRepository {
  final saved = <Student>[];

  /// When set, saving this name blocks until the completer fires
  /// (cancel test).
  String? gateName;
  Completer<void>? gate;

  @override
  Future<List<Student>> getAllStudentsIncludingInactive(
          {required String tenantId}) async =>
      const [];

  @override
  Future<Student> upsertStudent(Student student,
      {required String tenantId}) async {
    if (student.name == gateName && gate != null) {
      await gate!.future;
    }
    if (student.name == 'نقل طالب علم') {
      throw const DuplicateStudentException();
    }
    saved.add(student);
    return student;
  }
}

class _FakeStaffRepo extends Fake implements IStaffRepository {
  final saved = <Staff>[];

  @override
  Future<List<Staff>> getStaff({required String tenantId}) async => const [];

  @override
  Future<Staff> upsertStaff(Staff staff,
      {required String tenantId, String? pendingUploadId}) async {
    saved.add(staff);
    return staff;
  }
}

const _darjas = [
  Darja(
      id: 'd1',
      tenantId: 't1',
      nameUrdu: 'درجہ سوم',
      nameEnglish: 'Class 3',
      level: 'dars_e_nizami'),
];

void main() {
  void setPhoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Widget app({
    required ImportKind kind,
    required ImportFilePicker picker,
    _FakeStudentRepo? studentRepo,
    _FakeStaffRepo? staffRepo,
    ImportTemplateSharer? sharer,
    ThemeData? theme,
  }) {
    return ProviderScope(
      overrides: [
        importFilePickerProvider.overrideWithValue(picker),
        if (sharer != null)
          importTemplateSharerProvider.overrideWithValue(sharer),
        currentTenantIdProvider.overrideWithValue('t1'),
        safeDarjaListProvider.overrideWith((ref) async => _darjas),
        studentRepositoryProvider
            .overrideWithValue(studentRepo ?? _FakeStudentRepo()),
        staffRepositoryProvider
            .overrideWithValue(staffRepo ?? _FakeStaffRepo()),
        allStaffProvider.overrideWith((ref) async => const <Staff>[]),
      ],
      child: MaterialApp(
        theme: theme ?? AppTheme.lightTheme,
        home: Scaffold(body: ImportScreen(kind: kind)),
      ),
    );
  }

  ImportFilePicker csvPicker(String name, String csv) =>
      () async => (name: name, bytes: utf8.encode(csv));

  Future<void> tapText(WidgetTester tester, String text) async {
    final finder = find.text(text);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
  }

  Future<void> tapContaining(WidgetTester tester, String text) async {
    final finder = find.textContaining(text);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
  }

  for (final (name, theme) in [
    ('light', AppTheme.lightTheme),
    ('dark', AppTheme.darkTheme),
  ]) {
    testWidgets('pick step renders at 360px in $name theme', (tester) async {
      setPhoneSize(tester);
      await tester.pumpWidget(app(
        kind: ImportKind.students,
        picker: () async => null,
        theme: theme,
      ));
      await tester.pumpAndSettle();
      expect(find.text('Excel سے طلبہ لائیں'), findsOneWidget);
      expect(find.text('فائل منتخب کریں'), findsOneWidget);
      expect(find.text('نمونہ فائل حاصل کریں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('template button shares via the seam', (tester) async {
    setPhoneSize(tester);
    ImportKind? shared;
    await tester.pumpWidget(app(
      kind: ImportKind.staff,
      picker: () async => null,
      sharer: (kind) async => shared = kind,
    ));
    await tester.pumpAndSettle();
    await tapText(tester, 'نمونہ فائل حاصل کریں');
    await tester.pumpAndSettle();
    expect(shared, ImportKind.staff);
  });

  testWidgets('malformed file shows an honest Urdu error', (tester) async {
    setPhoneSize(tester);
    await tester.pumpWidget(app(
      kind: ImportKind.students,
      picker: csvPicker('bad.csv', ''),
    ));
    await tester.pumpAndSettle();
    await tapText(tester, 'فائل منتخب کریں');
    await tester.pumpAndSettle();
    expect(find.textContaining('فائل خالی ہے'), findsOneWidget);
    expect(find.text('فائل منتخب کریں'), findsOneWidget); // still on pick step
  });

  testWidgets('student flow: mapping counts, import, honest result',
      (tester) async {
    setPhoneSize(tester);
    final repo = _FakeStudentRepo();
    await tester.pumpWidget(app(
      kind: ImportKind.students,
      studentRepo: repo,
      picker: csvPicker(
        'talaba.csv',
        'نام,والد کا نام,جماعت,فون نمبر\n'
            'احمد رضا,محمد اسلم,درجہ سوم,03001234567\n'
            'بلال احمد,عبدالرحمٰن,درجہ نہم,03219876543\n'
            'نقل طالب علم,محمد اسلم,درجہ سوم,03001111111\n',
      ),
    ));
    await tester.pumpAndSettle();
    await tapText(tester, 'فائل منتخب کریں');
    await tester.pumpAndSettle();

    // Mapping step: auto-detected, preview + counts visible.
    expect(find.textContaining('کل 3 قطاریں'), findsOneWidget);
    expect(find.textContaining('تیار قطاریں: 2'), findsOneWidget);
    expect(find.textContaining('مسئلہ والی: 1'), findsOneWidget);
    expect(find.text('احمد رضا'), findsWidgets); // preview table

    await tapContaining(tester, 'درآمد شروع کریں');
    await tester.pumpAndSettle();

    // Result: 1 imported, 2 skipped (unmatched class + duplicate).
    expect(repo.saved.map((s) => s.name), ['احمد رضا']);
    expect(find.textContaining('درآمد ہو گئے: 1'), findsOneWidget);
    expect(find.textContaining('چھوڑ دیے گئے: 2'), findsOneWidget);
    expect(find.textContaining('جماعت نہیں ملی: درجہ نہم'), findsOneWidget);
    expect(find.textContaining('پہلے سے موجود ہے'), findsOneWidget);
    expect(find.text('غلطیوں کی فہرست نقل کریں'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancel mid-import reports the unprocessed remainder',
      (tester) async {
    setPhoneSize(tester);
    final repo = _FakeStudentRepo()
      ..gateName = 'دوسرا'
      ..gate = Completer<void>();
    await tester.pumpWidget(app(
      kind: ImportKind.students,
      studentRepo: repo,
      picker: csvPicker(
        'talaba.csv',
        'نام,والد کا نام,جماعت\n'
            'پہلا,اسلم,درجہ سوم\n'
            'دوسرا,اسلم,درجہ سوم\n'
            'تیسرا,اسلم,درجہ سوم\n',
      ),
    ));
    await tester.pumpAndSettle();
    await tapText(tester, 'فائل منتخب کریں');
    await tester.pumpAndSettle();
    await tapContaining(tester, 'درآمد شروع کریں');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Importing step with cancel; second row is blocked in save.
    expect(find.text('روک دیں'), findsOneWidget);
    await tapText(tester, 'روک دیں');
    await tester.pump();
    repo.gate!.complete();
    await tester.pumpAndSettle();

    expect(repo.saved.map((s) => s.name), ['پہلا', 'دوسرا']);
    expect(find.textContaining('درآمد ہو گئے: 2'), findsOneWidget);
    expect(find.textContaining('1 قطاریں باقی رہ گئیں'), findsOneWidget);
  });

  testWidgets('staff flow: salary required, duplicate-free import',
      (tester) async {
    setPhoneSize(tester);
    final repo = _FakeStaffRepo();
    await tester.pumpWidget(app(
      kind: ImportKind.staff,
      staffRepo: repo,
      picker: csvPicker(
        'amla.csv',
        'نام,والد کا نام,عہدہ,فون نمبر,تنخواہ\n'
            'مولانا یوسف,عبداللہ,استاد حفظ,03001234567,35000\n'
            'قاری احمد,رمضان,استاد ناظرہ,03219876543,\n',
      ),
    ));
    await tester.pumpAndSettle();
    await tapText(tester, 'فائل منتخب کریں');
    await tester.pumpAndSettle();
    expect(find.textContaining('تیار قطاریں: 1'), findsOneWidget);

    await tapContaining(tester, 'درآمد شروع کریں');
    await tester.pumpAndSettle();

    expect(repo.saved.single.name, 'مولانا یوسف');
    expect(repo.saved.single.salary, 35000);
    expect(find.textContaining('درآمد ہو گئے: 1'), findsOneWidget);
    expect(find.textContaining('تنخواہ درج نہیں'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('picker failure is honest, cancel is silent', (tester) async {
    setPhoneSize(tester);
    await tester.pumpWidget(app(
      kind: ImportKind.students,
      picker: () async =>
          throw const ImportParseException('فائل منتخب نہیں ہو سکی'),
    ));
    await tester.pumpAndSettle();
    await tapText(tester, 'فائل منتخب کریں');
    await tester.pumpAndSettle();
    expect(find.textContaining('فائل منتخب نہیں ہو سکی'), findsOneWidget);
  });
}

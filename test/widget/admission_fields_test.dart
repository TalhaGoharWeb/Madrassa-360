/// Phase 14d: admission fields section widget tests
/// (360px, light + dark, grouped sections, CNIC live formatting,
/// documents checklist state).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/students/admission_fields_section.dart';

const _student = Student(
  id: 's1',
  tenantId: 't1',
  rollNo: 'R-101',
  name: 'احمد رضا',
  fatherName: 'محمد اسلم',
  darjaId: 'd1',
  darjaName: 'درجہ سوم',
  classId: 'c1',
  className: 'جماعت الف',
  bFormNo: 'OLD-123', // legacy shape — must never be blocked
  motherName: 'فاطمہ بی بی',
  docBFormReceived: true,
);

Future<void> _pump(
  WidgetTester tester, {
  required bool dark,
  required void Function(AdmissionFormValues) onChanged,
  Student? initial = _student,
}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Form(
            child: AdmissionFieldsSection(
              initial: initial,
              onChanged: onChanged,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('grouped sections render at 360px (light)', (tester) async {
    await _pump(tester, dark: false, onChanged: (_) {});
    for (final label in [
      'طالب علم',
      'ب فارم نمبر',
      'تاریخ پیدائش',
      'موجودہ پتہ',
      'مستقل پتہ',
      'والدین و سرپرست',
      'والد کا شناختی کارڈ نمبر',
      'والدہ کا نام',
      'سرپرست کا نام',
      'واٹس ایپ نمبر',
      'سابقہ تعلیم',
      'سابقہ مدرسہ/ادارہ',
      'دفتری',
      'خاندان نمبر',
      'تاریخ داخلہ',
      'داخلہ فیس (روپے)',
      'ماہانہ فیس (روپے)',
      'درکار کوائف',
      'والد کے شناختی کارڈ کی نقل',
      'ب فارم کی نقل',
      'سابقہ ادارے کا سرٹیفکیٹ',
    ]) {
      await tester.scrollUntilVisible(find.text(label).first, 160,
          scrollable: find
              .descendant(
                  of: find.byType(SingleChildScrollView),
                  matching: find.byType(Scrollable))
              .first);
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('grouped sections render at 360px (dark)', (tester) async {
    await _pump(tester, dark: true, onChanged: (_) {});
    await tester.scrollUntilVisible(find.text('درکار کوائف').first, 200,
        scrollable: find
            .descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.byType(Scrollable))
            .first);
    expect(find.text('درکار کوائف'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CNIC input formats live; checklist toggles emit values',
      (tester) async {
    AdmissionFormValues? latest;
    await _pump(tester, dark: false, onChanged: (v) => latest = v);

    final fatherCnic =
        find.widgetWithText(TextFormField, 'والد کا شناختی کارڈ نمبر');
    await tester.scrollUntilVisible(fatherCnic, 160,
        scrollable: find
            .descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.byType(Scrollable))
            .first);
    await tester.enterText(fatherCnic, '3520276543212');
    await tester.pump();
    expect(find.text('35202-7654321-2'), findsOneWidget);
    expect(latest?.fatherCnic, '35202-7654321-2');

    final docTile =
        find.widgetWithText(CheckboxListTile, 'والد کے شناختی کارڈ کی نقل');
    await tester.scrollUntilVisible(docTile, 160,
        scrollable: find
            .descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.byType(Scrollable))
            .first);
    await tester.tap(docTile);
    await tester.pump();
    expect(latest?.docFatherCnicReceived, isTrue);
    // Seeded received state survives.
    expect(latest?.docBFormReceived, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new admission (no initial) renders with today admit date',
      (tester) async {
    AdmissionFormValues? latest;
    await _pump(
      tester,
      dark: false,
      initial: null,
      onChanged: (v) => latest = v,
    );
    final mother = find.widgetWithText(TextFormField, 'والدہ کا نام');
    await tester.scrollUntilVisible(mother, 160,
        scrollable: find
            .descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.byType(Scrollable))
            .first);
    await tester.enterText(mother, 'مریم بی بی');
    await tester.pump();
    expect(latest?.motherName, 'مریم بی بی');
    expect(latest?.dateOfAdmit, isNotNull);
    expect(tester.takeException(), isNull);
  });
}

/// Wave C widget regressions: command-palette data gating (CODE-M2),
/// dirty-dialog guard sample, text-scale 2.0 stat grid, M360TextField
/// Latin/autofill/Next, long button label wrap (truncation chrome).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/shell/command_palette.dart';
import 'package:madrasa_360/presentation/shell/nav_destinations.dart';
import 'package:madrasa_360/providers/student_provider.dart';

Widget _app(Widget child, {List<Override> overrides = const []}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      theme: AppTheme.lightTheme,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: child),
      ),
    ),
  );
}

NavDestination _dest(String id) => NavDestination(
      id: id,
      labelUr: id,
      icon: Icons.circle_outlined,
      builder: (_) => const SizedBox.shrink(),
    );

const _student = Student(
  id: 's1',
  tenantId: 't1',
  rollNo: '101',
  name: 'احمد علی خان',
  fatherName: 'محمد خان',
  darjaId: 'd1',
  darjaName: 'درجہ اول',
  classId: 'c1',
  className: 'اول',
);

void main() {
  group('CODE-M2 command palette data gating', () {
    Future<void> pumpPalette(
      WidgetTester tester, {
      required List<NavDestination> visible,
    }) async {
      await tester.pumpWidget(_app(
        CommandPalette(
          visibleDestinations: visible,
          onSelectDestination: (_) {},
        ),
        overrides: [
          allStudentsProvider.overrideWith((ref) async => [_student]),
        ],
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'احمد');
      await tester.pumpAndSettle();
    }

    testWidgets('student hit hidden when student-list not visible',
        (tester) async {
      await pumpPalette(tester, visible: [_dest('dashboard')]);
      expect(find.text('احمد علی خان'), findsNothing);
    });

    testWidgets('student hit shown when student-list visible', (tester) async {
      await pumpPalette(tester,
          visible: [_dest('dashboard'), _dest('student-list')]);
      expect(find.text('احمد علی خان'), findsOneWidget);
    });
  });

  group('dirty dialog guard sample', () {
    Future<TextEditingController> openDialog(WidgetTester tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_app(Builder(
        builder: (context) => M360PrimaryButton(
          label: 'کھولیں',
          onPressed: () => showDialog<void>(
            context: context,
            builder: (dCtx) => M360GuardedForm(
              controllers: [controller],
              child: M360Dialog(
                title: 'ترمیم',
                content: M360TextField(label: 'نام', controller: controller),
                actions: [
                  M360TertiaryButton(
                    label: 'منسوخ کریں',
                    onPressed: () => Navigator.of(dCtx).maybePop(),
                  ),
                ],
              ),
            ),
          ),
        ),
      )));
      await tester.tap(find.text('کھولیں'));
      await tester.pumpAndSettle();
      return controller;
    }

    testWidgets('clean cancel closes without prompt', (tester) async {
      await openDialog(tester);
      await tester.tap(find.text('منسوخ کریں'));
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsNothing);
      expect(find.text('ترمیم'), findsNothing);
    });

    testWidgets(
        'dirty cancel asks; keep editing preserves text; '
        'discard closes', (tester) async {
      final controller = await openDialog(tester);
      await tester.enterText(find.byType(TextFormField), 'نیا نام');
      await tester.pumpAndSettle();
      await tester.tap(find.text('منسوخ کریں'));
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      await tester.tap(find.text('ترمیم جاری رکھیں'));
      await tester.pumpAndSettle();
      expect(controller.text, 'نیا نام');
      expect(find.text('ترمیم'), findsOneWidget);
      await tester.tap(find.text('منسوخ کریں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تبدیلیاں چھوڑ دیں'));
      await tester.pumpAndSettle();
      expect(find.text('ترمیم'), findsNothing);
    });
  });

  testWidgets('stat grid at 360px text scale 2.0 does not overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2.0)),
          child: child!,
        ),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: M360StatGrid(
                children: const [
                  M360StatCard(
                    value: '1,234',
                    label: 'کل طلبہ کی تعداد',
                    icon: Icons.people_outline,
                    valueColor: AppColors.primary,
                  ),
                  M360StatCard(
                    value: '٪87',
                    label: 'آج کی حاضری',
                    icon: Icons.fact_check_outlined,
                    valueColor: AppColors.present,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('کل طلبہ کی تعداد'), findsOneWidget);
  });

  testWidgets('long button label wraps instead of ellipsising', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(
      SizedBox(
        width: 159,
        child: M360PrimaryButton(
          label: 'ادائیگی کی تصدیق کریں اور رسید جاری کریں',
          fullWidth: true,
          onPressed: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final text = tester
        .widget<Text>(find.text('ادائیگی کی تصدیق کریں اور رسید جاری کریں'));
    expect(text.overflow, isNot(TextOverflow.ellipsis));
    expect(text.maxLines, 2);
  });

  group('M360TextField Latin/autofill/Next', () {
    testWidgets('email field is LTR with autofill + next action',
        (tester) async {
      await tester.pumpWidget(_app(const M360TextField(
        label: 'ای میل',
        keyboardType: TextInputType.emailAddress,
      )));
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.textDirection, TextDirection.ltr);
      expect(field.textAlign, TextAlign.left);
      expect(field.autofillHints, contains(AutofillHints.email));
      expect(field.textInputAction, TextInputAction.next);
    });

    testWidgets('Urdu field stays RTL', (tester) async {
      await tester.pumpWidget(_app(const M360TextField(label: 'نام')));
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.textDirection, TextDirection.rtl);
      expect(field.textAlign, TextAlign.right);
    });
  });
}

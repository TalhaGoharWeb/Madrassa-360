/// Phase 14c/14d: documents hub widget tests (360px, light + dark,
/// button labels never ellipsise — owner screenshot defect).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/certificates/certificates_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';

Future<void> _pump(
  WidgetTester tester, {
  required bool dark,
  Set<String> permissions = const {AppPermissions.issueCertificates},
}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(overrides: [
    currentTenantIdProvider.overrideWithValue('t1'),
    userPermissionsProvider.overrideWithValue(permissions),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: const Scaffold(body: CertificatesScreen()),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

/// Drags the hub ListView until [label] is built, then reveals it.
/// (scrollUntilVisible cannot be used: some labels exist twice —
/// card + field — and lazy children do not exist before scrolling.)
Future<void> _scrollTo(WidgetTester tester, String label,
    {double delta = -400}) async {
  // NestedScrollView (scrolling header) coordinates the inner list
  // only through gestures — jumpTo on the inner position is reset
  // by the outer scrollable, so drag like a user.
  for (var i = 0; i < 25 && find.text(label).evaluate().isEmpty; i++) {
    // Drag from the screen edge: the tall sharait text field
    // swallows centre drags.
    await tester.dragFrom(
        const Offset(8, 400), Offset(0, delta < 0 ? -600 : 600));
    await tester.pumpAndSettle();
  }
  // No ensureVisible: in the NestedScrollView it scrolls the outer
  // header and the inner lazy list disposes the label again.
  await tester.pump();
}

void main() {
  testWidgets('documents hub shows all nine document types (light)',
      (tester) async {
    await _pump(tester, dark: false);
    for (final label in [
      'داخلہ فارم',
      'خالی داخلہ فارم',
      'شرائط داخلہ و ہدایات',
      'وفاق امتحانی داخلہ فارم',
      'کردار سرٹیفکیٹ',
      'منتقلی سرٹیفکیٹ',
      'شناختی کارڈ',
      'داخلہ کارڈ',
      'میرٹ لسٹ',
    ]) {
      await _scrollTo(tester, label);
      expect(find.text(label), findsWidgets, reason: label);
    }
    // Conduct chips appear for the character certificate.
    await _scrollTo(tester, 'کردار سرٹیفکیٹ', delta: 400);
    await tester.tap(find.text('کردار سرٹیفکیٹ').first);
    await tester.pump();
    await _scrollTo(tester, 'تسلی بخش');
    expect(find.text('ممتاز'), findsOneWidget);
    expect(find.text('اچھا'), findsOneWidget);
  });

  testWidgets('blank form and sharait need no student; editor is gated',
      (tester) async {
    await _pump(tester, dark: false);
    // Blank admission form: no student picker.
    await tester.tap(find.text('خالی داخلہ فارم').first);
    await tester.pump();
    expect(find.text('نام یا رول نمبر سے تلاش کریں...'), findsNothing);
    // Sharait: editor visible but read-only without settings.update.
    await _scrollTo(tester, 'شرائط داخلہ و ہدایات');
    await tester.tap(find.text('شرائط داخلہ و ہدایات').first);
    await tester.pump();
    await _scrollTo(tester, 'شرائط کا متن');
    expect(find.text('شرائط کا متن'), findsOneWidget);
    await _scrollTo(tester,
        'شرائط تبدیل کرنے کی اجازت صرف منتظم کو ہے۔ پیش نظارہ اور پرنٹ سب کے لیے ہے۔');
    expect(find.textContaining('صرف منتظم'), findsOneWidget);
    expect(find.text('شرائط محفوظ کریں'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sharait editor save/reset labels fit at 360px for admin',
      (tester) async {
    await _pump(
      tester,
      dark: true,
      permissions: const {
        AppPermissions.issueCertificates,
        AppPermissions.manageSettings,
      },
    );
    await _scrollTo(tester, 'شرائط داخلہ و ہدایات');
    await tester.tap(find.text('شرائط داخلہ و ہدایات').first);
    await tester.pump();
    await _scrollTo(tester, 'شرائط محفوظ کریں');
    for (final label in ['شرائط محفوظ کریں', 'اصل شرائط بحال کریں']) {
      final finder = find.text(label);
      expect(finder, findsOneWidget, reason: label);
      final textSize = tester.getSize(finder);
      final buttonSize = tester.getSize(
        find.ancestor(of: finder, matching: find.byType(Expanded)).first,
      );
      expect(textSize.width, lessThan(buttonSize.width - 40),
          reason: '$label must not ellipsise');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('wifaq form offers whole-class and subject options',
      (tester) async {
    await _pump(tester, dark: false);
    await _scrollTo(tester, 'وفاق امتحانی داخلہ فارم');
    await tester.tap(find.text('وفاق امتحانی داخلہ فارم').first);
    await tester.pump();
    await _scrollTo(tester, 'پوری جماعت');
    expect(find.text('ایک طالب علم'), findsOneWidget);
    expect(find.text('پوری جماعت'), findsOneWidget);
    await _scrollTo(tester, 'مضامین (اختیاری)');
    expect(find.text('مضامین (اختیاری)'), findsOneWidget);
    await _scrollTo(tester, 'سابقہ سال کا رول نمبر (اختیاری)');
    expect(find.text('سابقہ سال کا رول نمبر (اختیاری)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('action button labels fit without ellipsis at 360px',
      (tester) async {
    await _pump(tester, dark: false);
    for (var i = 0; i < 6 && find.text('پرنٹ').evaluate().isEmpty; i++) {
      await tester.drag(
          find
              .descendant(
                  of: find.byType(ListView), matching: find.byType(Scrollable))
              .first,
          const Offset(0, -500));
      await tester.pump();
    }
    for (final label in ['پرنٹ', 'شیئر', 'محفوظ']) {
      final finder = find.text(label);
      expect(finder, findsOneWidget, reason: label);
      // The label's rendered width must fit inside its button with
      // room for the icon — ellipsised labels measure at the cap.
      final textSize = tester.getSize(finder);
      final buttonSize = tester.getSize(
        find.ancestor(of: finder, matching: find.byType(Expanded)).first,
      );
      expect(textSize.width, lessThan(buttonSize.width - 40),
          reason: '$label must not ellipsise');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('documents hub pumps in dark mode', (tester) async {
    await _pump(tester, dark: true);
    expect(find.text('اسناد و دستاویزات'), findsOneWidget);
    for (var i = 0; i < 6 && find.text('پرنٹ').evaluate().isEmpty; i++) {
      await tester.drag(
          find
              .descendant(
                  of: find.byType(ListView), matching: find.byType(Scrollable))
              .first,
          const Offset(0, -500));
      await tester.pump();
    }
    expect(find.text('پرنٹ'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

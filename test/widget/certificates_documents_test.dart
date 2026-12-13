/// Phase 14c: documents hub widget tests (360px, light + dark,
/// button labels never ellipsise — owner screenshot defect).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/certificates/certificates_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';

Future<void> _pump(WidgetTester tester, {required bool dark}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(overrides: [
    currentTenantIdProvider.overrideWithValue('t1'),
    userPermissionsProvider
        .overrideWithValue({AppPermissions.issueCertificates}),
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

void main() {
  testWidgets('documents hub shows all five document types (light)',
      (tester) async {
    await _pump(tester, dark: false);
    for (final label in [
      'کردار سرٹیفکیٹ',
      'منتقلی سرٹیفکیٹ',
      'شناختی کارڈ',
      'داخلہ کارڈ',
      'میرٹ لسٹ',
    ]) {
      await tester.scrollUntilVisible(find.text(label), 120);
      expect(find.text(label), findsWidgets, reason: label);
    }
    // Conduct chips for the default character certificate.
    await tester.scrollUntilVisible(find.text('تسلی بخش'), 200);
    expect(find.text('ممتاز'), findsOneWidget);
    expect(find.text('اچھا'), findsOneWidget);
  });

  testWidgets('action button labels fit without ellipsis at 360px',
      (tester) async {
    await _pump(tester, dark: false);
    for (var i = 0; i < 6 && find.text('پرنٹ').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -500));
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
      await tester.drag(find.byType(ListView).first, const Offset(0, -500));
      await tester.pump();
    }
    expect(find.text('پرنٹ'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

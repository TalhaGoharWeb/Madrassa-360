import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/utils/whatsapp.dart';
import 'package:madrasa_360/presentation/screens/whatsapp/whatsapp_queue_screen.dart';

/// Phase 13b: WhatsApp send queue. The launcher is faked through
/// [whatsAppLauncherProvider]; no real URL is ever opened. Wording
/// stays honest — «کھولا گیا» after opening, «بھیج دیا» only when the
/// user marks it.
void main() {
  const recipients = [
    WhatsAppRecipient(
      studentName: 'احمد رضا',
      phone: '03001234567',
      subtitle: 'رول نمبر D-2026-001',
      message: 'السلام علیکم، احمد رضا آج حاضر نہیں ہوئے۔',
    ),
    WhatsAppRecipient(
      studentName: 'بلال احمد',
      phone: null,
      message: 'السلام علیکم',
    ),
    WhatsAppRecipient(
      studentName: 'زید اکرم',
      phone: '123',
      message: 'السلام علیکم',
    ),
  ];

  Widget app(
    ThemeData theme, {
    required WhatsAppLauncher launcher,
    List<WhatsAppRecipient> rows = recipients,
  }) {
    return ProviderScope(
      overrides: [whatsAppLauncherProvider.overrideWithValue(launcher)],
      child: MaterialApp(
        theme: theme,
        home: Scaffold(
          body: WhatsAppQueueScreen(
            title: 'غیر حاضر والدین کو پیغام',
            recipients: rows,
          ),
        ),
      ),
    );
  }

  void setPhoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  for (final (name, theme) in [
    ('light', AppTheme.lightTheme),
    ('dark', AppTheme.darkTheme),
  ]) {
    testWidgets('queue renders at 360px in $name theme', (tester) async {
      setPhoneSize(tester);
      await tester.pumpWidget(app(theme, launcher: (_) async => true));
      await tester.pumpAndSettle();

      expect(find.text('احمد رضا'), findsOneWidget);
      expect(find.textContaining('+923001234567'), findsOneWidget);
      // Two rows without a usable number: honest state, no button.
      expect(find.textContaining('نمبر درج نہیں'), findsWidgets);
      expect(find.text('WhatsApp کھولیں'), findsOneWidget);
      expect(find.textContaining('بھیج دیا: 0 از 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('open marks «کھولا گیا», user marks «بھیج دیا»', (tester) async {
    setPhoneSize(tester);
    Uri? opened;
    await tester.pumpWidget(app(
      AppTheme.lightTheme,
      launcher: (uri) async {
        opened = uri;
        return true;
      },
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('WhatsApp کھولیں'));
    await tester.pumpAndSettle();

    expect(opened, isNotNull);
    expect(opened!.host, 'wa.me');
    expect(opened!.path, '/923001234567');
    expect(opened!.queryParameters['text'], contains('احمد رضا'));
    // Honest state: opened, not yet sent.
    expect(find.textContaining('کھولا گیا'), findsOneWidget);
    expect(find.text('دوبارہ کھولیں'), findsOneWidget);
    expect(find.textContaining('بھیج دیا: 0 از 1'), findsOneWidget);

    await tester.tap(find.text('بھیج دیا'));
    await tester.pumpAndSettle();
    expect(find.textContaining('بھیج دیا: 1 از 1'), findsOneWidget);
  });

  testWidgets('launcher failure shows honest error, no state change',
      (tester) async {
    setPhoneSize(tester);
    await tester.pumpWidget(app(
      AppTheme.lightTheme,
      launcher: (_) async => false,
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('WhatsApp کھولیں'));
    await tester.pumpAndSettle();

    expect(find.text('WhatsApp نہیں کھل سکا'), findsOneWidget);
    expect(find.textContaining('کھولا گیا'), findsNothing);
    expect(find.text('WhatsApp کھولیں'), findsOneWidget);
  });

  testWidgets('empty queue shows honest empty state', (tester) async {
    setPhoneSize(tester);
    await tester.pumpWidget(app(
      AppTheme.lightTheme,
      launcher: (_) async => true,
      rows: const [],
    ));
    await tester.pumpAndSettle();
    expect(find.text('کوئی والد نہیں'), findsOneWidget);
  });
}

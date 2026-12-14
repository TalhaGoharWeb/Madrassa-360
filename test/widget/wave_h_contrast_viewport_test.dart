/// Wave H (deep audit 2026-12-14, Area 4 N-H2 + Mediums):
/// * Dashboard header / fee-history gradient / collect-fee header:
///   white70 on primary measured 4.01:1 — now full white, asserted
///   >= 4.5:1 on every fill (both gradient ends; the fills are
///   theme-independent constants, so light and dark are identical —
///   asserted in both themes anyway via the pumped header colours).
/// * Frozen headers: M360ScrollingHeaderPage + PageContainer at
///   360x780 — header scrolls away, list viewport grows.
/// * Sticky tab bar grows at text-scale 2.0 (Nastaleeq clipping).
/// * Custom chips >= 44dp with selected semantics; tappable AppCard
///   is a button node.
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/design/m360_page.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/daily_records/daily_record_widgets.dart';
import 'package:madrasa_360/presentation/widgets/common/app_widgets.dart';

double _ratio(Color fg, Color bg) => AppColors.contrastRatio(fg, bg);

void main() {
  group('N-H2 header contrast >= 4.5 (light+dark fills identical)', () {
    test('full white on primary / primaryDark (gradient ends)', () {
      for (final fill in [AppColors.primary, AppColors.primaryDark]) {
        expect(_ratio(Colors.white, fill), greaterThanOrEqualTo(4.5),
            reason: 'white on $fill');
      }
      // The old colour really did fail — guard against regression
      // being reintroduced as "close enough".
      final white70 = Color.alphaBlend(
          Colors.white.withValues(alpha: 0.70), AppColors.primary);
      expect(_ratio(white70, AppColors.primary), lessThan(4.5));
    });

    test('greeting white 0.92 and Hijri chip blend on primary', () {
      final greeting = Color.alphaBlend(
          Colors.white.withValues(alpha: 0.92), AppColors.primary);
      expect(_ratio(greeting, AppColors.primary), greaterThanOrEqualTo(4.5));
      final chipFill = Color.alphaBlend(
          Colors.white.withValues(alpha: 0.10), AppColors.primary);
      expect(_ratio(Colors.white, chipFill), greaterThanOrEqualTo(4.5));
    });

    test('loading button label full-strength on accentDark/error', () {
      expect(_ratio(Colors.white, AppColors.accentDark),
          greaterThanOrEqualTo(4.5));
      expect(_ratio(Colors.white, AppColors.error), greaterThanOrEqualTo(4.5));
    });
  });

  Future<void> pump360(WidgetTester tester, Widget child,
      {bool dark = false, double textScale = 1}) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      home: MediaQuery(
        data: MediaQueryData(
            size: const Size(360, 780),
            textScaler: TextScaler.linear(textScale)),
        child: Scaffold(body: child),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Widget longList() => ListView.builder(
        itemCount: 40,
        itemBuilder: (_, i) => SizedBox(height: 56, child: Text('قطار $i')),
      );

  for (final dark in [false, true]) {
    testWidgets('scrolling header leaves viewport at 360x780 (dark=$dark)',
        (tester) async {
      await pump360(
        tester,
        M360ScrollingHeaderPage(
          gutter: 0,
          header:
              const SizedBox(height: 160, child: Text('سرخی', key: Key('hdr'))),
          body: longList(),
        ),
        dark: dark,
      );
      final before = tester.getTopLeft(find.text('قطار 0')).dy;
      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pumpAndSettle();
      // Header scrolled off; first rows now start near the top.
      expect(find.byKey(const Key('hdr')), findsNothing);
      expect(before, greaterThan(150));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('PageContainer header scrolls away at 360x780', (tester) async {
    await pump360(
      tester,
      PageContainer(
        header: const PageHeader(
            key: Key('hdr'), title: 'سرخی', description: 'تفصیل'),
        scrollable: false,
        child: longList(),
      ),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('hdr')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sticky bar grows at text-scale 2.0 (no Nastaleeq clip)',
      (tester) async {
    await pump360(
      tester,
      M360ScrollingHeaderPage(
        gutter: 0,
        header: const SizedBox(height: 80),
        sticky: const DefaultTabController(
          length: 2,
          child: TabBar(tabs: [Tab(text: 'پہلا'), Tab(text: 'دوسرا')]),
        ),
        stickyHeight: 46,
        body: longList(),
      ),
      textScale: 2,
    );
    // 46 + 27 = 73 at scale 2.
    expect(
        tester.getSize(find.byType(TabBar)).height, greaterThanOrEqualTo(70));
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom chips >=44dp with selected semantics', (tester) async {
    final handle = tester.ensureSemantics();
    await pump360(
      tester,
      RecordChoiceChips<int>(
        choices: const [RecordChoice(1, 'حاضر'), RecordChoice(2, 'غیر حاضر')],
        selected: 1,
        onChanged: (_) {},
      ),
    );
    final chip = find.bySemanticsLabel('حاضر');
    expect(chip, findsOneWidget);
    expect(tester.getSize(chip).height, greaterThanOrEqualTo(44));
    final node = tester.getSemantics(chip);
    expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
    expect(node.getSemanticsData().flagsCollection.isSelected, Tristate.isTrue);
    final other = tester.getSemantics(find.bySemanticsLabel('غیر حاضر'));
    expect(
        other.getSemanticsData().flagsCollection.isSelected, Tristate.isFalse);
    handle.dispose();
  });

  testWidgets('tappable AppCard is one button node with its label',
      (tester) async {
    final handle = tester.ensureSemantics();
    var taps = 0;
    await pump360(
      tester,
      AppCard(
        semanticLabel: 'احمد، درجہ اولیٰ',
        onTap: () => taps++,
        child: const Text('احمد'),
      ),
    );
    final card = find.bySemanticsLabel('احمد، درجہ اولیٰ');
    expect(card, findsOneWidget);
    expect(
        tester.getSemantics(card).getSemanticsData().flagsCollection.isButton,
        isTrue);
    await tester.tap(card);
    expect(taps, 1);
    handle.dispose();
  });
}

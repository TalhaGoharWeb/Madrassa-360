// Sync conflicts tab colours (owner screenshot 13 Dec, Phase 14a).
//
// The «سنک تنازعات» screen's TabBar sits in the brand-green AppBar,
// but the theme TabBar colours are primary-on-surface — dark green
// on green, barely readable. The screen now pins on-primary colours
// (white / white70 / white indicator). Sweep verdict for the other
// TabBars in lib/: library, reports hub, results, student profile
// and parent portal all sit on the scaffold surface, where the
// theme colours are correct — conflict review was the only
// coloured-header TabBar.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/sync/conflict_review_screen.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';

void main() {
  testWidgets('tab labels contrast with the green header', (tester) async {
    final container = ProviderContainer(overrides: [
      syncConflictsProvider.overrideWith((ref) => Stream.value(const [])),
      syncDeadLettersProvider.overrideWith((ref) => Stream.value(const [])),
    ]);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const ConflictReviewScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تنازعات'), findsOneWidget);
    expect(find.text('ناکام بھیج'), findsOneWidget);

    final tabBar = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabBar.labelColor, Colors.white);
    expect(tabBar.unselectedLabelColor, Colors.white70);
    expect(tabBar.indicatorColor, Colors.white);
    expect(tabBar.labelStyle?.color, Colors.white);
    expect(tabBar.unselectedLabelStyle?.color, Colors.white70);

    // The header behind the tabs really is the brand green the
    // white labels must contrast with.
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(
      appBar.backgroundColor ?? AppTheme.lightTheme.appBarTheme.backgroundColor,
      AppColors.primary,
    );
  });
}

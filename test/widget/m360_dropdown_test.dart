import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';

/// Phase 13a phone defect: the class-picker menu rendered white text on
/// a white sheet in light mode. AppTypography styles are colour-null by
/// design; on a page the ambient DefaultTextStyle supplies the colour,
/// but the dropdown menu is a separate route whose Material replaces
/// the ambient style with the field's style — so a colour-null field
/// style left menu text colourless (rendered white). M360Dropdown now
/// pins colorScheme.onSurface explicitly; these tests keep it pinned.
void main() {
  Widget app(ThemeData theme, {bool enabled = true}) {
    return MaterialApp(
      theme: theme,
      home: Scaffold(
        body: M360Dropdown<String>(
          label: 'جماعت منتخب کریں',
          value: 'a',
          enabled: enabled,
          items: const [
            M360DropdownItem(value: 'a', label: 'جماعت الف'),
            M360DropdownItem(value: 'b', label: 'جماعت ب'),
          ],
          onChanged: (_) {},
        ),
      ),
    );
  }

  /// Effective colour a [Text] renders with: ambient merged under its
  /// own style, exactly as the framework resolves it.
  Color? effectiveColor(Element element) {
    final text = element.widget as Text;
    return DefaultTextStyle.of(element).style.merge(text.style).color;
  }

  for (final (name, theme) in [
    ('light', AppTheme.lightTheme),
    ('dark', AppTheme.darkTheme),
  ]) {
    testWidgets('menu item text is onSurface in $name theme', (tester) async {
      await tester.pumpWidget(app(theme));
      await tester.tap(find.byType(M360Dropdown<String>));
      await tester.pumpAndSettle();

      // 'جماعت ب' exists only inside the open menu route.
      final menuItem = find.text('جماعت ب');
      expect(menuItem, findsOneWidget);
      expect(
        effectiveColor(menuItem.evaluate().single),
        theme.colorScheme.onSurface,
      );

      // The selected item appears in both field and menu; neither copy
      // may be colourless.
      for (final e in find.text('جماعت الف').evaluate()) {
        expect(effectiveColor(e), isNotNull);
      }
    });

    testWidgets('closed field value is onSurface in $name theme',
        (tester) async {
      await tester.pumpWidget(app(theme));
      final value = find.text('جماعت الف');
      expect(value, findsOneWidget);
      expect(
        effectiveColor(value.evaluate().single),
        theme.colorScheme.onSurface,
      );
    });
  }

  testWidgets('disabled field value uses the theme disabled colour',
      (tester) async {
    final theme = AppTheme.lightTheme;
    await tester.pumpWidget(app(theme, enabled: false));
    final value = find.text('جماعت الف');
    expect(value, findsOneWidget);
    expect(effectiveColor(value.evaluate().single), theme.disabledColor);
  });
}

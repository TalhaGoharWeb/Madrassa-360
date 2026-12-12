/// مدرسہ 360 — موبائل نچلی نیویگیشن (Bottom Navigation)
///
/// Mobile bottom navigation bar (< 600px): 4 primary destinations +
/// "مزید" which opens the full drawer containing the whole [AppNavRail].
///
/// Primary destinations (from [kMobilePrimaryIds] in nav_destinations.dart):
/// ڈیش بورڈ، طلبہ، حاضری، فیس — the four most common daily workflows.
/// Each is permission-filtered; when a primary destination is invisible
/// to the current user the bar falls back to the next visible one.
/// The "مزید" tab is always last and always visible.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/design/design_tokens.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/providers/auth_provider.dart';

import 'nav_destinations.dart';

/// Id of the pseudo-tab that opens the full drawer.
const String kMoreTabId = 'more';

/// Computes the mobile bottom-nav tabs for the current user:
/// the permission-visible primaries from [kMobilePrimaryIds].
List<NavDestination> mobilePrimaryTabs(
    Set<String> permissions, List<String> roleKeys) {
  final tabs = <NavDestination>[];
  for (final id in kMobilePrimaryIds) {
    final d = findDestination(id);
    if (d != null && d.isVisible(permissions, roleKeys)) {
      tabs.add(d);
    }
  }
  return tabs;
}

/// Short labels for the bottom bar only (nav_destinations keeps the
/// full labels for the rail, palette and app bar). At 360px each tab
/// gets ~72dp; the full labels truncate to fragments ("طلبہ کی فہرست"
/// → "طلبہ کی فہ…", "حاضری لگائیں" and "طلبہ کی فیس" also exceed 72dp
/// at 15sp). Short Urdu words fit whole.
const Map<String, String> _shortNavLabels = {
  'student-list': 'طلبہ',
  'attendance': 'حاضری',
  'student_fees': 'فیس',
};

/// Bottom navigation bar with 4–5 items: primaries + "مزید".
///
/// This is a pure view: [AppShell] owns [selectedId] and [onSelect];
/// [onMore] opens the drawer's full navigation.
class MobileNavBar extends ConsumerWidget {
  const MobileNavBar({
    super.key,
    required this.selectedId,
    required this.onSelect,
    required this.onMore,
  });

  final String selectedId;
  final ValueChanged<String> onSelect;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(userPermissionsProvider);
    final roleKeys = ref.watch(activeRoleKeysProvider);
    final tabs = mobilePrimaryTabs(permissions, roleKeys);

    // If the current selection isn't among the visible tabs (e.g. the user
    // is on a drawer-only screen), the "more" tab renders active instead —
    // the bar never shows a wrong active state.
    final selectedIsPrimary = tabs.any((t) => t.id == selectedId);

    // Phase 10: the selected colour was hardcoded primaryDark —
    // 1.42:1 on the dark bar, dimmer than the unselected items (the
    // user's screenshot). Light keeps primaryDark; dark resolves to
    // primaryLight, clearly brighter than unselected.
    final selectedColor = context.fg(AppColors.primaryDark);
    return BottomNavigationBar(
      type: BottomNavigationBarType.fixed,
      currentIndex: selectedIsPrimary
          ? tabs.indexWhere((t) => t.id == selectedId)
          : tabs.length, // "مزید" index
      onTap: (i) {
        if (i < tabs.length) {
          onSelect(tabs[i].id);
        } else {
          onMore();
        }
      },
      selectedItemColor: selectedColor,
      // Phase 10: unselected must sit BELOW the selected item in
      // emphasis (darkTextSecondary measured brighter than the
      // selected primaryLight). Light keeps textSecondary.
      unselectedItemColor: Theme.of(context).brightness == Brightness.dark
          ? AppColors.darkNavUnselected
          : Theme.of(context).colorScheme.onSurfaceVariant,
      // Nav labels render in Nastaleeq (binding rule, user 2026-12-11:
      // ALL text in Nastaleeq; the theme's bottomNavigationBarTheme
      // says the same). navLabel sits
      // exactly on the 15sp Nastaleeq floor with centred single-line
      // metrics (phase 11) — the old Naskh override contradicted the
      // theme and read as "the Urdu font didn't load" next to Nastaleeq
      // everywhere else. The style's 15sp wins over the bar's 12/14sp
      // defaults (SDK: labelStyle.fontSize takes precedence).
      selectedLabelStyle: AppTypography.navLabel.copyWith(color: selectedColor),
      unselectedLabelStyle: AppTypography.navLabel,
      items: [
        for (final t in tabs)
          BottomNavigationBarItem(
            icon: Icon(t.icon),
            activeIcon: Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: M360Spacing.md, vertical: M360Spacing.xxs),
              decoration: BoxDecoration(
                color: context.fg(AppColors.primary.withValues(alpha: 0.12)),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(t.icon, color: selectedColor),
            ),
            label: _shortNavLabels[t.id] ?? t.labelUr,
          ),
        const BottomNavigationBarItem(
          icon: Icon(Icons.menu),
          label: 'مزید',
        ),
      ],
    );
  }
}

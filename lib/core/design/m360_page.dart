import 'package:flutter/material.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'design_tokens.dart';
import 'responsive.dart';

/// مدرسہ 360 — پیج کنٹینر اور پیج ہیڈر
/// The ONLY page chrome content screens may use inside [AppShell].
///
/// Pages must NOT build their own Scaffold/AppBar — the shell owns
/// navigation, the global header, and the page background. A page is:
///
/// ```dart
/// PageContainer(
///   header: PageHeader(
///     breadcrumb: 'طلبہ',
///     title: 'طلبہ کی فہرست',
///     description: '...',
///     actions: [M360PrimaryButton(label: '+ نیا طالب علم', ...)],
///   ),
///   child: ...,
/// )
/// ```

/// Page title block: breadcrumb, title, description, actions.
class PageHeader extends StatelessWidget {
  /// Creates a page header.
  const PageHeader({
    super.key,
    required this.title,
    this.description,
    this.breadcrumb,
    this.actions = const [],
  });

  /// Urdu page title (Nastaleeq), e.g. «طلبہ کی فہرست».
  final String title;

  /// Optional one-line Nastaleeq description under the title.
  final String? description;

  /// Optional breadcrumb label, e.g. «طلبہ».
  final String? breadcrumb;

  /// Action buttons at the inline-end (e.g. the primary CTA).
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final textColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (breadcrumb != null)
          Text(
            breadcrumb!,
            textDirection: TextDirection.rtl,
            style: AppTypography.labelSmall.copyWith(
              color: context.fg(AppColors.primary),
            ),
          ),
        Text(
          title,
          textDirection: TextDirection.rtl,
          style: AppTypography.titleLarge,
        ),
        if (description != null) ...[
          const SizedBox(height: M360Spacing.xxs),
          Text(
            description!,
            textDirection: TextDirection.rtl,
            style: AppTypography.bodySmall,
          ),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(
        top: M360Spacing.md,
        bottom: M360Spacing.sm,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Phase 11: on phone widths the old Row split the remaining
          // space 50/50 between the text column and the actions
          // (Expanded vs Flexible), squeezing the description into a
          // half-width column — «بقایاجات» broke across lines as
          // «بقایا / جات» and long action labels collapsed. Stack:
          // text full width, actions wrap below it. Wide layouts keep
          // the side-by-side row exactly as before.
          if (actions.isNotEmpty &&
              constraints.maxWidth < M360Breakpoint.mobile) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                textColumn,
                const SizedBox(height: M360Spacing.sm),
                Wrap(
                  spacing: M360Spacing.xs,
                  runSpacing: M360Spacing.xs,
                  children: actions,
                ),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: textColumn),
              if (actions.isNotEmpty) ...[
                const SizedBox(width: M360Spacing.sm),
                // Flexible: at narrow widths the actions wrap onto
                // multiple lines instead of forcing the title column
                // to zero width (a bare Wrap in a Row measures with
                // unbounded width and never wraps, which overflowed
                // 8px at 360px).
                Flexible(
                  child: Wrap(
                    spacing: M360Spacing.xs,
                    runSpacing: M360Spacing.xs,
                    alignment: WrapAlignment.end,
                    children: actions,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Page body wrapper: centers content at the breakpoint max width and
/// owns the single page scroll. Never add another Scaffold inside.
class PageContainer extends StatelessWidget {
  /// Creates a page container.
  const PageContainer({
    super.key,
    required this.header,
    required this.child,
    this.scrollable = true,
    this.maxWidth,
    this.onRefresh,
  });

  /// The page's [PageHeader].
  final PageHeader header;

  /// Page content.
  final Widget child;

  /// Whether the content scrolls as one page; set false when the child
  /// manages its own scroll (e.g. a full-height table).
  final bool scrollable;

  /// Max content width override; defaults to the desktop layout max.
  final double? maxWidth;

  /// Pull-to-refresh handler (phase 5). When provided, the scrollable
  /// content is wrapped in a [RefreshIndicator] so the user can drag
  /// down to reload from the server; screens that are not scrollable
  /// (or have no server reload) leave this null.
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    // Wave H (UI-H1 residual): the header scrolls away with the
    // content instead of staying pinned above the list. The old
    // Column pinned PageHeader inside the shell chrome, leaving a
    // fraction of a 360x780 phone for the actual rows on every
    // PageContainer screen (students, fees, staff, backup, darja,
    // master-admin lists/plans/users/dashboard).
    final Widget body;
    if (scrollable) {
      // One scroll for header + content.
      final scrollView = SingleChildScrollView(
        physics:
            onRefresh != null ? const AlwaysScrollableScrollPhysics() : null,
        padding: const EdgeInsets.only(bottom: M360Spacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [header, child],
        ),
      );
      body = onRefresh == null
          ? scrollView
          : RefreshIndicator(onRefresh: onRefresh!, child: scrollView);
    } else {
      // Child manages its own scroll (list/table): NestedScrollView
      // collapses the header sliver as the inner list scrolls, so
      // the list viewport grows to the full height.
      final nested = NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverToBoxAdapter(child: header),
        ],
        body: child,
      );
      body = onRefresh == null
          ? nested
          : RefreshIndicator(onRefresh: onRefresh!, child: nested);
    }
    return M360ConstrainedWidth(maxWidth: maxWidth, child: body);
  }
}

/// Page whose [header] scrolls away with the content while one
/// essential bar ([sticky] — a TabBar, a section-chip row) stays
/// pinned, and [body] (usually a TabBarView or a list) gets every
/// remaining pixel (deep audit 2026-12-13, UI-H1).
///
/// The old pattern pinned PageHeader + search + TabBar above the
/// list inside the shell's own header/bottom-nav, leaving ~280dp of
/// a 360×780 phone for the actual list on library/finance/results/
/// reports. Attendance/staff/students were fixed earlier by letting
/// controls scroll with content; this is that pattern as a shared
/// component: header (and any search field folded into it) scrolls
/// off, only [sticky] remains, so the body viewport grows to the
/// full height minus the sticky bar as soon as the user scrolls.
/// Scale-aware TabBar height (sweep W3 D3): [base] is the scale-1.0
/// height (46dp text-only, 72dp icon+text); a Nastaleeq label line
/// is ~27dp (16sp x 1.7) at scale 1 and 54dp at scale 2, so a fixed
/// 46dp bar clipped its labels at scale 2.0. Grow by one label line
/// per unit of extra scale: 46 + (scale - 1) * 27 for text tabs.
double m360TabBarHeight(BuildContext context,
    {double base = kTextTabBarHeight}) {
  final scale = MediaQuery.textScalerOf(context).scale(1);
  if (scale <= 1) return base;
  return base + (scale - 1) * 27;
}

class M360ScrollingHeaderPage extends StatelessWidget {
  /// Creates a scrolling-header page.
  const M360ScrollingHeaderPage({
    super.key,
    required this.header,
    required this.body,
    this.sticky,
    this.stickyHeight = kTextTabBarHeight,
    this.maxWidth,
    this.gutter = M360Spacing.md,
  });

  /// Scrolls away with the content (PageHeader, search field, …).
  final Widget header;

  /// The one essential bar that stays pinned (TabBar / chip row).
  final Widget? sticky;

  /// Exact height of [sticky]; the pinned sliver reserves this much.
  final double stickyHeight;

  /// Content below the sticky bar; manages its own scroll
  /// (TabBarView of lists, a ListView, …).
  final Widget body;

  /// Max content width override; defaults to the desktop layout max.
  final double? maxWidth;

  /// Horizontal gutter around the whole page. Screens whose body
  /// already pads itself (finance tabs, results, reports) pass 0 so
  /// the body does not gain a second gutter; their header then
  /// carries its own horizontal padding.
  final double gutter;

  double _effectiveStickyHeight(BuildContext context) =>
      m360TabBarHeight(context, base: stickyHeight);

  @override
  Widget build(BuildContext context) {
    return M360ConstrainedWidth(
        maxWidth: maxWidth,
        gutter: gutter,
        child: NestedScrollView(
          headerSliverBuilder: (context, innerBoxIsScrolled) => [
            SliverToBoxAdapter(child: header),
            if (sticky != null)
              SliverPersistentHeader(
                pinned: true,
                delegate: _StickyBarDelegate(
                  height: _effectiveStickyHeight(context),
                  // Opaque: list content must not show through the
                  // pinned bar while it slides underneath. Body-top
                  // controls (a tab's search/filter row) slide under
                  // the bar while the list is scrolled and reappear
                  // when it returns to the top and the header
                  // re-expands — the standard pinned-bar behaviour.
                  child: ColoredBox(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    child: sticky!,
                  ),
                ),
              ),
          ],
          body: body,
        ));
  }
}

class _StickyBarDelegate extends SliverPersistentHeaderDelegate {
  const _StickyBarDelegate({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    return SizedBox(height: height, child: child);
  }

  @override
  bool shouldRebuild(_StickyBarDelegate oldDelegate) =>
      oldDelegate.height != height || oldDelegate.child != child;
}

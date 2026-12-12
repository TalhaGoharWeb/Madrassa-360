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
    return M360ConstrainedWidth(
      maxWidth: maxWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          Expanded(
            child: scrollable ? _buildScrollable(context) : child,
          ),
        ],
      ),
    );
  }

  Widget _buildScrollable(BuildContext context) {
    final scrollView = SingleChildScrollView(
      physics: onRefresh != null ? const AlwaysScrollableScrollPhysics() : null,
      padding: const EdgeInsets.only(
        bottom: M360Spacing.lg,
      ),
      child: child,
    );
    if (onRefresh == null) return scrollView;
    return RefreshIndicator(onRefresh: onRefresh!, child: scrollView);
  }
}

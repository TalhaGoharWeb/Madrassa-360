/// ڈیش بورڈ فریم ورک — حصہ
/// Dashboard framework — titled collapsible section.
///
/// A [DashboardSection] groups related menu tiles under one titled,
/// collapsible group (e.g. 'مالیات'). Sections are how dashboards stay
/// scannable: each one renders only when the caller decides it applies
/// (module enabled AND permission held).

import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';

/// One menu tile inside a [DashboardSection]: icon + Urdu label → screen.
class SectionTile {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color color;

  const SectionTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color = AppColors.primary,
  });
}

/// Collapsible titled group of [SectionTile]s.
class DashboardSection extends StatelessWidget {
  final String title;
  final IconData? icon;
  final List<SectionTile> tiles;
  final bool initiallyExpanded;

  const DashboardSection({
    super.key,
    required this.title,
    this.icon,
    required this.tiles,
    this.initiallyExpanded = true,
  });

  @override
  Widget build(BuildContext context) {
    if (tiles.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      // Material canvas: ExpansionTile's header is a ListTile whose ink
      // effects paint on the nearest Material — without this the framework
      // asserts (and splashes would hide behind the card's background).
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          // Remove the default divider lines for a calmer look.
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            initiallyExpanded: initiallyExpanded,
            tilePadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            childrenPadding:
                const EdgeInsets.only(left: 8, right: 8, bottom: 12),
            leading: icon == null
                ? null
                : Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color:
                          context.fg(AppColors.primary.withValues(alpha: 0.1)),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon,
                        color: context.fg(AppColors.primary), size: 22),
                  ),
            title: Text(
              title,
              style: AppTypography.titleMedium.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  // Breakpoint columns keep tiles a sane width on desktop;
                  // the extent grows with the text scale so two Nastaliq
                  // lines never clip.
                  //
                  // NOTE: GridView.builder does NOT work reliably inside
                  // ExpansionTile — during the expansion animation the grid
                  // gets unbounded height constraints and renders as an empty
                  // grey box. Wrap handles the same multi-column layout
                  // without requiring bounded constraints.
                  final width = constraints.maxWidth;
                  final cols = width >= 1100
                      ? 5
                      : width >= 720
                          ? 4
                          : 3;
                  final scale =
                      MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
                  final tileWidth =
                      (width - 16 - (cols - 1) * 8) / cols; // padding + spacing
                  final tileHeight = 104 + 44 * (scale - 1);
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tile in tiles)
                        SizedBox(
                          width: tileWidth,
                          height: tileHeight,
                          child: InkWell(
                            onTap: tile.onTap,
                            borderRadius: BorderRadius.circular(10),
                            // Ink (not Container): the tile background paints onto the
                            // Material above, so the ink splash renders above it.
                            child: Ink(
                              decoration: BoxDecoration(
                                color:
                                    Theme.of(context).scaffoldBackgroundColor,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(tile.icon,
                                      color: context.fg(tile.color), size: 26),
                                  const SizedBox(height: 6),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4),
                                    child: Text(
                                      tile.label,
                                      style:
                                          AppTypography.labelNastaliq.copyWith(
                                        fontSize: 15,
                                      ),
                                      textAlign: TextAlign.center,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// ڈیش بورڈ فریم ورک — فوری عمل
/// Dashboard framework — quick-action grid.
///
/// Large touch targets (min 72dp), every icon paired with its Urdu label.

import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';

/// One quick-action tile: icon + Urdu label + tap handler.
class QuickActionItem {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color color;

  const QuickActionItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color = AppColors.primary,
  });
}

/// Grid of large quick-action tiles (3 columns).
class QuickActionGrid extends StatelessWidget {
  final List<QuickActionItem> items;

  const QuickActionGrid({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        // More columns on wider screens so tiles don't stretch absurdly
        // wide on desktop; taller tiles at large text scales so the
        // two-line Nastaliq label never clips.
        final width = constraints.maxWidth;
        final cols = width >= 1100
            ? 5
            : width >= 720
                ? 4
                : 3;
        final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
        // Cell height is content-derived, never a fixed pixel extent
        // (phase 5 fixed-card audit): icon circle 46 (10 padding + 26
        // icon + 10 padding) + 8 gap + two Nastaleeq label lines
        // (16sp, height 2.0 → 32dp each) + 6 slack = 60 + 64 × scale.
        // The old fixed `mainAxisExtent: 124 + 52 * (scale - 1)`
        // under-grew at large text scales (176dp at scale 2.0 against
        // 182dp of content) and clipped the second label line; it also
        // gave every width the same height. Realised through the
        // delegate's aspect ratio so wide tiles don't stretch tall.
        final cellWidth = (width - (cols - 1) * 10) / cols;
        final contentHeight = 60 + 64 * scale;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: cellWidth / contentHeight,
          ),
          itemCount: items.length,
          itemBuilder: (context, index) {
            final item = items[index];
            return InkWell(
              onTap: item.onTap,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 10,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        // Phase 10: resolve by brightness — raw primary
                        // icons measured 2.14:1 on their tint in dark
                        // mode (barely visible in the user's screenshot).
                        color: context.fg(item.color.withValues(alpha: 0.12)),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(item.icon,
                          color: context.fg(item.color), size: 26),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        item.label,
                        style: AppTypography.labelNastaliq,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

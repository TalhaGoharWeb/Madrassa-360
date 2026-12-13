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
///
/// Painting is deliberately plain — a [Card] exactly like every other
/// dashboard card, tiles built directly, collapse is a plain conditional
/// child. Owner reports 13 Dec 2026 (twice): «مدرسے کے شعبے» rendered as
/// a large flat grey block on device. The first fix removed
/// [ExpansionTile]; the grey block returned. The remaining exotic
/// painting in this widget was a hand-rolled shadow [Container] +
/// anti-aliased clipped [Material] + [AnimatedSize] + [Ink] tiles —
/// a layer/clip/animation stack no other dashboard card uses, and the
/// kind of surface that fails to raster on low-end GPUs (whole card
/// paints flat grey, header included, exactly as filmed). So: no
/// AnimatedSize, no custom shadow, no clip, no Ink. Collapsed shows
/// the header only, expanded shows the tiles immediately, and there is
/// no placeholder state that can paint grey.
class DashboardSection extends StatefulWidget {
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
  State<DashboardSection> createState() => _DashboardSectionState();
}

class _DashboardSectionState extends State<DashboardSection> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    if (widget.tiles.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 16),
      elevation: 1,
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  if (widget.icon != null) ...[
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: context
                            .fg(AppColors.primary.withValues(alpha: 0.1)),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(widget.icon,
                          color: context.fg(AppColors.primary), size: 22),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Text(
                      widget.title,
                      style: AppTypography.titleMedium.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.only(left: 8, right: 8, bottom: 12),
              child: _TilesGrid(tiles: widget.tiles),
            ),
        ],
      ),
    );
  }
}

class _TilesGrid extends StatelessWidget {
  final List<SectionTile> tiles;

  const _TilesGrid({required this.tiles});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Breakpoint columns keep tiles a sane width on desktop; the
        // extent grows with the text scale so two Nastaliq lines never
        // clip. Wrap (not GridView) needs no bounded height.
        final width = constraints.maxWidth;
        final cols = width >= 1100
            ? 5
            : width >= 720
                ? 4
                : 3;
        final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
        final tileWidth = (width - (cols - 1) * 8) / cols;
        final tileHeight = 104 + 44 * (scale - 1);
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final tile in tiles)
              SizedBox(
                width: tileWidth,
                height: tileHeight,
                child: Material(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    onTap: tile.onTap,
                    borderRadius: BorderRadius.circular(10),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(tile.icon,
                            color: context.fg(tile.color), size: 26),
                        const SizedBox(height: 6),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            tile.label,
                            style: AppTypography.labelNastaliq.copyWith(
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
    );
  }
}

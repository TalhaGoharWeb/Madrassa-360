/// مدرسہ 360 — یکساں اعداد و شمار گرڈ
/// One responsive stat grid for every stat-card group in the app.
///
/// Problem it replaces (phone check, phase 3): every screen laid its
/// stat cards out by hand — plain `Row`s (cards in one row sized to
/// their own content, so a card with a subtitle rendered taller than its
/// row-mate), `Wrap`s (3 cards landed 2+1 with a half-empty last row),
/// and a `GridView` with a fixed pixel `mainAxisExtent` (156dp) that
/// crowded neighbouring content. Cards were never evenly sized.
///
/// Standard strategy: a single grid delegate owns the sizing.
/// [LayoutBuilder] picks the column count from the available width
/// (2 below 600dp, 3 at and above), every cell gets the same size from
/// the delegate, and a lone card in the last row is centred at the same
/// cell size instead of stretching full-width or sitting in a half-empty
/// row. Cell height is NOT an arbitrary fixed pixel height: it is a
/// floor set by the tallest real card, measured with the real fonts at
/// 158dp cell width (a scratch pump over every label/subtitle pair in
/// the app): a plain card is 116dp, a two-line-label card 148–150dp,
/// a card with a subtitle 158dp — nothing real combines a two-line
/// label with a subtitle. Those measurements were taken with the stat
/// value at height 1.4 (Naskh-era); phase 4 raised the value to height
/// 2.0 (Nastaleeq needs ≥ 1.9), adding ~17dp, so the tallest card is
/// now ~175dp and narrow cells are 183dp (175 + 8dp slack); wider
/// cells step up gently (180dp, then 190dp) so a wide card does not
/// look like a flat strip. The floor math assumes the trend line is
/// one line (maxLines: 1 in _TrendLine, m360_cards.dart) — a wrapping
/// caption would need a taller cell. A scratch pump (phase 4) re-verified
/// every real label/subtitle pair at 158/216/248/258dp cell widths
/// against these floors with the real fonts: all fit. The height is realised through the
/// delegate's aspect ratio (cell width ÷ target height), never as a
/// `mainAxisExtent`. Text scale grows the cells (ratio divided by the
/// scale, clamped at 2.0 like the dashboard grids — the old 1.3 clamp
/// clipped stat/module cards at accessibility font sizes, UI medium
/// audit 2026-12-13) so a larger system font never clips a value or
/// label inside a card.
///
/// A width-only ratio cannot do this job: at 600dp the cells are
/// 181dp wide but a subtitle card still needs 158dp of height (its
/// label was already one line at 126dp), so a steep ratio there would
/// clip it. The floor is what guarantees every card fits; the width
/// only sets the column count and the gentle step-up.
///
/// The grid takes already-built cards ([M360StatCard],
/// [DashboardStatCard], [MaStatCard] — any widget); it only owns
/// layout, never content, labels, values, icons or colours.

import 'package:flutter/material.dart';

/// Responsive uniform grid for stat cards.
///
/// [children] are the cards, in reading order. [spacing] is the gutter
/// between cells (12dp everywhere — one standard, not per-screen).
class M360StatGrid extends StatelessWidget {
  /// Creates a uniform stat grid.
  const M360StatGrid({
    super.key,
    required this.children,
    this.spacing = 12,
  });

  /// Cards in reading order.
  final List<Widget> children;

  /// Gutter between cells.
  final double spacing;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        // Defensive: an unbounded width (a horizontal scroll, a bare Row)
        // would make the cell math infinite — fall back to phone width
        // instead of crashing. Every real call site is width-bounded.
        final maxWidth =
            constraints.maxWidth.isFinite ? constraints.maxWidth : 360.0;
        final cols = maxWidth >= 600 ? 3 : 2;
        final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
        // Content-derived cell height (see class doc): the tallest
        // real card measures ~175dp (158dp at the old 1.4 value height
        // + ~17dp from the phase-4 value height 2.0), so narrow cells
        // are 183dp; wider cells step up gently (180dp, 190dp) instead
        // of growing into tall empty cards on desktop. The height is
        // realised through the delegate's aspect ratio, never as a
        // mainAxisExtent.
        final cellWidth = (maxWidth - (cols - 1) * spacing) / cols;
        final targetHeight = cellWidth < 200
            ? 183.0
            : cellWidth < 300
                ? 180.0
                : 190.0;
        final baseRatio = cellWidth / targetHeight;
        final ratio = baseRatio / scale;
        final cellHeight = cellWidth / ratio;

        // A lone card in the last row is centred at the exact cell size
        // instead of stretching full-width or sitting in a half-empty row.
        final orphan = children.length % cols == 1;
        final mainChildren =
            orphan ? children.sublist(0, children.length - 1) : children;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (mainChildren.isNotEmpty)
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: spacing,
                  childAspectRatio: ratio,
                ),
                itemCount: mainChildren.length,
                itemBuilder: (context, i) => mainChildren[i],
              ),
            if (orphan)
              Padding(
                padding:
                    EdgeInsets.only(top: mainChildren.isEmpty ? 0 : spacing),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: cellWidth,
                      height: cellHeight,
                      child: children.last,
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

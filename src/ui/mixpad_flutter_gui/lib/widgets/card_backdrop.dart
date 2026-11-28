import 'package:flutter/material.dart';

/// The grey a card's backdrop is drawn in when nothing tints it.
const Color kCardBackdropNeutral = Color(0xFF94A3B8);

/// The backdrop every card on a page shares: a diagonal gradient from the card's colour (at 16 % alpha) to a near-black,
/// and an outline in that colour. [tint] is the colour of the card (its status, its accent); null draws the neutral grey,
/// with the plain outline, for a card nothing tints. [strong] is a chosen accent or an alert: a thicker, brighter outline.
///
/// Cost: two stops and no blur, `Opacity`, `ShaderMask` or clip layer, so it is the cheap kind of gradient (see
/// docs/architecture/flutter_ui_performance_guidelines.md). Keep it that way: every card calls this one function, so the
/// cost cannot differ between cards.
BoxDecoration cardBackdrop(Color? tint, {bool strong = false}) {
  final Color c = tint ?? kCardBackdropNeutral;
  return BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [c.withValues(alpha: tint == null ? 0.07 : 0.16), const Color(0xFF141418)],
    ),
    borderRadius: BorderRadius.circular(14.0),
    border: Border.all(
      color: tint == null ? const Color(0xFF26262A) : c.withValues(alpha: strong ? 0.72 : 0.42),
      width: strong ? 1.5 : 1.0,
    ),
  );
}

/// Wraps a card's inner body with a subtle top-right corner icon when the card opens an extended
/// popup (`Icons.tune` for interactive controls, `Icons.info_outline` for read-only info).
Widget withPopupCornerBadge({
  required Widget child,
  required bool show,
  required bool isSmall,
  IconData icon = Icons.info_outline,
  Key? badgeKey,
  bool hasOuterPadding = true,
}) {
  if (!show) return child;
  final double top = hasOuterPadding ? 0 : (isSmall ? 6 : 8);
  final double right = hasOuterPadding ? 0 : 8;
  return Stack(
    children: [
      isSmall && hasOuterPadding ? Padding(padding: const EdgeInsets.only(right: 16), child: child) : child,
      Positioned(
        top: top,
        right: right,
        child: Icon(
          icon,
          key: badgeKey,
          color: Colors.white54,
          size: isSmall ? 13 : 16,
        ),
      ),
    ],
  );
}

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
/// popup (`Icons.tune` for interactive controls, `Icons.info_outline` for read-only info). It is drawn over [child], which
/// keeps its own top right corner clear: on a 1u card, `kSmallCardBadgeRoom` of the top row (`small_card.dart`).
Widget withPopupCornerBadge({
  required Widget child,
  required bool show,
  required bool isSmall,
  IconData icon = Icons.info_outline,
  Color color = Colors.white54,
  Key? badgeKey,
  bool hasOuterPadding = true,
}) {
  if (!show) return child;
  final double top = hasOuterPadding ? 0 : (isSmall ? 6 : 8);
  final double right = hasOuterPadding ? 0 : 8;
  // The child gets the tile's own constraints (passthrough), so a card of plain text fills the tile and centres, as one
  // without the badge does; with a loose Stack it shrank to its content and sat in the top left corner.
  return Stack(
    fit: StackFit.passthrough,
    children: [
      child,
      Positioned(
        top: top,
        right: right,
        child: Icon(
          icon,
          key: badgeKey,
          color: color,
          size: isSmall ? 13 : 16,
        ),
      ),
    ],
  );
}

/// The dark end of a light card's level. Text on the level is black or white, chosen for [color] itself
/// (`TileSlotPage.contrastForegroundFor`), so this end must keep a contrast of 4.5 with either.
Color lightLevelShade(Color color) => Color.lerp(const Color(0xFF141418), color, 0.68) ?? color;

/// The level of a light card: the light's [color], shaded towards the bottom right of the [card].
Paint lightLevelPaint(Rect card, Color color) => Paint()
  ..shader = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [color, lightLevelShade(color)],
  ).createShader(card);

/// Fills the [part] of the rounded [card] that a level covers.
void paintCardPart(Canvas canvas, RRect card, Rect part, Paint paint) {
  canvas.save();
  // The rounded shape in a rectangular clip, not the reverse: Skia redraws the mask of a rounded clip every frame.
  canvas.clipRect(part);
  canvas.drawRRect(card, paint);
  canvas.restore();
}

/// Paints a 2-stop diagonal gradient backdrop tinted by [fillColor], a proportional horizontal or
/// vertical gradient fill (`0..1`) clipped to the rounded card, and a matching border.
void paintProportionalBackdrop(
  Canvas canvas,
  Size size, {
  required bool isActive,
  required double fillFraction,
  required Color fillColor,
  required Color borderColor,
  bool horizontal = false,
  bool fromTop = false,
}) {
  final rect = Offset.zero & size;
  final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(14.0));

  canvas.drawRRect(rrect, Paint()..color = const Color(0xFF141418));
  canvas.drawRRect(
    rrect,
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          fillColor.withValues(alpha: isActive ? 0.22 : 0.09),
          fillColor.withValues(alpha: isActive ? 0.05 : 0.02),
        ],
      ).createShader(rect),
  );

  if (fillFraction > 0) {
    final frac = fillFraction.clamp(0.0, 1.0);
    final Color hi = Color.lerp(const Color(0xFF141418), fillColor, 0.68) ?? fillColor;
    final Color lo = Color.lerp(const Color(0xFF141418), fillColor, 0.30) ?? fillColor;
    final double h = (size.height * frac).clamp(0.0, size.height);
    final Rect fillRect = horizontal
        ? Rect.fromLTWH(0, 0, (size.width * frac).clamp(0.0, size.width), size.height)
        : (fromTop ? Rect.fromLTWH(0, 0, size.width, h) : Rect.fromLTWH(0, size.height - h, size.width, h));
    paintCardPart(
      canvas,
      rrect,
      fillRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [hi, lo],
        ).createShader(rect),
    );
  }

  canvas.drawRRect(
    rrect,
    Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = isActive ? 2.0 : 1.5,
  );
}

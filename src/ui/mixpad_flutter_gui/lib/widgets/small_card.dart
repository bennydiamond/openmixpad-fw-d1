import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import 'marquee_text.dart';

/// The room a 1u card keeps clear at the right of its top row for the corner badge (`withPopupCornerBadge`). Only the
/// top row needs it: the text under it has the whole width.
const double kSmallCardBadgeRoom = 18.0;

/// Between the border of a 1u card and what it shows.
const EdgeInsets kSmallCardPadding = EdgeInsets.symmetric(horizontal: 8.0, vertical: 7.0);

const double _kIconSize = 36.0;
const double _kFigureSize = 30.0;

/// What every 1u card shows: the icon at the top, and at the bottom the name over the state or value, each on a line as
/// wide as the card.
///
/// [figure] is a big number beside the icon. It is only for a level that is always a percentage (a cover, a light, a
/// fan, a valve): anything longer than `100%` does not fit there, and a card must not change layout with its value.
class SmallCardBody extends StatelessWidget {
  /// Draws the icon at the size given: [iconSize], or less on a card that is short (a page with a title) or has a
  /// [footer].
  final Widget Function(double size) icon;
  final double iconSize;
  final String? figure;
  final Key? figureKey;
  final Color topColor;

  /// A few words at the right of the icon, such as a sensor's `High`.
  final Widget? trailing;
  final bool hasBadge;
  final String title;
  final Key? titleKey;
  final Color titleColor;

  /// The state or value under the name, usually a [SmallCardValue].
  final Widget value;
  final Widget? footer;

  const SmallCardBody({
    super.key,
    required this.icon,
    this.iconSize = _kIconSize,
    this.figure,
    this.figureKey,
    this.topColor = Colors.white,
    this.trailing,
    required this.hasBadge,
    required this.title,
    this.titleKey,
    this.titleColor = Colors.white,
    required this.value,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The top row gets what the text leaves, so a taller font makes the icon smaller and never overflows the card.
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: hasBadge ? kSmallCardBadgeRoom : 0, bottom: 3),
            child: LayoutBuilder(
              builder: (context, box) {
                final double size = box.maxHeight < iconSize ? box.maxHeight : iconSize;
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    height: size,
                    child: Row(
                      children: [
                        icon(size),
                        const SizedBox(width: 8),
                        if (figure != null)
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                figure!,
                                key: figureKey,
                                maxLines: 1,
                                style: TextStyle(
                                  color: topColor,
                                  fontSize: _kFigureSize,
                                  fontWeight: FontWeight.w700,
                                  height: 1.0,
                                ),
                              ),
                            ),
                          ),
                        if (trailing != null)
                          Expanded(child: Align(alignment: Alignment.centerRight, child: trailing)),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (title.isNotEmpty)
          MarqueeText(
            key: titleKey,
            text: title,
            style: TextStyle(color: titleColor, fontSize: 13, fontWeight: FontWeight.w600, height: 1.15),
          ),
        value,
        if (footer != null) ...[const SizedBox(height: 3), footer!],
      ],
    );
  }
}

/// The state or value line of a [SmallCardBody]: it shrinks by up to 20 % to fit, then scrolls.
class SmallCardValue extends StatelessWidget {
  final String text;
  final Color color;
  final Key? textKey;

  /// Under a big figure the state is the lesser of the two, and is drawn smaller.
  final bool underFigure;

  const SmallCardValue(this.text, {super.key, required this.color, this.textKey, this.underFigure = false});

  @override
  Widget build(BuildContext context) => MarqueeText(
        key: textKey,
        text: text,
        maxShrinkFactor: 0.8,
        style: TextStyle(color: color, fontSize: underFigure ? 15 : 18, fontWeight: FontWeight.w700, height: 1.2),
      );
}

/// What a 1u card shows while it has no entity to show: not in the allowlist, or Home Assistant not connected yet.
class SmallCardNotice extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final bool isUnlisted;

  const SmallCardNotice({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.isUnlisted,
  });

  @override
  Widget build(BuildContext context) => SmallCardBody(
        icon: (size) => Icon(icon, color: color, size: size),
        hasBadge: false,
        title: title,
        value: MarqueeText(
          text: isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
          maxShrinkFactor: 0.8,
          style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w600, height: 1.2),
        ),
      );
}

/// The colours that read over a level drawn from the bottom of a 1u card up to [fill] (a light's own bright colour, whose
/// text colour is [onFill]). Each line of a [SmallCardBody] is judged on its own, as the level passes them one after the
/// other; null where the line is still on the dark card.
({Color? top, Color? title, Color? value}) smallCardLevelInk(double fill, Color onFill) => (
      top: fill >= 0.75 ? onFill : null,
      title: fill >= 0.36 ? onFill : null,
      value: fill >= 0.18 ? onFill : null,
    );

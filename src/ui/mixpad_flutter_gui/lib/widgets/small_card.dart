import 'package:flutter/material.dart';

import '../models/layout_config.dart';
import 'card_layout.dart';
import 'marquee_text.dart';

/// The room a 1u card keeps clear at the right of its top row for the corner badge (`withPopupCornerBadge`). Only the
/// top row needs it: the text under it has the whole width.
const double kSmallCardBadgeRoom = 18.0;

/// Between the border of a 1u card and what it shows.
const EdgeInsets kSmallCardPadding = EdgeInsets.symmetric(horizontal: 8.0, vertical: 7.0);

const double _kIconSize = 36.0;
const double _kFigureSize = 30.0;

/// A figure narrower than this part of its full size is not a big number any more.
const double _kMinFigureScale = 0.7;

/// What every 1u card shows: an icon (or picture), the name, and the state or value, laid out as the [CardLayoutScope]
/// says. By default the icon is at the top, and at the bottom are the name and the state or value, each on a line as wide
/// as the card.
///
/// [figure] is a number for beside the icon. A card gives one only for a level that is always a percentage (a cover, a
/// light, a fan, a valve): anything longer than `100%` may not fit there, and a card must not change layout with its value.
/// [CardLayout.bigNumber] also puts any other value there that is a number and short enough.
class SmallCardBody extends StatelessWidget {
  /// Draws the icon at the size given: [iconSize], or less on a card that is short (a page with a title) or has a
  /// [footer].
  final Widget Function(double size) icon;
  final double iconSize;

  /// The icon is a picture, which [CardLayout.behind] draws over the whole card.
  final bool isPicture;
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
    this.isPicture = false,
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
    switch (CardLayoutScope.of(context)) {
      case CardLayout.row:
        return _withFooter(_row());
      case CardLayout.behind:
        return _behind();
      case CardLayout.centered:
        return _stacked(centered: true);
      case CardLayout.left:
        return _stacked();
      case CardLayout.bigNumber:
        return figure != null ? _stacked(figure: _figure(figure!, figureKey, topColor)) : _bigValue(context);
      default:
        return _stacked(figure: figure == null ? null : _figure(figure!, figureKey, topColor));
    }
  }

  Widget _title({TextAlign align = TextAlign.start}) => MarqueeText(
        key: titleKey,
        text: title,
        textAlign: align,
        style: TextStyle(color: titleColor, fontSize: 13, fontWeight: FontWeight.w600, height: 1.15),
      );

  /// [value] where there is no [figure] on the card: the figure is then part of its line (`Open • 50%`).
  Widget _wholeValue({TextAlign align = TextAlign.start}) => _ValueScope(figure: figure, align: align, child: value);

  static Widget _figure(String text, Key? key, Color color) => FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(
          text,
          key: key,
          maxLines: 1,
          style: TextStyle(color: color, fontSize: _kFigureSize, fontWeight: FontWeight.w700, height: 1.0),
        ),
      );

  Widget _withFooter(Widget child) => footer == null
      ? child
      : Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Expanded(child: child), const SizedBox(height: 3), footer!],
        );

  Widget _stacked({Widget? figure, bool centered = false, Widget? bottom}) {
    final align = centered ? TextAlign.center : TextAlign.start;
    return Column(
      crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        // The top row gets what the text leaves, so a taller font makes the icon smaller and never overflows the card.
        Expanded(
          child: Padding(
            // Centred, the icon stays clear of the badge, and is in the middle of the whole card.
            padding: EdgeInsets.only(
              left: hasBadge && centered ? kSmallCardBadgeRoom : 0,
              right: hasBadge ? kSmallCardBadgeRoom : 0,
              bottom: 3,
            ),
            child: LayoutBuilder(
              builder: (context, box) {
                final double size = box.maxHeight < iconSize ? box.maxHeight : iconSize;
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    height: size,
                    child: Row(
                      children: centered
                          ? [
                              Expanded(child: Align(alignment: Alignment.centerLeft, child: trailing)),
                              icon(size),
                              const Spacer(),
                            ]
                          : [
                              icon(size),
                              const SizedBox(width: 8),
                              if (figure != null) Flexible(child: figure),
                              if (trailing != null && bottom == null)
                                Expanded(child: Align(alignment: Alignment.centerRight, child: trailing)),
                            ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (title.isNotEmpty) _title(align: align),
        if (bottom != null) bottom else if (figure != null) value else _wholeValue(align: align),
        if (footer != null) ...[const SizedBox(height: 3), footer!],
      ],
    );
  }

  /// The value as the big number, when it is one and is readable at the size it gets there; else as without a number.
  Widget _bigValue(BuildContext context) {
    final v = value;
    if (v is! SmallCardValue || !RegExp(r'^[-+−]?\d').hasMatch(v.text)) return _stacked();
    return LayoutBuilder(
      builder: (context, box) {
        final painter = MarqueeText.painterFor(
          context,
          v.text,
          const TextStyle(fontSize: _kFigureSize, fontWeight: FontWeight.w700),
        )..layout();
        final double room = box.maxWidth - (hasBadge ? kSmallCardBadgeRoom : 0) - iconSize - 8;
        final bool fits = painter.width * _kMinFigureScale <= room;
        painter.dispose();
        if (!fits) return _stacked();
        // The number leaves its line to what was at the right of the icon.
        return _stacked(figure: _figure(v.text, v.textKey, v.color), bottom: trailing ?? const SizedBox());
      },
    );
  }

  Widget _row() {
    return Row(
      children: [
        icon(isPicture && iconSize > _kIconSize ? 40 : 30),
        const SizedBox(width: 8),
        Expanded(child: _lines()),
      ],
    );
  }

  Widget _lines() => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [if (title.isNotEmpty) _title(), _wholeValue(), if (trailing != null) trailing!],
      );

  Widget _behind() {
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        if (isPicture)
          PictureBackdrop(padding: kSmallCardPadding, picture: icon(iconSize))
        else
          LayoutBuilder(
            builder: (context, box) => Align(
              alignment: const Alignment(0.9, 0),
              child: FaintIcon(child: icon(box.maxHeight < 78 ? box.maxHeight : 78)),
            ),
          ),
        _withFooter(_lines()),
      ],
    );
  }
}

/// How the [SmallCardValue] under it is drawn when the card shows no figure of its own.
class _ValueScope extends InheritedWidget {
  final String? figure;
  final TextAlign align;
  const _ValueScope({required this.figure, required this.align, required super.child});

  @override
  bool updateShouldNotify(_ValueScope oldWidget) => oldWidget.figure != figure || oldWidget.align != align;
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
  Widget build(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_ValueScope>();
    final figure = scope?.figure;
    return MarqueeText(
      key: textKey,
      text: figure == null ? text : '$text • $figure',
      textAlign: scope?.align ?? TextAlign.start,
      maxShrinkFactor: 0.8,
      style: TextStyle(
        color: color,
        fontSize: underFigure && figure == null ? 15 : 18,
        fontWeight: FontWeight.w700,
        height: 1.2,
      ),
    );
  }
}

/// The colours that read over a level drawn from the bottom of a 1u card up to [fill] (a light's own bright colour, whose
/// text colour is [onFill]). Each line of a [SmallCardBody] is judged on its own, as the level passes them one after the
/// other; null where the line is still on the dark card.
({Color? top, Color? title, Color? value}) smallCardLevelInk(double fill, Color onFill,
    {CardLayout layout = CardLayout.automatic}) {
  // Beside or over the icon the text is in the middle of the card, not at the bottom.
  final bool middle = layout == CardLayout.row || layout == CardLayout.behind;
  Color? from(double part) => fill >= part ? onFill : null;
  return (
    top: from(layout == CardLayout.behind ? 0.8 : (middle ? 0.62 : 0.75)),
    title: from(middle ? 0.62 : 0.36),
    value: from(middle ? 0.42 : 0.18),
  );
}

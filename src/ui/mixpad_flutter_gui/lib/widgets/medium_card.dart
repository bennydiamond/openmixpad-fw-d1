import 'package:flutter/material.dart';

import 'marquee_text.dart';

/// Between the border of a 2u card and what it shows.
const EdgeInsets kMediumCardPadding = EdgeInsets.symmetric(horizontal: 8.0, vertical: 9.0);

/// The corner badge of a 2u card (`withPopupCornerBadge`), with some room around it. Only the top row keeps clear of it.
const double _kBadgeRoom = 22.0;

const double _kIconSize = 64.0;
const double _kFigureSize = 46.0;
const double _kValueSize = 26.0;
const double _kMinWrappedValueSize = 18.0;

/// What a 2u card shows: the layout of the 1u card (`SmallCardBody`), larger. The icon is at the top left; at the bottom
/// are the name, the state or value, and the [details], each as wide as the card.
class MediumCardBody extends StatelessWidget {
  /// Draws the icon at the size given: [iconSize], or less when the text leaves less.
  final Widget Function(double size) icon;

  /// The largest the icon is drawn; `double.infinity` for a picture, which takes all the room the text leaves.
  final double iconSize;

  /// Short facts at the right of the icon, under the corner badge.
  final Widget? trailing;
  final bool hasBadge;
  final String title;
  final Color titleColor;

  /// The colour of a name that takes two lines, when it is not [titleColor] (over a light's level, which reaches the upper
  /// line later).
  final Color? wrappedTitleColor;

  /// A big number on a line of its own, scaled down to fit. [value] under it is then the lesser of the two.
  final String? figure;
  final Key? figureKey;
  final Color figureColor;

  /// The state or value, usually a [MediumCardValue].
  final Widget? value;
  final List<Widget> details;
  final Widget? footer;

  const MediumCardBody({
    super.key,
    required this.icon,
    this.iconSize = _kIconSize,
    this.trailing,
    required this.hasBadge,
    required this.title,
    this.titleColor = Colors.white,
    this.wrappedTitleColor,
    this.figure,
    this.figureKey,
    this.figureColor = Colors.white,
    this.value,
    this.details = const [],
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The top row gets what the text leaves, so more text makes the icon smaller and never overflows the card.
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: LayoutBuilder(
              builder: (context, box) {
                final double width = box.maxWidth - (hasBadge ? _kBadgeRoom : 0);
                final double room = width < box.maxHeight ? width : box.maxHeight;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    icon(room < iconSize ? room : iconSize),
                    if (trailing != null) ...[
                      const SizedBox(width: 8),
                      Expanded(child: _trailing(box.maxHeight)),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
        if (title.isNotEmpty) _title(),
        if (figure != null)
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              figure!,
              key: figureKey,
              maxLines: 1,
              style: TextStyle(
                color: figureColor,
                fontSize: _kFigureSize,
                fontWeight: FontWeight.w700,
                height: 1.05,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        if (value != null) value!,
        ...details,
        if (footer != null) ...[const SizedBox(height: 5), footer!],
      ],
    );
  }

  /// [trailing] in the [height] of the top row: scaled down when it is short, and left out when it would not be readable.
  Widget _trailing(double height) {
    final double top = hasBadge ? _kBadgeRoom : 0;
    if (height - top < 14) return const SizedBox();
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: LayoutBuilder(
        builder: (context, box) => Align(
          alignment: Alignment.topRight,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.topRight,
            child: ConstrainedBox(constraints: BoxConstraints(maxWidth: box.maxWidth), child: trailing),
          ),
        ),
      ),
    );
  }

  Widget _title() {
    const style = TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.18);
    Widget text(Color color) =>
        Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: style.copyWith(color: color));
    final wrappedColor = wrappedTitleColor;
    if (wrappedColor == null || wrappedColor == titleColor) return text(titleColor);
    return LayoutBuilder(
      builder: (context, box) {
        final painter = MarqueeText.painterFor(context, title, style)..layout();
        final wraps = painter.width > box.maxWidth;
        painter.dispose();
        return text(wraps ? wrappedColor : titleColor);
      },
    );
  }
}

/// The state or value of a [MediumCardBody]. On one line it shrinks by up to 20 %; a longer text goes on two lines, broken
/// between words, and scrolls only when that does not fit either.
class MediumCardValue extends StatelessWidget {
  final String text;
  final Color color;
  final Key? textKey;

  /// Under a big figure the state is the lesser of the two, and is drawn smaller, on one line.
  final bool underFigure;

  /// The size it starts from, without [underFigure].
  final double fontSize;

  const MediumCardValue(
    this.text, {
    super.key,
    required this.color,
    this.textKey,
    this.underFigure = false,
    this.fontSize = _kValueSize,
  });

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: color,
      fontSize: underFigure ? 16 : fontSize,
      fontWeight: FontWeight.w700,
      height: underFigure ? 1.2 : 1.15,
    );
    final line = MarqueeText(key: textKey, text: text, maxShrinkFactor: 0.8, style: style);
    if (underFigure) return line;
    return LayoutBuilder(
      builder: (context, box) {
        final wrapped = _wrappedSize(context, style, box.maxWidth);
        if (wrapped == null) return line;
        return Text(
          text,
          key: textKey,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: style.copyWith(fontSize: wrapped),
        );
      },
    );
  }

  /// The largest size at which [text] fits on two lines with every word whole, or null when one line is enough or two are
  /// not.
  double? _wrappedSize(BuildContext context, TextStyle style, double width) {
    bool fits(String s, double size, int lines) {
      final painter = MarqueeText.painterFor(context, s, style.copyWith(fontSize: size), maxLines: lines)
        ..layout(maxWidth: lines == 1 ? double.infinity : width);
      final ok = lines == 1 ? painter.width <= width : !painter.didExceedMaxLines;
      painter.dispose();
      return ok;
    }

    final words = text.trim().split(RegExp(r'\s+'));
    if (words.length < 2 || fits(text, fontSize * 0.8, 1)) return null;
    for (var size = fontSize; size >= _kMinWrappedValueSize; size -= 1) {
      if (words.every((w) => fits(w, size, 1)) && fits(text, size, 2)) return size;
    }
    return null;
  }
}

/// A line under the value of a [MediumCardBody], with an optional small icon before it.
class MediumCardDetail extends StatelessWidget {
  final String text;
  final Color color;
  final Key? textKey;
  final IconData? icon;
  final Color? iconColor;

  const MediumCardDetail(this.text, {super.key, this.color = Colors.white70, this.textKey, this.icon, this.iconColor});

  @override
  Widget build(BuildContext context) {
    final line = MarqueeText(
      key: textKey,
      text: text,
      style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w600, height: 1.25),
    );
    if (icon == null) return line;
    return Row(
      children: [
        Icon(icon, size: 14, color: iconColor ?? color),
        const SizedBox(width: 5),
        Expanded(child: line),
      ],
    );
  }
}

/// The colours that read over a level drawn from the bottom of a 2u card up to [fill] (see `smallCardLevelInk`). [below] is
/// the part of the card that a detail line takes under the value, which moves the lines above it up.
({Color? top, Color? title, Color? wrappedTitle, Color? figure, Color? value, Color? detail}) mediumCardLevelInk(double fill, Color onFill,
    {double below = 0}) {
  Color? from(double part) => fill >= part ? onFill : null;
  return (
    top: from(0.78),
    title: from(0.45 + below),
    wrappedTitle: from(0.54 + below),
    figure: from(0.28 + below),
    value: from(0.10 + below),
    detail: from(0.10),
  );
}

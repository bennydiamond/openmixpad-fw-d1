import 'package:flutter/material.dart';

import '../models/layout_config.dart';
import 'marquee_text.dart';

/// Between the border of a 2u or 3u card and what it shows.
const EdgeInsets kTallCardPadding = EdgeInsets.symmetric(horizontal: 8.0, vertical: 9.0);

/// The corner badge (`withPopupCornerBadge`), with some room around it. Only the top row keeps clear of it.
const double _kBadgeRoom = 22.0;

const double _kMinWrappedValueSize = 18.0;

/// The sizes of a [TallCardBody] and what is in it.
class _Scale {
  final double icon, title, figure, value, state, detail;
  final int titleLines;
  const _Scale(this.icon, this.title, this.figure, this.value, this.state, this.detail, this.titleLines);

  static const medium = _Scale(64, 16, 46, 26, 16, 13, 2);
  static const large = _Scale(104, 20, 58, 30, 20, 14, 3);

  static _Scale of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ScaleScope>()?.scale ?? medium;
}

class _ScaleScope extends InheritedWidget {
  final _Scale scale;
  const _ScaleScope({required this.scale, required super.child});

  @override
  bool updateShouldNotify(_ScaleScope oldWidget) => oldWidget.scale != scale;
}

/// What a 2u or 3u card shows: the layout of the 1u card (`SmallCardBody`), at the scale of its [size]. The icon is at the top left; at the bottom
/// are the name, the state or value, and the [details], each as wide as the card.
class TallCardBody extends StatelessWidget {
  final WidgetSize size;

  /// Draws the icon at the size given, which is less than the scale's when the text leaves less.
  final Widget Function(double size) icon;

  /// The icon is a picture, which takes all the room the text leaves.
  final bool isPicture;

  /// Short facts at the right of the icon, under the corner badge.
  final Widget? trailing;
  final bool hasBadge;
  final String title;
  final Color titleColor;

  /// The colour of a name that takes several lines, when it is not [titleColor] (over a light's level, which reaches the upper
  /// lines later).
  final Color? wrappedTitleColor;

  /// A big number on a line of its own, scaled down to fit. [value] under it is then the lesser of the two.
  final String? figure;
  final Key? figureKey;
  final Color figureColor;

  /// The state or value, usually a [TallCardValue].
  final Widget? value;
  final List<Widget> details;
  final Widget? footer;

  const TallCardBody({
    super.key,
    required this.size,
    required this.icon,
    this.isPicture = false,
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
    final scale = size == WidgetSize.large ? _Scale.large : _Scale.medium;
    return _ScaleScope(scale: scale, child: _body(scale));
  }

  Widget _body(_Scale scale) {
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
                    icon(isPicture || room < scale.icon ? room : scale.icon),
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
        if (title.isNotEmpty) _title(scale),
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
                fontSize: scale.figure,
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

  Widget _title(_Scale scale) {
    final style = TextStyle(fontSize: scale.title, fontWeight: FontWeight.w600, height: 1.18);
    Widget text(Color color) =>
        Text(title, maxLines: scale.titleLines, overflow: TextOverflow.ellipsis, style: style.copyWith(color: color));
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

/// The state or value of a [TallCardBody]. On one line it shrinks by up to 20 %; a longer text goes on two lines, broken
/// between words, and scrolls only when that does not fit either.
class TallCardValue extends StatelessWidget {
  final String text;
  final Color color;
  final Key? textKey;

  /// Under a big figure the state is the lesser of the two, and is drawn smaller, on one line.
  final bool underFigure;

  /// The size it starts from, without [underFigure]; the scale's when null.
  final double? fontSize;

  const TallCardValue(
    this.text, {
    super.key,
    required this.color,
    this.textKey,
    this.underFigure = false,
    this.fontSize,
  });

  @override
  Widget build(BuildContext context) {
    final scale = _Scale.of(context);
    final double size = underFigure ? scale.state : (fontSize ?? scale.value);
    final style = TextStyle(
      color: color,
      fontSize: size,
      fontWeight: FontWeight.w700,
      height: underFigure ? 1.2 : 1.15,
    );
    final line = MarqueeText(key: textKey, text: text, maxShrinkFactor: 0.8, style: style);
    if (underFigure) return line;
    return LayoutBuilder(
      builder: (context, box) {
        final wrapped = _wrappedSize(context, style, size, box.maxWidth);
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
  double? _wrappedSize(BuildContext context, TextStyle style, double base, double width) {
    bool fits(String s, double size, int lines) {
      final painter = MarqueeText.painterFor(context, s, style.copyWith(fontSize: size), maxLines: lines)
        ..layout(maxWidth: lines == 1 ? double.infinity : width);
      final ok = lines == 1 ? painter.width <= width : !painter.didExceedMaxLines;
      painter.dispose();
      return ok;
    }

    final words = text.trim().split(RegExp(r'\s+'));
    if (words.length < 2 || fits(text, base * 0.8, 1)) return null;
    for (var size = base; size >= _kMinWrappedValueSize; size -= 1) {
      if (words.every((w) => fits(w, size, 1)) && fits(text, size, 2)) return size;
    }
    return null;
  }
}

/// A line under the value of a [TallCardBody], with an optional small icon before it.
class TallCardDetail extends StatelessWidget {
  final String text;
  final Color color;
  final Key? textKey;
  final IconData? icon;
  final Color? iconColor;

  const TallCardDetail(this.text, {super.key, this.color = Colors.white70, this.textKey, this.icon, this.iconColor});

  @override
  Widget build(BuildContext context) {
    final line = MarqueeText(
      key: textKey,
      text: text,
      style: TextStyle(color: color, fontSize: _Scale.of(context).detail, fontWeight: FontWeight.w600, height: 1.25),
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

/// The colours that read over a level drawn from the bottom of a card of [size] up to [fill] (see `smallCardLevelInk`).
/// With [hasDetail] a detail line under the value moves the lines above it up.
({Color? top, Color? title, Color? wrappedTitle, Color? figure, Color? value, Color? detail}) tallCardLevelInk(
    WidgetSize size, double fill, Color onFill,
    {bool hasDetail = false}) {
  final large = size == WidgetSize.large;
  final double below = hasDetail ? (large ? 0.06 : 0.08) : 0;
  Color? from(double part) => fill >= part ? onFill : null;
  return (
    top: from(0.78),
    title: from((large ? 0.38 : 0.45) + below),
    wrappedTitle: from((large ? 0.48 : 0.54) + below),
    figure: from((large ? 0.22 : 0.28) + below),
    value: from((large ? 0.08 : 0.10) + below),
    detail: from(large ? 0.07 : 0.10),
  );
}

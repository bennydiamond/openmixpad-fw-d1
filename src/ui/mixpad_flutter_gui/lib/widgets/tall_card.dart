import 'package:flutter/material.dart';

import '../models/layout_config.dart';
import 'card_layout.dart';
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

  static const _medium = _Scale(64, 16, 46, 26, 16, 13, 2);
  static const _large = _Scale(104, 20, 58, 30, 20, 14, 3);

  static _Scale of(WidgetSize size, CardLayout layout) {
    final large = size == WidgetSize.large;
    switch (layout) {
      case CardLayout.centered:
        return large ? const _Scale(84, 17, 34, 25, 16, 13, 3) : const _Scale(46, 15, 28, 21, 14, 12, 2);
      case CardLayout.centeredTall:
        return large ? const _Scale(112, 20, 58, 30, 20, 14, 3) : const _Scale(70, 16, 42, 26, 16, 13, 2);
      case CardLayout.giant:
        return const _Scale(48, 16, 56, 26, 18, 13, 2);
      case CardLayout.table:
        return const _Scale(60, 18, 58, 30, 20, 13, 2);
      case CardLayout.behind:
        return large ? const _Scale(150, 20, 68, 30, 20, 14, 3) : const _Scale(140, 16, 56, 26, 16, 13, 2);
      default:
        return large ? _large : _medium;
    }
  }
}

class _TallScope extends InheritedWidget {
  final _Scale scale;
  final CardLayout layout;
  const _TallScope({required this.scale, required this.layout, required super.child});

  bool get isCentered => layout == CardLayout.centered || layout == CardLayout.centeredTall;

  static _TallScope? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_TallScope>();

  @override
  bool updateShouldNotify(_TallScope oldWidget) => oldWidget.scale != scale || oldWidget.layout != layout;
}

/// What a 2u or 3u card shows: an icon (or picture), the name, a figure or a state, and details, laid out as the
/// [CardLayoutScope] says. By default it is the layout of the 1u card (`SmallCardBody`), at the scale of its [size]: the icon
/// at the top left, and at the bottom the name, the state or value, and the [details], each as wide as the card.
class TallCardBody extends StatelessWidget {
  final WidgetSize size;

  /// Draws the icon at the size given, which is less than the scale's when the text leaves less.
  final Widget Function(double size) icon;

  /// The icon is a picture, which takes all the room the text leaves.
  final bool isPicture;

  /// Short facts at the right of the icon, under the corner badge.
  final Widget? trailing;

  /// The same facts as lines, for a layout with no room beside the icon.
  final List<Widget> trailingDetails;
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
    this.trailingDetails = const [],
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
    final layout = CardLayoutScope.of(context);
    final scale = _Scale.of(size, layout);
    return _TallScope(scale: scale, layout: layout, child: _body(scale, layout));
  }

  Widget _body(_Scale scale, CardLayout layout) {
    final titles = [if (title.isNotEmpty) _title(scale, centered: false)];
    final centeredTitles = [if (title.isNotEmpty) _title(scale, centered: true)];
    final values = [if (figure != null) _figure(scale), if (value != null) value!];
    final footers = [if (footer != null) ...[const SizedBox(height: 5), footer!]];
    Widget group(List<Widget> children) =>
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: children);

    // In each, the icon is the only flexible part: it gets what the text leaves, so more text makes the icon smaller and
    // never overflows the card.
    switch (layout) {
      case CardLayout.centered:
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(child: _icon(scale)),
            const SizedBox(height: 5),
            ...centeredTitles,
            ...values,
            ...trailingDetails,
            ...details,
            ...footers,
          ],
        );
      case CardLayout.centeredTall:
        return Column(
          children: [
            Expanded(child: Align(alignment: Alignment.topCenter, child: _icon(scale, below: 4))),
            ...centeredTitles,
            ...values,
            ...trailingDetails,
            ...details,
            ...footers,
          ],
        );
      case CardLayout.giant:
        return Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Flexible(child: _icon(scale)),
            ...titles,
            group([...values, ...trailingDetails, ...details, ...footers]),
          ],
        );
      case CardLayout.table:
        return Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Flexible(child: group([Flexible(child: _icon(scale, below: 4)), ...titles])),
            group(values),
            if (trailingDetails.isNotEmpty || details.isNotEmpty || footer != null)
              group([...trailingDetails, ...details, ...footers]),
          ],
        );
      case CardLayout.behind:
        return Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: [
            if (isPicture)
              PictureBackdrop(padding: kTallCardPadding, picture: icon(scale.icon))
            else
              // At a fixed height, so it is at the same place whatever the text under it.
              Padding(
                padding: EdgeInsets.only(top: size == WidgetSize.large ? 12 : 0),
                child: Align(alignment: Alignment.topCenter, child: FaintIcon(child: _icon(scale))),
              ),
            Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [...titles, ...values, ...trailingDetails, ...details, ...footers],
            ),
          ],
        );
      default:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
            ...titles,
            ...values,
            ...details,
            ...footers,
          ],
        );
    }
  }

  /// The icon at the scale's size, or less when there is less room, with [below] under it.
  Widget _icon(_Scale scale, {double below = 0}) => LayoutBuilder(
        builder: (context, box) {
          final double height = box.maxHeight - below;
          final double room = height < box.maxWidth ? height : box.maxWidth;
          final double size = (room < scale.icon ? room : scale.icon).clamp(0, double.infinity).toDouble();
          return Padding(padding: EdgeInsets.only(bottom: below), child: icon(size));
        },
      );

  Widget _figure(_Scale scale) => FittedBox(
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
      );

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

  Widget _title(_Scale scale, {required bool centered}) {
    final style = TextStyle(fontSize: scale.title, fontWeight: FontWeight.w600, height: 1.18);
    Widget text(Color color) =>
        Text(
          title,
          maxLines: scale.titleLines,
          overflow: TextOverflow.ellipsis,
          textAlign: centered ? TextAlign.center : TextAlign.start,
          style: style.copyWith(color: color),
        );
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
    final scope = _TallScope.of(context);
    final scale = scope?.scale ?? _Scale._medium;
    final align = scope?.isCentered ?? false ? TextAlign.center : TextAlign.start;
    final double size = underFigure ? scale.state : (fontSize ?? scale.value);
    final style = TextStyle(
      color: color,
      fontSize: size,
      fontWeight: FontWeight.w700,
      height: underFigure ? 1.2 : 1.15,
    );
    final line = MarqueeText(key: textKey, text: text, textAlign: align, maxShrinkFactor: 0.8, style: style);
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
          textAlign: align,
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

  /// What the detail is, and its value alone when [text] says both: the two columns of [CardLayout.table].
  final String? label;
  final String? tableValue;

  const TallCardDetail(
    this.text, {
    super.key,
    this.color = Colors.white70,
    this.textKey,
    this.icon,
    this.iconColor,
    this.label,
    this.tableValue,
  });

  @override
  Widget build(BuildContext context) {
    final scope = _TallScope.of(context);
    final centered = scope?.isCentered ?? false;
    final style = TextStyle(
      color: color,
      fontSize: (scope?.scale ?? _Scale._medium).detail,
      fontWeight: FontWeight.w600,
      height: 1.25,
    );
    if (scope?.layout == CardLayout.table) return _row(style);
    final line = MarqueeText(
      key: textKey,
      text: text,
      textAlign: centered ? TextAlign.center : TextAlign.start,
      style: style,
    );
    return centered ? line : _withIcon(line);
  }

  Widget _withIcon(Widget line) => icon == null
      ? line
      : Row(
          children: [
            Icon(icon, size: 14, color: iconColor ?? color),
            const SizedBox(width: 5),
            Expanded(child: line),
          ],
        );

  Widget _row(TextStyle style) {
    final label = this.label;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 3),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0x24FFFFFF)))),
      child: label == null
          ? _withIcon(MarqueeText(key: textKey, text: text, style: style))
          : Row(
              children: [
                Text(label, maxLines: 1, style: style),
                const SizedBox(width: 8),
                Expanded(
                  child: MarqueeText(
                    key: textKey,
                    text: tableValue ?? text,
                    textAlign: TextAlign.end,
                    style: style.copyWith(color: color == Colors.white70 ? Colors.white : color),
                  ),
                ),
              ],
            ),
    );
  }
}

/// The colours that read over a level drawn from the bottom of a card of [size] up to [fill] (see `smallCardLevelInk`).
/// With [hasDetail] a detail line under the value moves the lines above it up.
({Color? top, Color? title, Color? wrappedTitle, Color? figure, Color? value, Color? detail}) tallCardLevelInk(
    WidgetSize size, double fill, Color onFill,
    {bool hasDetail = false, CardLayout layout = CardLayout.automatic}) {
  final large = size == WidgetSize.large;
  Color? from(double part) => fill >= part ? onFill : null;
  if (layout == CardLayout.automatic || layout == CardLayout.left) {
    final double below = hasDetail ? (large ? 0.06 : 0.08) : 0;
    return (
      top: from(0.78),
      title: from((large ? 0.38 : 0.45) + below),
      wrappedTitle: from((large ? 0.48 : 0.54) + below),
      figure: from((large ? 0.22 : 0.28) + below),
      value: from((large ? 0.08 : 0.10) + below),
      detail: from(large ? 0.07 : 0.10),
    );
  }
  // Where the middle of each line is, up from the bottom of a card with no page title over it.
  final scale = _Scale.of(size, layout);
  final double height = large ? 308 : 201;
  final double detail = hasDetail ? scale.detail * 1.25 : 0;
  final double state = scale.state * 1.2;
  final double figure = scale.figure * 1.05;
  final double line = scale.title * 1.18;
  double bottom = kTallCardPadding.bottom;
  if (layout == CardLayout.centered) bottom = (height - scale.icon - 5 - line - figure - state - detail) / 2;
  final double overFigure = bottom + detail + state + figure;
  final double underIcon = height - kTallCardPadding.top - scale.icon;
  final (double title, double wrappedTitle) = switch (layout) {
    // Halfway between the icon and the figure.
    CardLayout.giant => ((underIcon + overFigure) / 2, (underIcon + overFigure + line) / 2),
    CardLayout.table => (underIcon - 4 - line / 2, underIcon - 4 - line / 2),
    _ => (overFigure + line / 2, overFigure + line * 1.5),
  };
  Color? at(double y) => from(y / height + 0.02);
  return (
    // An icon behind the text is as tall as the text's part of the card: its colour changes when most of it is covered.
    top: layout == CardLayout.behind ? from(0.8) : from(0.78),
    title: at(title),
    wrappedTitle: at(wrappedTitle),
    figure: at(bottom + detail + state + figure / 2),
    value: at(bottom + detail + state / 2),
    detail: at(bottom + detail / 2),
  );
}

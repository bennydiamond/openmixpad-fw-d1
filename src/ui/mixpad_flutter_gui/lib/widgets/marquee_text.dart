import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Scrolls [text] forward across its available width and resets to the initial
/// position when [active] is true and [text] overflows horizontally.
///
/// When [maxShrinkFactor] < 1.0 (e.g. `0.8` for large display headlines), tries
/// scaling the font size down by up to that factor so the string fits on a
/// single line without wrapping; if even [maxShrinkFactor] overflows, keeps
/// the base font size and scrolls.
class MarqueeText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final bool active;
  final TextAlign textAlign;
  final double maxShrinkFactor;

  const MarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.active = true,
    this.textAlign = TextAlign.start,
    this.maxShrinkFactor = 1.0,
  }) : assert(maxShrinkFactor > 0.0 && maxShrinkFactor <= 1.0);

  /// Only for tests: gives the `TextPainter` that decides whether the text overflows the font the test draws with. A test
  /// engine has no default font of the device's, so without this the decision would be made with another font than the one
  /// the text is drawn in. Null in the app, where both use the system font.
  @visibleForTesting
  static TextStyle Function(TextStyle style)? measureStyleHook;

  /// The painter of [text] as a `Text` with [style] draws it here, not laid out yet; the caller disposes it.
  static TextPainter painterFor(BuildContext context, String text, TextStyle style, {int maxLines = 1}) {
    final base = DefaultTextStyle.of(context).style.merge(style);
    return TextPainter(
      text: TextSpan(text: text, style: measureStyleHook?.call(base) ?? base),
      maxLines: maxLines,
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    );
  }

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> with SingleTickerProviderStateMixin {
  static const int _startPauseMs = 1000;
  static const int _endPauseMs = 1000;
  static const double _scrollPxPerSec = 36.0;

  AnimationController? _ctrl;
  double _overflow = 0;
  int _scrollMs = 400;
  int _totalMs = _startPauseMs + 400 + _endPauseMs;
  // How much wider the text really is than the space it is drawn in, read from the drawn paragraph. The measure above is of
  // a bare style; the drawn text also takes the theme's font, which can be wider, and a label measured as fitting was then
  // cut off with an ellipsis and never scrolled.
  double _renderedOverflow = 0;
  final GlobalKey _textKey = GlobalKey();

  @override
  void didUpdateWidget(covariant MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.style != widget.style ||
        oldWidget.maxShrinkFactor != widget.maxShrinkFactor) {
      _renderedOverflow = 0;
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  void _syncAnimation(double overflow) {
    final shouldAnimate = widget.active && overflow > 1.0;
    if (!shouldAnimate) {
      if (_ctrl != null && _ctrl!.isAnimating) {
        _ctrl!.stop();
        _ctrl!.value = 0;
      }
      _overflow = 0;
      return;
    }
    final int scrollMs = (overflow / _scrollPxPerSec * 1000).round().clamp(400, 600000);
    final int targetMs = _startPauseMs + scrollMs + _endPauseMs;
    _overflow = overflow;
    _scrollMs = scrollMs;
    _totalMs = targetMs;
    _ctrl ??= AnimationController(vsync: this, duration: Duration(milliseconds: targetMs));
    if (_ctrl!.duration?.inMilliseconds != targetMs) {
      _ctrl!.duration = Duration(milliseconds: targetMs);
    }
    if (!_ctrl!.isAnimating) {
      _ctrl!.repeat();
    }
  }

  /// Reads the drawn paragraph: if the text needs more width than it was given, remember by how much and scroll.
  void _checkDrawn() {
    if (!mounted) return;
    RenderParagraph? find(RenderObject? o) {
      if (o is RenderParagraph) return o;
      RenderParagraph? found;
      o?.visitChildren((c) => found ??= find(c));
      return found;
    }

    final p = find(_textKey.currentContext?.findRenderObject());
    if (p == null || !p.hasSize) return;
    final needed = p.getMaxIntrinsicWidth(double.infinity) - p.size.width;
    final next = needed > 1.0 ? needed : 0.0;
    if ((next - _renderedOverflow).abs() > 0.5) setState(() => _renderedOverflow = next);
  }

  /// How far the text has moved, in logical pixels, on a quarter of a device pixel: the finest position Skia draws a glyph
  /// at. Its text cache keeps an entry for every other fraction and searches them all each frame.
  double _scrolled(double devicePixelRatio) {
    final steps = 4 * devicePixelRatio;
    return (_offsetProgress(_ctrl!.value) * _overflow * steps).roundToDouble() / steps;
  }

  double _offsetProgress(double t) {
    final double ms = t * _totalMs;
    if (ms < _startPauseMs) return 0.0;
    final double scrolled = ms - _startPauseMs;
    if (scrolled < _scrollMs) return scrolled / _scrollMs;
    return 1.0;
  }

  TextPainter _measure(BuildContext context, TextStyle style, TextScaler scaler) {
    final base = widget.maxShrinkFactor < 1.0 ? DefaultTextStyle.of(context).style.merge(style) : style;
    return TextPainter(
      text: TextSpan(text: widget.text, style: MarqueeText.measureStyleHook?.call(base) ?? base),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
  }

  ({TextStyle style, TextPainter painter, double rawOverflow}) _fitOrMeasure(
      BuildContext context, double maxWidth, TextScaler scaler) {
    final baseTp = _measure(context, widget.style, scaler);
    final baseOverflow = baseTp.width - maxWidth;
    final baseFontSize = widget.style.fontSize;
    if (baseOverflow <= 1.0 || widget.maxShrinkFactor >= 1.0 || baseFontSize == null || baseFontSize <= 0) {
      return (style: widget.style, painter: baseTp, rawOverflow: baseOverflow);
    }
    final minSize = baseFontSize * widget.maxShrinkFactor;
    final minTp = _measure(context, widget.style.copyWith(fontSize: minSize), scaler);
    if (minTp.width > maxWidth) {
      // Needs more than maxShrinkFactor reduction: keep base size and scroll.
      return (style: widget.style, painter: baseTp, rawOverflow: baseOverflow);
    }
    double lo = minSize;
    double hi = baseFontSize;
    for (int i = 0; i < 8; i++) {
      final mid = (lo + hi) * 0.5;
      final midTp = _measure(context, widget.style.copyWith(fontSize: mid), scaler);
      if (midTp.width <= maxWidth) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final fittedStyle = widget.style.copyWith(fontSize: lo);
    final fittedTp = _measure(context, fittedStyle, scaler);
    return (style: fittedStyle, painter: fittedTp, rawOverflow: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth || constraints.maxWidth <= 0) {
          return Text(
            widget.text,
            style: widget.style,
            textAlign: widget.textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }
        final fit = _fitOrMeasure(context, constraints.maxWidth, MediaQuery.textScalerOf(context));
        final rawOverflow = fit.rawOverflow;
        final measured = rawOverflow > 1.0 ? (rawOverflow + 12.0) : 0.0;
        final overflow = measured > 0 ? measured : (_renderedOverflow > 1.0 ? _renderedOverflow + 12.0 : 0.0);
        _syncAnimation(overflow);

        if (!widget.active || overflow <= 1.0 || _ctrl == null) {
          if (widget.active) WidgetsBinding.instance.addPostFrameCallback((_) => _checkDrawn());
          return SizedBox(
            width: double.infinity,
            child: Text(
              widget.text,
              key: _textKey,
              style: fit.style,
              textAlign: widget.textAlign,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          );
        }

        final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
        return SizedBox(
          width: constraints.maxWidth,
          height: fit.painter.height,
          child: Flow.unwrapped(
            delegate: _ScrollDelegate(_ctrl!, () => _scrolled(devicePixelRatio)),
            children: [
              Text(
                widget.text,
                style: fit.style,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Moves the text when it is painted, without a rebuild: a widget rebuilt under a [LayoutBuilder] makes it lay out again,
/// with everything around it, on every frame.
class _ScrollDelegate extends FlowDelegate {
  final double Function() scrolled;

  _ScrollDelegate(Listenable animation, this.scrolled) : super(repaint: animation);

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tightFor(height: constraints.maxHeight);

  @override
  void paintChildren(FlowPaintingContext context) =>
      context.paintChild(0, transform: Matrix4.translationValues(-scrolled(), 0, 0));

  @override
  bool shouldRepaint(_ScrollDelegate oldDelegate) => true;
}

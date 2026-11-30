import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Scrolls [text] forward across its available width and resets to the initial
/// position when [active] is true and [text] overflows horizontally.
class MarqueeText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final bool active;
  final TextAlign textAlign;

  const MarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.active = true,
    this.textAlign = TextAlign.start,
  });

  /// Only for tests: gives the `TextPainter` that decides whether the text overflows the font the test draws with. A test
  /// engine has no default font of the device's, so without this the decision would be made with another font than the one
  /// the text is drawn in. Null in the app, where both use the system font.
  @visibleForTesting
  static TextStyle Function(TextStyle style)? measureStyleHook;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> with SingleTickerProviderStateMixin {
  AnimationController? _ctrl;
  double _overflow = 0;
  // How much wider the text really is than the space it is drawn in, read from the drawn paragraph. The measure above is of
  // a bare style; the drawn text also takes the theme's font, which can be wider, and a label measured as fitting was then
  // cut off with an ellipsis and never scrolled.
  double _renderedOverflow = 0;
  final GlobalKey _textKey = GlobalKey();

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
    final int targetMs = (2400 + overflow * 28).round().clamp(2600, 7500);
    _overflow = overflow;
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

  double _offsetProgress(double t) {
    // 0.00..0.18: pause at start; 0.18..0.82: scroll forward; 0.82..0.98: pause at end; 0.98..1.00: reset to 0.
    if (t < 0.18) return 0.0;
    if (t < 0.82) return (t - 0.18) / (0.82 - 0.18);
    if (t < 0.98) return 1.0;
    return 0.0;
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
        final tp = TextPainter(
          text: TextSpan(text: widget.text, style: MarqueeText.measureStyleHook?.call(widget.style) ?? widget.style),
          maxLines: 1,
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final rawOverflow = tp.width - constraints.maxWidth;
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
              style: widget.style,
              textAlign: widget.textAlign,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          );
        }

        return ClipRect(
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: constraints.maxWidth,
            height: tp.height,
            child: OverflowBox(
              minWidth: 0,
              maxWidth: double.infinity,
              alignment: Alignment.centerLeft,
              child: AnimatedBuilder(
                animation: _ctrl!,
                builder: (context, child) {
                  return Transform.translate(
                    offset: Offset(-_offsetProgress(_ctrl!.value) * _overflow, 0),
                    child: child,
                  );
                },
                child: Text(
                  widget.text,
                  style: widget.style,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}


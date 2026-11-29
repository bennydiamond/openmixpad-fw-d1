import 'package:flutter/material.dart';

enum DimmerSliderStyle {
  solid,
  slattedTilt,
}

class VerticalDimmerSlider extends StatefulWidget {
  final double value; // 0.0 to 1.0
  final bool isPowered;
  final Color accentColor;
  final DimmerSliderStyle style;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final ValueChanged<bool>? onDragStateChanged;

  const VerticalDimmerSlider({
    Key? key,
    required this.value,
    this.isPowered = true,
    this.accentColor = const Color(0xFFFF9500),
    this.style = DimmerSliderStyle.solid,
    required this.onChanged,
    this.onChangeEnd,
    this.onDragStateChanged,
  }) : super(key: key);

  @override
  State<VerticalDimmerSlider> createState() => _VerticalDimmerSliderState();
}

class _VerticalDimmerSliderState extends State<VerticalDimmerSlider> {
  late double _currentVal;

  @override
  void initState() {
    super.initState();
    _currentVal = widget.value.clamp(0.01, 1.0);
  }

  @override
  void didUpdateWidget(VerticalDimmerSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      _currentVal = widget.value.clamp(0.01, 1.0);
    }
  }

  void _handleTouch(double localY, double totalHeight) {
    const double knobHeight = 26.0;
    final double travel = totalHeight - knobHeight;
    if (travel <= 0) return;

    final double fingerPos = (localY - (knobHeight / 2)).clamp(0.0, travel);
    final double progress = (1.0 - (fingerPos / travel)).clamp(0.01, 1.0);

    if ((_currentVal - progress).abs() < 0.001) return;

    setState(() {
      _currentVal = progress;
    });
    widget.onChanged(progress);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double sliderHeight = constraints.maxHeight.isFinite && constraints.maxHeight > 0
            ? constraints.maxHeight
            : 215.0;
        const double touchWidth = 100.0;

        return RepaintBoundary(
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) {
              widget.onDragStateChanged?.call(true);
              _handleTouch(e.localPosition.dy, sliderHeight);
            },
            onPointerMove: (e) {
              _handleTouch(e.localPosition.dy, sliderHeight);
            },
            onPointerUp: (e) {
              _handleTouch(e.localPosition.dy, sliderHeight);
              widget.onChangeEnd?.call(_currentVal);
              widget.onDragStateChanged?.call(false);
            },
            onPointerCancel: (_) {
              widget.onDragStateChanged?.call(false);
            },
            child: SizedBox(
              width: touchWidth,
              height: sliderHeight,
              child: CustomPaint(
                painter: _DimmerSliderPainter(
                  value: _currentVal,
                  isPowered: widget.isPowered,
                  accentColor: widget.accentColor,
                  style: widget.style,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DimmerSliderPainter extends CustomPainter {
  final double value;
  final bool isPowered;
  final Color accentColor;
  final DimmerSliderStyle style;

  _DimmerSliderPainter({
    required this.value,
    required this.isPowered,
    this.accentColor = const Color(0xFFFF9500),
    this.style = DimmerSliderStyle.solid,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const double trackWidth = 68.0;
    const double knobWidth = 78.0;
    const double knobHeight = 26.0;
    final double maxTravel = size.height - knobHeight;
    final double trackLeft = (size.width - trackWidth) / 2;
    final double knobLeft = (size.width - knobWidth) / 2;
    final double knobY = size.height - knobHeight - (value * maxTravel);

    final trackRect = Rect.fromLTWH(trackLeft, 0, trackWidth, size.height);
    final trackRRect = RRect.fromRectAndRadius(trackRect, const Radius.circular(10.0));

    // 1. Draw track backdrop
    final bgPaint = Paint()..color = const Color(0xFF161618);
    canvas.drawRRect(trackRRect, bgPaint);

    // 2. Draw track fill (solid gradient or venetian-blind slats for tilt)
    final double fillTop = knobY + (knobHeight / 2);
    final bool isDefaultAccent = accentColor == const Color(0xFFFF9500);
    final Color topActive = isDefaultAccent
        ? const Color(0xFFFFB340)
        : (Color.lerp(accentColor, Colors.white, 0.25) ?? accentColor);

    if (style == DimmerSliderStyle.slattedTilt) {
      final RRect innerRRect = trackRRect.deflate(1.5);
      final double innerHeight = (size.height - 3.0).clamp(1.0, double.infinity);
      final Color slatBase = isPowered
          ? accentColor
          : (Color.lerp(const Color(0xFF161618), accentColor, 0.72) ?? accentColor);
      final Color slatTop = isPowered
          ? topActive
          : (Color.lerp(slatBase, Colors.white, 0.14) ?? slatBase);
      const double slatPitch = 9.0;

      canvas.save();
      canvas.clipRRect(innerRRect);
      for (double y = 1.5; y < size.height - 1.5; y += slatPitch) {
        // Progressive venetian-blind slats: thin at top (almost no backdrop color),
        // nearly solid at bottom (almost completely filled).
        final double t = (((y + slatPitch / 2.0) - 1.5) / innerHeight).clamp(0.0, 1.0);
        final double slatHeight = slatPitch * (0.14 + (t * 0.74));
        final double bandTop = y + (slatPitch - slatHeight) / 2.0;
        final slatRect = Rect.fromLTWH(trackLeft + 1.5, bandTop, trackWidth - 3.0, slatHeight);
        final slatPaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [slatTop, slatBase],
          ).createShader(slatRect);
        canvas.drawRect(slatRect, slatPaint);
      }
      canvas.restore();
    } else {
      final double fillHeight = size.height - fillTop - 1.5;
      if (fillHeight > 0) {
        final fillRect = Rect.fromLTWH(trackLeft + 1.5, fillTop, trackWidth - 3.0, fillHeight);
        final fillRRect = RRect.fromRectAndCorners(
          fillRect,
          bottomLeft: const Radius.circular(8.5),
          bottomRight: const Radius.circular(8.5),
          topLeft: fillHeight >= (size.height - 15.0) ? const Radius.circular(8.5) : Radius.zero,
          topRight: fillHeight >= (size.height - 15.0) ? const Radius.circular(8.5) : Radius.zero,
        );
        final List<Color> gradColors = isPowered
            ? [accentColor, topActive]
            : (isDefaultAccent
                ? const [Color(0xFF422F15), Color(0xFF5E421C)]
                : [
                    Color.lerp(const Color(0xFF161618), accentColor, 0.22) ?? const Color(0xFF422F15),
                    Color.lerp(const Color(0xFF161618), accentColor, 0.32) ?? const Color(0xFF5E421C),
                  ]);
        final fillGradient = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: gradColors,
        );
        final fillPaint = Paint()..shader = fillGradient.createShader(fillRect);
        canvas.drawRRect(fillRRect, fillPaint);
      }
    }

    // 3. Track border
    final borderPaint = Paint()
      ..color = const Color(0xFF33333A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRRect(trackRRect, borderPaint);

    // 4. Draw mixing console style fader knob (crisp GPU-native dual shadow, zero blur convolution)
    final knobRect = Rect.fromLTWH(knobLeft, knobY, knobWidth, knobHeight);
    final knobRRect = RRect.fromRectAndRadius(knobRect, const Radius.circular(6.0));

    // Layered drop shadow (no CPU mask-filter convolution)
    canvas.drawRRect(
      knobRRect.shift(const Offset(0, 2.5)),
      Paint()..color = const Color(0x38000000),
    );
    canvas.drawRRect(
      knobRRect.shift(const Offset(0, 1.2)),
      Paint()..color = const Color(0x44000000),
    );

    // Knob metallic body
    final knobGradient = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0xFFFFFFFF),
        Color(0xFFE8E8ED),
        Color(0xFFCCCCCC),
      ],
      stops: [0.0, 0.45, 1.0],
    );
    final knobPaint = Paint()..shader = knobGradient.createShader(knobRect);
    canvas.drawRRect(knobRRect, knobPaint);

    // Knob border
    final knobBorderPaint = Paint()
      ..color = const Color(0xFF888890)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawRRect(knobRRect, knobBorderPaint);

    // 5. Recessed center horizontal fader indicator groove
    const double grooveWidth = 28.0;
    const double grooveHeight = 3.0;
    final double grooveLeft = (size.width - grooveWidth) / 2;
    final double grooveTop = knobY + (knobHeight - grooveHeight) / 2;
    final grooveRRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(grooveLeft, grooveTop, grooveWidth, grooveHeight),
      const Radius.circular(1.5),
    );
    final groovePaint = Paint()..color = const Color(0xFF1E1E22);
    canvas.drawRRect(grooveRRect, groovePaint);
  }

  @override
  bool shouldRepaint(_DimmerSliderPainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.isPowered != isPowered ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.style != style;
  }
}

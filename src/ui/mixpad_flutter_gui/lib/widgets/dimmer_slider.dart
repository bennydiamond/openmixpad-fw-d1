import 'package:flutter/material.dart';

import 'package:flutter/material.dart';

class VerticalDimmerSlider extends StatefulWidget {
  final double value; // 0.0 to 1.0
  final bool isPowered;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final ValueChanged<bool>? onDragStateChanged;

  const VerticalDimmerSlider({
    Key? key,
    required this.value,
    this.isPowered = true,
    required this.onChanged,
    this.onChangeEnd,
    this.onDragStateChanged,
  }) : super(key: key);

  @override
  State<VerticalDimmerSlider> createState() => _VerticalDimmerSliderState();
}

class _VerticalDimmerSliderState extends State<VerticalDimmerSlider> {
  late double _currentVal;
  final GlobalKey _sliderKey = GlobalKey();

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

  void _updateFromGlobalPosition(Offset globalPos, double maxHeight) {
    final renderBox = _sliderKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;

    final localPos = renderBox.globalToLocal(globalPos);
    if (maxHeight <= 0) return;

    const double knobHeight = 26.0;
    final double travel = maxHeight - knobHeight;
    if (travel <= 0) return;

    final double fingerPos = (localPos.dy - (knobHeight / 2)).clamp(0.0, travel);
    final double progress = (1.0 - (fingerPos / travel)).clamp(0.01, 1.0);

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
        const double trackWidth = 68.0;
        const double knobWidth = 78.0; // Protrudes 5.0px on each lateral side
        const double knobHeight = 26.0;
        final double maxTravel = sliderHeight - knobHeight;
        final double knobBottom = (_currentVal * maxTravel).clamp(0.0, maxTravel);

        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            widget.onDragStateChanged?.call(true);
            _updateFromGlobalPosition(e.position, sliderHeight);
          },
          onPointerMove: (e) {
            _updateFromGlobalPosition(e.position, sliderHeight);
          },
          onPointerUp: (e) {
            _updateFromGlobalPosition(e.position, sliderHeight);
            widget.onChangeEnd?.call(_currentVal);
            widget.onDragStateChanged?.call(false);
          },
          onPointerCancel: (_) {
            widget.onDragStateChanged?.call(false);
          },
          child: SizedBox(
            key: _sliderKey,
            width: knobWidth + 20.0, // Generous hit-test zone for fat fingers
            height: sliderHeight,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.bottomCenter,
              children: [
                // 1. Slider Track Backdrop
                Container(
                  width: trackWidth,
                  height: sliderHeight,
                  decoration: BoxDecoration(
                    color: const Color(0xFF161618),
                    borderRadius: BorderRadius.circular(10.0),
                    border: Border.all(color: const Color(0xFF33333A), width: 1.5),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.5),
                        blurRadius: 6,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8.5),
                    child: Stack(
                      alignment: Alignment.bottomCenter,
                      children: [
                        // Center track groove
                        Center(
                          child: Container(
                            width: 3.0,
                            height: sliderHeight,
                            color: Colors.black.withOpacity(0.35),
                          ),
                        ),
                        // Filled yellowish/amber track
                        FractionallySizedBox(
                          heightFactor: _currentVal,
                          widthFactor: 1.0,
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: widget.isPowered
                                    ? const [Color(0xFFFF9500), Color(0xFFFFB340)]
                                    : const [Color(0xFF422F15), Color(0xFF5E421C)],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // 2. Sound Mixing Console Style Fader Knob (Overhangs backdrop)
                Positioned(
                  bottom: knobBottom,
                  child: Container(
                    width: knobWidth,
                    height: knobHeight,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0xFFFFFFFF),
                          Color(0xFFE8E8ED),
                          Color(0xFFCCCCCC),
                        ],
                        stops: [0.0, 0.45, 1.0],
                      ),
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(color: const Color(0xFF888890), width: 1.2),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.55),
                          blurRadius: 6,
                          offset: const Offset(0, 3),
                        ),
                        BoxShadow(
                          color: Colors.black.withOpacity(0.2),
                          blurRadius: 2,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                    child: Center(
                      // Recessed center horizontal fader indicator groove
                      child: Container(
                        width: 28.0,
                        height: 3.0,
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E1E22),
                          borderRadius: BorderRadius.circular(1.5),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

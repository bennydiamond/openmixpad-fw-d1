import 'package:flutter/material.dart';

class VerticalDimmerSlider extends StatefulWidget {
  final double value; // 0.0 to 1.0
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final ValueChanged<bool>? onDragStateChanged;

  const VerticalDimmerSlider({
    Key? key,
    required this.value,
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
    _currentVal = widget.value.clamp(0.0, 1.0);
  }

  @override
  void didUpdateWidget(VerticalDimmerSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      _currentVal = widget.value.clamp(0.0, 1.0);
    }
  }

  void _updateFromGlobalPosition(Offset globalPos) {
    final renderBox = _sliderKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;

    final localPos = renderBox.globalToLocal(globalPos);
    final maxHeight = renderBox.size.height;
    if (maxHeight <= 0) return;

    // localY == 0 is top (1.0), localY == maxHeight is bottom (0.0)
    final progress = (1.0 - (localPos.dy / maxHeight)).clamp(0.0, 1.0);
    setState(() {
      _currentVal = progress;
    });
    widget.onChanged(progress);
  }

  @override
  Widget build(BuildContext context) {
    const double sliderWidth = 52.0;
    const double sliderHeight = 180.0;

    // Use raw Listener for ZERO input delay (bypasses gesture arena timeouts and slop)
    return Listener(
      onPointerDown: (e) {
        widget.onDragStateChanged?.call(true);
        _updateFromGlobalPosition(e.position);
      },
      onPointerMove: (e) {
        _updateFromGlobalPosition(e.position);
      },
      onPointerUp: (e) {
        _updateFromGlobalPosition(e.position);
        widget.onChangeEnd?.call(_currentVal);
        widget.onDragStateChanged?.call(false);
      },
      onPointerCancel: (_) {
        widget.onDragStateChanged?.call(false);
      },
      child: Container(
        key: _sliderKey,
        width: sliderWidth,
        height: sliderHeight,
        decoration: BoxDecoration(
          color: const Color(0xFF1E1E1E),
          borderRadius: BorderRadius.circular(26.0),
          border: Border.all(color: const Color(0xFF383838), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.5),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24.0),
          child: Stack(
            alignment: Alignment.bottomCenter,
            children: [
              // Filled amber track from bottom up
              FractionallySizedBox(
                heightFactor: _currentVal,
                widthFactor: 1.0,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [Color(0xFFFF9500), Color(0xFFFFB340)],
                    ),
                  ),
                ),
              ),
              // Thumb indicator pill
              Positioned(
                bottom: (_currentVal * (sliderHeight - 44.0)).clamp(0.0, sliderHeight - 44.0),
                child: Container(
                  width: 44.0,
                  height: 18.0,
                  margin: const EdgeInsets.symmetric(horizontal: 4.0),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(9.0),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.35),
                        blurRadius: 4,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Container(
                      width: 14.0,
                      height: 3.0,
                      decoration: BoxDecoration(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(1.5),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

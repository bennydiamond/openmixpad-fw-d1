import 'package:flutter/material.dart';

/// The single big on/off button that replaces the power button + slider when the device is in
/// switch mode.
///
/// It takes 9/10 of the available width and about 1/3 of the available height, with the same
/// colours and tap behaviour as the dimmer page's power button: it reacts on pointer down, not
/// on release. It deliberately draws no blurred shadow; the dimmer button pre-renders its glow
/// because re-blurring every frame is too expensive on this GPU, and this button needs no glow
/// to show its state (orange when on, dark when off).
class SwitchModeButton extends StatelessWidget {
  final bool isPowered;
  final VoidCallback onToggle;

  const SwitchModeButton({
    Key? key,
    required this.isPowered,
    required this.onToggle,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth * 0.9;
        final height = constraints.maxHeight * 0.33;

        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => onToggle(),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: isPowered ? const Color(0xFFFF9500) : const Color(0xFF222226),
              borderRadius: BorderRadius.circular(16.0),
              border: Border.all(
                color: isPowered ? const Color(0xFFFFB340) : const Color(0xFF38383F),
                width: 2.0,
              ),
            ),
            child: Center(
              child: Icon(
                Icons.power_settings_new,
                color: isPowered ? Colors.black : Colors.white,
                size: height * 0.5,
              ),
            ),
          ),
        );
      },
    );
  }
}

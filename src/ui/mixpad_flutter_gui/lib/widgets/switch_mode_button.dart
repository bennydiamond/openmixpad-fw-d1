import 'package:flutter/material.dart';
import 'svg_icon.dart';
import 'tile_slot_view.dart';

/// The single big on/off button that replaces the power button + slider when the device is in
/// switch mode.
///
/// It takes 9/10 of the available width and about 1/3 of the available height, with the same
/// colours and tap behaviour as the dimmer page's power button: it toggles on tap so horizontal
/// page swipes reject the press. It deliberately draws no blurred shadow; the dimmer button pre-renders its glow
/// because re-blurring every frame is too expensive on this GPU, and this button needs no glow
/// to show its state (orange when on, dark when off).
///
/// [label] is the light's name, drawn under the power icon like the name on the dimmer page's power button; with no label
/// the button shows the icon alone.
class SwitchModeButton extends StatelessWidget {
  final bool isPowered;
  final VoidCallback onToggle;
  final String label;
  final String iconSvgPath;
  final bool fillParent;
  final Color accentColor;

  const SwitchModeButton({
    Key? key,
    required this.isPowered,
    required this.onToggle,
    this.label = '',
    this.iconSvgPath = '',
    this.fillParent = false,
    this.accentColor = const Color(0xFFFF9500),
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final Color activeBorder = accentColor == const Color(0xFFFF9500)
        ? const Color(0xFFFFB340)
        : (Color.lerp(accentColor, Colors.white, 0.25) ?? accentColor);
    final Color fg = isPowered ? TileSlotPage.contrastForegroundFor(accentColor) : Colors.white;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = fillParent ? constraints.maxWidth : constraints.maxWidth * 0.9;
        final height = fillParent ? constraints.maxHeight : constraints.maxHeight * 0.33;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: isPowered ? accentColor : const Color(0xFF222226),
              borderRadius: BorderRadius.circular(16.0),
              border: Border.all(
                color: isPowered ? activeBorder : const Color(0xFF38383F),
                width: 2.0,
              ),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  LightIcon(
                    iconSvgPath: iconSvgPath,
                    color: fg,
                    size: label.isEmpty ? height * 0.5 : height * 0.36,
                  ),
                  if (label.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8.0),
                      child: Text(
                        label,
                        style: TextStyle(
                          color: fg,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

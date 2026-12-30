import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import 'card_frame.dart';
import 'card_layout.dart';
import 'small_card.dart';
import 'svg_icon.dart';
import 'tall_card.dart';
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
///
/// As a widget of a page it has a [size], and a layout chosen for it (`CardLayoutScope`) draws the icon, the name and the
/// state as any other card does.
class SwitchModeButton extends StatelessWidget {
  final bool isPowered;
  final VoidCallback onToggle;
  final String label;
  final String iconSvgPath;
  final bool fillParent;
  final Color accentColor;
  final WidgetSize? size;

  const SwitchModeButton({
    Key? key,
    required this.isPowered,
    required this.onToggle,
    this.label = '',
    this.iconSvgPath = '',
    this.fillParent = false,
    this.accentColor = const Color(0xFFFF9500),
    this.size,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final Color activeBorder = accentColor == const Color(0xFFFF9500)
        ? const Color(0xFFFFB340)
        : (Color.lerp(accentColor, Colors.white, 0.25) ?? accentColor);
    final Color fg = isPowered ? TileSlotPage.contrastForegroundFor(accentColor) : Colors.white;

    final WidgetSize? chosen = CardLayoutScope.of(context) == CardLayout.automatic ? null : size;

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
            padding: chosen == null ? null : cardPadding(chosen),
            child: chosen == null ? _plain(fg, height) : _card(chosen, fg),
          ),
        );
      },
    );
  }

  Widget _plain(Color fg, double height) {
    return Center(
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
    );
  }

  Widget _card(WidgetSize size, Color fg) {
    final state = isPowered ? t('state.on') : t('state.off');
    final stateColor = isPowered ? fg : Colors.white60;
    Widget icon(double size) => LightIcon(iconSvgPath: iconSvgPath, color: fg, size: size);
    if (size == WidgetSize.small) {
      return SmallCardBody(
        icon: icon,
        hasBadge: false,
        title: label,
        titleColor: fg,
        value: SmallCardValue(state, color: stateColor),
      );
    }
    return TallCardBody(
      size: size,
      icon: icon,
      hasBadge: false,
      title: label,
      titleColor: fg,
      value: TallCardValue(state, color: stateColor),
    );
  }
}

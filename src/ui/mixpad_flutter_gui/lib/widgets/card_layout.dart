import 'package:flutter/material.dart';

import '../models/layout_config.dart';

/// How strong an icon behind the text of a card is drawn ([CardLayout.behind]).
const double kBehindIconOpacity = 0.22;

/// The layout chosen for the card under it, read by `SmallCardBody` and `TallCardBody`. Without one it is
/// [CardLayout.automatic].
class CardLayoutScope extends InheritedWidget {
  final CardLayout layout;
  const CardLayoutScope({super.key, required this.layout, required super.child});

  static CardLayout of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CardLayoutScope>()?.layout ?? CardLayout.automatic;

  @override
  bool updateShouldNotify(CardLayoutScope oldWidget) => oldWidget.layout != layout;
}

/// Under it, a picture (`MediaArt`, `PersonAvatar`) fills the space it is given, with no frame or shape of its own.
class PictureBackdropScope extends InheritedWidget {
  const PictureBackdropScope({super.key, required super.child});

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PictureBackdropScope>() != null;

  @override
  bool updateShouldNotify(PictureBackdropScope oldWidget) => false;
}

/// An icon behind the text. The alpha is in the icon's own colour (`Icon` and `LightIcon` take it from the icon theme):
/// the `Opacity` widget would cost a render pass.
class FaintIcon extends StatelessWidget {
  final Widget child;
  const FaintIcon({super.key, required this.child});

  @override
  Widget build(BuildContext context) =>
      IconTheme.merge(data: const IconThemeData(opacity: kBehindIconOpacity), child: child);
}

/// A picture behind the text, over the whole card, darker towards the bottom where the text is. Goes in a `Stack` that
/// does not clip, inside the card's [padding].
class PictureBackdrop extends StatelessWidget {
  final EdgeInsets padding;
  final Widget picture;
  const PictureBackdrop({super.key, required this.padding, required this.picture});

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: -padding.left,
      right: -padding.right,
      top: -padding.top,
      bottom: -padding.bottom,
      child: ClipRRect(
        // Inside the card's outline, whose radius is 14.
        borderRadius: BorderRadius.circular(13),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PictureBackdropScope(child: picture),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x4D0C0C10), Color(0xE60C0C10)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/widgets.dart';

/// Whether the display is asleep. `main.dart` keeps it up to date from the display state `mixpad_uid` sends and from
/// the wake and sleep taps.
final ValueNotifier<bool> displayAsleepNotifier = ValueNotifier<bool>(false);

/// Stops every animation in [child] while the display is asleep ([TickerMode] off), and lets them go on when it wakes.
///
/// Asleep, the page is under a black veil and the backlight is off, yet a running animation (a scrolling title, a
/// spinning fan, a weather icon) still asks for every frame, which is then built, rasterised and flipped for nothing.
/// A paused animation keeps its state and jumps to where it would be when it resumes. Leave out what is meant to show
/// on a sleeping screen: the voice overlay, the BLE identify overlay and the LCD deghoster.
class PauseWhileAsleep extends StatelessWidget {
  final Widget child;

  const PauseWhileAsleep({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: displayAsleepNotifier,
      builder: (context, asleep, child) => TickerMode(enabled: !asleep, child: child!),
      child: child,
    );
  }
}

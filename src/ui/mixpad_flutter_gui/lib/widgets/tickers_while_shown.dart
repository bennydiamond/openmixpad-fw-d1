import 'dart:async';

import 'package:flutter/widgets.dart';

/// Runs the animations in [child] ([TickerMode] on) while [shown], and for [slideOut] after it stops being shown, so a
/// panel keeps moving while it slides away; then stops them until it is shown again. A stopped animation keeps its
/// state and goes on from where it would be when the panel opens again.
class TickersWhileShown extends StatefulWidget {
  final bool shown;
  final Duration slideOut;
  final Widget child;

  const TickersWhileShown({super.key, required this.shown, required this.slideOut, required this.child});

  @override
  State<TickersWhileShown> createState() => _TickersWhileShownState();
}

class _TickersWhileShownState extends State<TickersWhileShown> {
  late bool _enabled = widget.shown;
  Timer? _stop;

  @override
  void didUpdateWidget(covariant TickersWhileShown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shown) {
      _stop?.cancel();
      _stop = null;
      _enabled = true;
    } else if (oldWidget.shown) {
      _stop?.cancel();
      _stop = Timer(widget.slideOut, () {
        if (mounted) setState(() => _enabled = false);
      });
    }
  }

  @override
  void dispose() {
    _stop?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TickerMode(enabled: _enabled, child: widget.child);
}

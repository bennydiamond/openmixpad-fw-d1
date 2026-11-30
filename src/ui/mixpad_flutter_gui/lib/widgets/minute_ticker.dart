import 'dart:async';
import 'package:flutter/widgets.dart';

/// Builds [builder] again once a minute, for text that counts time ("5 minutes ago"): a card draws it when it is built,
/// so without this it stays as it was until something else rebuilds the card. One timer for the card, never one per
/// frame, and it stops with the card.
class MinuteTicker extends StatefulWidget {
  final WidgetBuilder builder;
  final Duration period;

  const MinuteTicker({super.key, required this.builder, this.period = const Duration(minutes: 1)});

  @override
  State<MinuteTicker> createState() => _MinuteTickerState();
}

class _MinuteTickerState extends State<MinuteTicker> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.period, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

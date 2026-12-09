import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Lightweight state-driven icon motion presets.
///
/// Uses only GPU matrix transforms (`RotationTransition`, `Transform.scale`,
/// `Transform.translate`) inside a `RepaintBoundary` — never `Opacity` or
/// `saveLayer` — and disposes/stops the ticker when [motion] is `null`.
enum IconMotion {
  /// Gentle breathing scale (1.0 .. 1.14 .. 1.0) for active states.
  pulse,

  /// Faster, deeper attention pulse (1.0 .. 1.22 .. 1.0) for alarm/error/siren.
  alert,

  /// Smooth upward bob (-3 px .. 0 px) for opening transitions.
  rise,

  /// Smooth downward bob (0 px .. +3 px) for closing transitions.
  fall,

  /// Smooth horizontal glide (-2.5 px .. +2.5 px) for moving vacuums/mowers.
  sway,

  /// Continuous 360° rotation for in-progress updates.
  spin,
}

/// Animates [child] with [motion] when non-null, and renders [child] statically
/// with zero ticker cost when `motion == null`.
class StatusIconAnimator extends StatefulWidget {
  final IconMotion? motion;
  final Widget child;

  const StatusIconAnimator({
    super.key,
    required this.motion,
    required this.child,
  });

  @override
  State<StatusIconAnimator> createState() => _StatusIconAnimatorState();
}

class _StatusIconAnimatorState extends State<StatusIconAnimator> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  Duration _periodFor(IconMotion? motion) {
    switch (motion) {
      case IconMotion.alert:
        return const Duration(milliseconds: 700);
      case IconMotion.spin:
        return const Duration(milliseconds: 1400);
      case IconMotion.rise:
      case IconMotion.fall:
        return const Duration(milliseconds: 1000);
      case IconMotion.sway:
      case IconMotion.pulse:
      case null:
        return const Duration(milliseconds: 1400);
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _periodFor(widget.motion));
    if (widget.motion != null) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant StatusIconAnimator oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextPeriod = _periodFor(widget.motion);
    if (widget.motion != null) {
      if (_controller.duration != nextPeriod) {
        _controller.duration = nextPeriod;
        if (_controller.isAnimating) {
          _controller.repeat();
        }
      }
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (_controller.isAnimating) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motion = widget.motion;
    if (motion == null) return widget.child;
    if (motion == IconMotion.spin) {
      return RepaintBoundary(
        child: RotationTransition(turns: _controller, child: widget.child),
      );
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final wave = 0.5 - 0.5 * math.cos(_controller.value * 2 * math.pi);
          switch (motion) {
            case IconMotion.pulse:
              return Transform.scale(scale: 1.0 + 0.14 * wave, child: child);
            case IconMotion.alert:
              return Transform.scale(scale: 1.0 + 0.22 * wave, child: child);
            case IconMotion.rise:
              return Transform.translate(offset: Offset(0, -3.0 * wave), child: child);
            case IconMotion.fall:
              return Transform.translate(offset: Offset(0, 3.0 * wave), child: child);
            case IconMotion.sway:
              final signed = math.sin(_controller.value * 2 * math.pi);
              return Transform.translate(offset: Offset(2.5 * signed, 0), child: child);
            case IconMotion.spin:
              return child!;
          }
        },
        child: widget.child,
      ),
    );
  }
}

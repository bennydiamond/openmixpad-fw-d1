import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';

/// Session state reported by `mixpad_voiced` over D-Bus -> `mixpad_uid`.
enum VoiceSessionState {
  idle,
  disabled,
  listening,
  thinking,
  speaking;

  static VoiceSessionState fromString(String? raw) {
    switch (raw) {
      case 'listening':
        return VoiceSessionState.listening;
      case 'thinking':
        return VoiceSessionState.thinking;
      case 'speaking':
        return VoiceSessionState.speaking;
      case 'disabled':
        return VoiceSessionState.disabled;
      default:
        return VoiceSessionState.idle;
    }
  }

  bool get isActive =>
      this == VoiceSessionState.listening ||
      this == VoiceSessionState.thinking ||
      this == VoiceSessionState.speaking;
}

/// Foreground visualizer style configured via `voice.visualizer`.
enum VoiceVisualizerStyle {
  soundwave,
  pulseOrb,
  horizonRibbon,
  minimalPill;

  static VoiceVisualizerStyle fromString(String? raw) {
    switch (raw) {
      case 'pulse_orb':
        return VoiceVisualizerStyle.pulseOrb;
      case 'horizon_ribbon':
        return VoiceVisualizerStyle.horizonRibbon;
      case 'minimal_pill':
        return VoiceVisualizerStyle.minimalPill;
      default:
        return VoiceVisualizerStyle.soundwave;
    }
  }
}

/// Voice-reactive foreground overlay for MixPad D1 (170x320 portrait).
///
/// Uses a single `AnimationController` only while [isVisible] is true, and
/// renders via `CustomPainter` inside a `RepaintBoundary` with no `Opacity`
/// widgets or blur shaders for Mali-G31 performance.
class VoiceReactiveOverlay extends StatefulWidget {
  const VoiceReactiveOverlay({
    super.key,
    required this.sessionState,
    this.amplitudeRms = 0.0,
    this.amplitudeListenable,
    required this.style,
    this.reactiveScreen = true,
    this.suppressedByNightMode = false,
    this.listeningLabel,
    this.thinkingLabel,
    this.speakingLabel,
  });

  final VoiceSessionState sessionState;
  final double amplitudeRms;
  final ValueListenable<double>? amplitudeListenable;
  final VoiceVisualizerStyle style;
  final bool reactiveScreen;
  final bool suppressedByNightMode;
  final String? listeningLabel;
  final String? thinkingLabel;
  final String? speakingLabel;

  bool get isVisible =>
      reactiveScreen && !suppressedByNightMode && sessionState.isActive;

  @override
  State<VoiceReactiveOverlay> createState() => _VoiceReactiveOverlayState();
}

class _VoiceReactiveOverlayState extends State<VoiceReactiveOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  double _smoothedAmp = 0.0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..addListener(_onTick);
    _smoothedAmp = _boostAmplitude(
      widget.amplitudeListenable?.value ?? widget.amplitudeRms,
    );
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant VoiceReactiveOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  void _syncTicker() {
    if (widget.isVisible) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (_controller.isAnimating) {
      _controller.stop();
      _smoothedAmp = 0.0;
    }
  }

  static double _boostAmplitude(double raw) {
    final gated = (raw - 0.004).clamp(0.0, 1.0);
    if (gated <= 0.0) return 0.0;
    return (math.log(1.0 + gated * 140.0) / math.log(141.0)).clamp(0.0, 1.0);
  }

  void _onTick() {
    final raw = widget.amplitudeListenable?.value ?? widget.amplitudeRms;
    final target = _boostAmplitude(raw);
    final alpha = target > _smoothedAmp ? 0.45 : 0.24;
    _smoothedAmp = _smoothedAmp + (target - _smoothedAmp) * alpha;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Color _accentForState() {
    switch (widget.sessionState) {
      case VoiceSessionState.listening:
        return const Color(0xFF38BDF8);
      case VoiceSessionState.thinking:
        return const Color(0xFF818CF8);
      case VoiceSessionState.speaking:
        return const Color(0xFF34D399);
      case VoiceSessionState.idle:
      case VoiceSessionState.disabled:
        return const Color(0xFF64748B);
    }
  }

  String _labelForState() {
    switch (widget.sessionState) {
      case VoiceSessionState.listening:
        return widget.listeningLabel ?? t('voice.listening');
      case VoiceSessionState.thinking:
        return widget.thinkingLabel ?? t('voice.thinking');
      case VoiceSessionState.speaking:
        return widget.speakingLabel ?? t('voice.speaking');
      case VoiceSessionState.idle:
      case VoiceSessionState.disabled:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isVisible) {
      return const SizedBox.shrink();
    }

    final accent = _accentForState();
    final label = _labelForState();

    if (widget.style == VoiceVisualizerStyle.minimalPill) {
      return Positioned(
        top: 10,
        left: 14,
        right: 14,
        child: IgnorePointer(
          child: RepaintBoundary(
            key: const Key('voice_overlay_minimal_pill'),
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: const Color(0xEB0F172A),
                borderRadius: BorderRadius.circular(17),
                border: Border.all(
                  color: accent.withValues(alpha: 0.7),
                  width: 1.2,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 24,
                    height: 16,
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (_, __) => CustomPaint(
                        painter: _MiniPillPainter(
                          phase: _controller.value,
                          amplitude: _smoothedAmp,
                          color: accent,
                          state: widget.sessionState,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          key: Key('voice_overlay_${widget.style.name}'),
          child: Container(
            color: const Color(0xE8090D16),
            child: Column(
              children: [
                const SizedBox(height: 28),
                Text(
                  label,
                  style: TextStyle(
                    color: accent,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                    decoration: TextDecoration.none,
                  ),
                ),
                Expanded(
                  child: AnimatedBuilder(
                    animation: _controller,
                    builder: (_, __) => CustomPaint(
                      size: Size.infinite,
                      painter: _buildPainter(accent),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  CustomPainter _buildPainter(Color accent) {
    switch (widget.style) {
      case VoiceVisualizerStyle.soundwave:
        return _SoundwavePainter(
          phase: _controller.value,
          amplitude: _smoothedAmp,
          color: accent,
          state: widget.sessionState,
        );
      case VoiceVisualizerStyle.pulseOrb:
        return _PulseOrbPainter(
          phase: _controller.value,
          amplitude: _smoothedAmp,
          color: accent,
          state: widget.sessionState,
        );
      case VoiceVisualizerStyle.horizonRibbon:
        return _HorizonRibbonPainter(
          phase: _controller.value,
          amplitude: _smoothedAmp,
          color: accent,
          state: widget.sessionState,
        );
      case VoiceVisualizerStyle.minimalPill:
        return _MiniPillPainter(
          phase: _controller.value,
          amplitude: _smoothedAmp,
          color: accent,
          state: widget.sessionState,
        );
    }
  }
}

class _SoundwavePainter extends CustomPainter {
  _SoundwavePainter({
    required this.phase,
    required this.amplitude,
    required this.color,
    required this.state,
  });

  final double phase;
  final double amplitude;
  final Color color;
  final VoiceSessionState state;

  @override
  void paint(Canvas canvas, Size size) {
    const barCount = 11;
    const barWidth = 6.0;
    final gap = (size.width - barCount * barWidth) / (barCount + 1);
    final cy = size.height / 2;
    final maxH = size.height * 0.65;
    final paint = Paint()..style = PaintingStyle.fill;

    for (var i = 0; i < barCount; i++) {
      final centerBias = 1.0 - ((i - (barCount - 1) / 2).abs() / (barCount / 2)) * 0.55;
      final wave = 0.5 + 0.5 * math.sin(phase * 2 * math.pi + i * 0.65);
      final base = state == VoiceSessionState.thinking ? 0.16 + 0.24 * wave : 0.10 + amplitude * 0.90;
      final h = (maxH * centerBias * base * (0.55 + 0.45 * wave)).clamp(8.0, maxH);
      final x = gap + i * (barWidth + gap);
      paint.color = color.withValues(alpha: (0.45 + 0.55 * centerBias).clamp(0.0, 1.0));
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x + barWidth / 2, cy), width: barWidth, height: h),
          const Radius.circular(3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SoundwavePainter old) =>
      old.phase != phase || old.amplitude != amplitude || old.color != color || old.state != state;
}

class _PulseOrbPainter extends CustomPainter {
  _PulseOrbPainter({
    required this.phase,
    required this.amplitude,
    required this.color,
    required this.state,
  });

  final double phase;
  final double amplitude;
  final Color color;
  final VoiceSessionState state;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = math.min(size.width, size.height) * 0.42;
    final breath = 0.5 + 0.5 * math.sin(phase * 2 * math.pi);
    final energy = state == VoiceSessionState.thinking ? 0.25 + 0.25 * breath : (0.15 + amplitude * 0.85).clamp(0.15, 1.0);

    for (var ring = 3; ring >= 1; ring--) {
      final frac = ring / 3.0;
      final r = maxR * (0.30 + 0.70 * frac * (0.45 + 0.55 * energy));
      final p = Paint()
        ..color = color.withValues(alpha: (0.38 - frac * 0.25).clamp(0.06, 0.4))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0;
      canvas.drawCircle(center, r, p);
    }

    final coreR = maxR * (0.20 + 0.24 * energy + 0.04 * breath);
    canvas.drawCircle(center, coreR, Paint()..color = color.withValues(alpha: 0.9));
  }

  @override
  bool shouldRepaint(covariant _PulseOrbPainter old) =>
      old.phase != phase || old.amplitude != amplitude || old.color != color || old.state != state;
}

class _HorizonRibbonPainter extends CustomPainter {
  _HorizonRibbonPainter({
    required this.phase,
    required this.amplitude,
    required this.color,
    required this.state,
  });

  final double phase;
  final double amplitude;
  final Color color;
  final VoiceSessionState state;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final energy = state == VoiceSessionState.thinking ? 0.28 : (0.12 + amplitude * 0.88).clamp(0.12, 1.0);
    final maxAmp = size.height * 0.34 * energy;

    for (var layer = 0; layer < 3; layer++) {
      final path = Path();
      final freq = 2.0 + layer * 0.8;
      final speed = phase * 2 * math.pi + layer * 1.1;
      final layerAmp = maxAmp * (1.0 - layer * 0.24);
      for (var x = 0.0; x <= size.width; x += 3.0) {
        final nx = x / size.width;
        final env = math.sin(nx * math.pi);
        final y = cy + math.sin(nx * freq * math.pi * 2 + speed) * layerAmp * env;
        if (x == 0.0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      final paint = Paint()
        ..color = color.withValues(alpha: (0.9 - layer * 0.26).clamp(0.15, 0.95))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.8 - layer * 0.6
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _HorizonRibbonPainter old) =>
      old.phase != phase || old.amplitude != amplitude || old.color != color || old.state != state;
}

class _MiniPillPainter extends CustomPainter {
  _MiniPillPainter({
    required this.phase,
    required this.amplitude,
    required this.color,
    required this.state,
  });

  final double phase;
  final double amplitude;
  final Color color;
  final VoiceSessionState state;

  @override
  void paint(Canvas canvas, Size size) {
    const bars = 4;
    const w = 3.0;
    final gap = (size.width - bars * w) / (bars + 1);
    final cy = size.height / 2;
    final paint = Paint()..color = color;
    for (var i = 0; i < bars; i++) {
      final wave = 0.5 + 0.5 * math.sin(phase * 2 * math.pi + i * 0.9);
      final energy = state == VoiceSessionState.thinking ? 0.35 + 0.35 * wave : 0.2 + amplitude * 0.8;
      final h = (size.height * energy * (0.5 + 0.5 * wave)).clamp(3.0, size.height);
      final x = gap + i * (w + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x + w / 2, cy), width: w, height: h),
          const Radius.circular(1.5),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniPillPainter old) =>
      old.phase != phase || old.amplitude != amplitude || old.color != color || old.state != state;
}

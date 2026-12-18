import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/camera_overlay_bundle.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';

typedef CameraBundleActionCallback = void Function(String entityId, String service);

/// Bottom-third overlay bar rendered over fullscreen video playback for bundled HA controls & sensors.
class CameraVideoOverlayBar extends StatelessWidget {
  final CameraOverlayBundle bundle;
  final Map<String, HaEntityState> haEntities;
  final bool haConnected;
  final CameraBundleActionCallback onAction;
  final bool compact;

  const CameraVideoOverlayBar({
    super.key,
    required this.bundle,
    required this.haEntities,
    required this.haConnected,
    required this.onAction,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final visibleSlots = <(CameraOverlaySlot, HaEntityState)>[];
    for (final slot in bundle.slots) {
      final ent = haEntities[slot.entityId];
      if (ent != null) {
        visibleSlots.add((slot, ent));
      }
    }
    if (visibleSlots.isEmpty) return const SizedBox.shrink();

    final barHeight = compact
        ? (visibleSlots.length > 1 ? 108.0 : 58.0)
        : (visibleSlots.length > 1 ? 128.0 : 72.0);
    return Container(
      key: const Key('camera_video_overlay_bar'),
      height: barHeight,
      padding: compact
          ? const EdgeInsets.fromLTRB(6, 6, 6, 6)
          : const EdgeInsets.fromLTRB(8, 8, 8, 10),
      decoration: const BoxDecoration(
        color: Color(0xC80B0E14),
        border: Border(top: BorderSide(color: Colors.white12, width: 1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < visibleSlots.length; i++) ...[
            if (i > 0) SizedBox(height: compact ? 5 : 6),
            Expanded(
              child: _BundleSlotTile(
                slot: visibleSlots[i].$1,
                entity: visibleSlots[i].$2,
                haConnected: haConnected,
                onAction: onAction,
                compact: compact,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BundleSlotTile extends StatelessWidget {
  final CameraOverlaySlot slot;
  final HaEntityState entity;
  final bool haConnected;
  final CameraBundleActionCallback onAction;
  final bool compact;

  const _BundleSlotTile({
    required this.slot,
    required this.entity,
    required this.haConnected,
    required this.onAction,
    this.compact = false,
  });

  bool get _isUnavailable {
    final s = entity.state.trim().toLowerCase();
    return s.isEmpty || s == 'unavailable' || s == 'unknown';
  }

  String get _domain {
    final dot = entity.entityId.indexOf('.');
    return dot > 0 ? entity.entityId.substring(0, dot) : '';
  }

  bool get _isSensor => _domain == 'binary_sensor' || _domain == 'sensor';

  bool get _isActive {
    final s = entity.state.trim().toLowerCase();
    return s == 'on' || s == 'open' || s == 'opening' || s == 'unlocked' || s == 'unlocking';
  }

  IconData _icon() {
    switch (_domain) {
      case 'light':
        return _isActive ? Icons.lightbulb : Icons.lightbulb_outline;
      case 'switch':
      case 'input_boolean':
        return _isActive ? Icons.toggle_on : Icons.toggle_off_outlined;
      case 'lock':
        final s = entity.state.trim().toLowerCase();
        return (s == 'unlocked' || s == 'unlocking') ? Icons.lock_open : Icons.lock_outline;
      case 'cover':
        return _isActive ? Icons.garage_outlined : Icons.garage;
      case 'valve':
        return Icons.water_drop_outlined;
      case 'button':
      case 'input_button':
      case 'script':
      case 'scene':
        return Icons.play_circle_outline;
      case 'binary_sensor':
        return _isActive ? Icons.sensors : Icons.sensors_off;
      default:
        return Icons.speed;
    }
  }

  Color _accent() {
    if (_isUnavailable || (!_isSensor && !haConnected)) return Colors.white24;
    switch (_domain) {
      case 'light':
        return _isActive ? const Color(0xFFFFB020) : const Color(0xFF38BDF8);
      case 'lock':
        final s = entity.state.trim().toLowerCase();
        return (s == 'unlocked' || s == 'unlocking') ? const Color(0xFF22C55E) : const Color(0xFFF59E0B);
      case 'binary_sensor':
        return _isActive ? const Color(0xFFFB7185) : const Color(0xFF38BDF8);
      default:
        return _isActive ? const Color(0xFF22C55E) : const Color(0xFF38BDF8);
    }
  }

  String _statusText() {
    if (_isUnavailable) return t('state.unavailable');
    if (!_isSensor && !haConnected) return t('state.offline');
    final s = entity.state.trim();
    if (_domain == 'sensor') {
      final unit = entity.unit.isNotEmpty
          ? entity.unit
          : (entity.attributes['unit_of_measurement'] ?? '').toString().trim();
      return unit.isEmpty ? s : '$s $unit';
    }
    return entity.stateWord(s);
  }

  String? _tapService() {
    switch (_domain) {
      case 'light':
      case 'switch':
      case 'input_boolean':
        return _isActive ? 'turn_off' : 'turn_on';
      case 'lock':
        final s = entity.state.trim().toLowerCase();
        return (s == 'locked' || s == 'locking' || s == 'jammed') ? 'unlock' : 'lock';
      case 'cover':
        final s = entity.state.trim().toLowerCase();
        return (s == 'open' || s == 'opening') ? 'close_cover' : 'open_cover';
      case 'valve':
        final s = entity.state.trim().toLowerCase();
        return (s == 'open' || s == 'opening') ? 'close_valve' : 'open_valve';
      case 'button':
      case 'input_button':
        return 'press';
      case 'script':
      case 'scene':
        return 'turn_on';
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = slot.label.isNotEmpty
        ? slot.label
        : (entity.name.isNotEmpty ? entity.name : entity.entityId);
    final accent = _accent();
    final enabled = !_isSensor && !_isUnavailable && haConnected;
    final service = enabled ? _tapService() : null;
    final needsHold = enabled && _domain == 'lock' && service == 'unlock';

    final body = Container(
      key: Key('camera_bundle_slot_${entity.entityId}'),
      padding: compact
          ? const EdgeInsets.symmetric(horizontal: 8, vertical: 3)
          : const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: enabled
            ? (_isActive ? accent.withValues(alpha: 0.24) : Colors.white.withValues(alpha: 0.10))
            : Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(compact ? 10 : 12),
        border: Border.all(
          color: enabled ? accent.withValues(alpha: 0.72) : Colors.white24,
        ),
      ),
      child: Row(
        children: [
          Icon(_icon(), color: enabled || _isSensor ? accent : Colors.white38, size: compact ? 18 : 20),
          SizedBox(width: compact ? 8 : 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MarqueeText(
                  text: label,
                  style: TextStyle(
                    color: enabled || _isSensor ? Colors.white : Colors.white38,
                    fontSize: compact ? 11.5 : 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: compact ? 1 : 2),
                MarqueeText(
                  text: needsHold ? t('lock.hold_to_unlock') : _statusText(),
                  style: TextStyle(
                    color: enabled || _isSensor ? Colors.white70 : Colors.white38,
                    fontSize: compact ? 10 : 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (!enabled || service == null) {
      return body;
    }

    if (needsHold) {
      return _HoldActionTile(
        key: Key('camera_bundle_hold_${entity.entityId}'),
        accent: accent,
        onConfirm: () => onAction(entity.entityId, service),
        child: body,
      );
    }

    return _TapActionTile(
      accent: accent,
      onTap: () => onAction(entity.entityId, service),
      child: body,
    );
  }
}

class _TapActionTile extends StatefulWidget {
  final Color accent;
  final VoidCallback onTap;
  final Widget child;

  const _TapActionTile({
    required this.accent,
    required this.onTap,
    required this.child,
  });

  @override
  State<_TapActionTile> createState() => _TapActionTileState();
}

class _TapActionTileState extends State<_TapActionTile> {
  bool _flash = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _handleTap() {
    widget.onTap();
    _timer?.cancel();
    setState(() => _flash = true);
    _timer = Timer(const Duration(milliseconds: 220), () {
      if (mounted) setState(() => _flash = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _handleTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_flash)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.accent.withValues(alpha: 0.28),
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _HoldActionTile extends StatefulWidget {
  final Color accent;
  final VoidCallback onConfirm;
  final Widget child;

  const _HoldActionTile({
    super.key,
    required this.accent,
    required this.onConfirm,
    required this.child,
  });

  @override
  State<_HoldActionTile> createState() => _HoldActionTileState();
}

class _HoldActionTileState extends State<_HoldActionTile> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );
  bool _holding = false;

  @override
  void initState() {
    super.initState();
    _hold.addStatusListener((status) {
      if (status == AnimationStatus.completed && _holding) {
        _holding = false;
        _hold.reset();
        widget.onConfirm();
      }
    });
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  void _start() {
    setState(() => _holding = true);
    _hold.forward(from: 0);
  }

  void _cancel() {
    if (!_holding && _hold.value == 0) return;
    setState(() => _holding = false);
    _hold.reset();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (_) => _start(),
      onLongPressEnd: (_) => _cancel(),
      onLongPressCancel: _cancel,
      child: AnimatedBuilder(
        animation: _hold,
        builder: (context, child) {
          return Stack(
            fit: StackFit.expand,
            children: [
              child!,
              if (_hold.value > 0)
                IgnorePointer(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: _hold.value,
                        heightFactor: 1,
                        child: ColoredBox(color: widget.accent.withValues(alpha: 0.35)),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
        child: widget.child,
      ),
    );
  }
}

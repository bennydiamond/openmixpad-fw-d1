import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'alarm_widget.dart';
import 'marquee_text.dart';
import 'popup_controls.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';

/// What a remote Home Assistant `alarm_control_panel` entity can do without a keypad,
/// from the capabilities the integration sends.
class AlarmCapabilities {
  final Set<String> capabilities;

  const AlarmCapabilities(this.capabilities);

  factory AlarmCapabilities.fromHaEntity(HaEntityState ent) => AlarmCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canDisarm => has('disarm');
  bool get canArmHome => has('arm_home');
  bool get canArmAway => has('arm_away');
  bool get canArmNight => has('arm_night');
  bool get canArmVacation => has('arm_vacation');
  bool get canArmCustomBypass => has('arm_custom_bypass');
  bool get canTrigger => has('trigger');
  bool get hasAnyArm =>
      canArmHome || canArmAway || canArmNight || canArmVacation || canArmCustomBypass;
  bool get hasAnyInteractive => canDisarm || hasAnyArm || canTrigger;
}

/// Action callbacks for a controllable [AlarmCard] and [AlarmControlPopup].
class AlarmControls {
  final AlarmCapabilities capabilities;
  final AlarmControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onDisarm;
  final VoidCallback? onArmHome;
  final VoidCallback? onArmAway;
  final VoidCallback? onArmNight;
  final VoidCallback? onArmVacation;
  final VoidCallback? onArmCustomBypass;
  final VoidCallback? onTrigger;

  const AlarmControls({
    required this.capabilities,
    this.forEntity,
    this.onDisarm,
    this.onArmHome,
    this.onArmAway,
    this.onArmNight,
    this.onArmVacation,
    this.onArmCustomBypass,
    this.onTrigger,
  });

  factory AlarmControls.forHaEntity(
    HaEntityState ent, {
    AlarmCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? AlarmCapabilities.fromHaEntity(ent);
    void send(String service) {
      if (dispatch != null) {
        dispatch(service, const {});
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'alarm_control_panel', service, const {});
      }
    }

    return AlarmControls(
      capabilities: caps,
      forEntity: (next) => AlarmControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onDisarm: caps.canDisarm ? () => send('alarm_disarm') : null,
      onArmHome: caps.canArmHome ? () => send('alarm_arm_home') : null,
      onArmAway: caps.canArmAway ? () => send('alarm_arm_away') : null,
      onArmNight: caps.canArmNight ? () => send('alarm_arm_night') : null,
      onArmVacation: caps.canArmVacation ? () => send('alarm_arm_vacation') : null,
      onArmCustomBypass: caps.canArmCustomBypass ? () => send('alarm_arm_custom_bypass') : null,
      onTrigger: caps.canTrigger ? () => send('alarm_trigger') : null,
    );
  }
}

/// Keypad-free popup for a controllable `alarm_control_panel` entity.
///
/// Built with [ControlPopupShell] (single page):
/// - When `disarmed`: vertical [OptionList] of supported Arm modes.
/// - When armed / `arming` / `pending` / `triggered`: a hold-to-confirm Disarm button
///   when `disarm` is supported without a code, or a code-required notice otherwise.
class AlarmControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final AlarmControls controls;

  const AlarmControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<AlarmControlPopup> createState() => _AlarmControlPopupState();
}

class _AlarmControlPopupState extends State<AlarmControlPopup> {
  late final bool _hasTrigger;
  late final bool _triggerOnly;
  VoidCallback _touch = () {};

  @override
  void initState() {
    super.initState();
    final caps = widget.controls.capabilities;
    _hasTrigger = widget.controls.onTrigger != null;
    _triggerOnly = _hasTrigger && !caps.canDisarm && !caps.hasAnyArm;
  }

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'alarm',
      title: widget.title,
      fallbackTitle: t('name.alarm'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => widget.hasCustomAccent ? widget.accentColor : alarmStatusColor(ent.state),
      pageCount: _triggerOnly ? 1 : (_hasTrigger ? 2 : 1),
      pageBuilder: (i, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        if (_triggerOnly) return _triggerPage(ent, ctrl);
        return i == 0 ? _controlsPage(ent, ctrl, color) : _triggerPage(ent, ctrl);
      },
    );
  }

  bool _unavailable(String state) {
    final s = state.trim().toLowerCase();
    return s.isEmpty || s == 'unknown' || s == 'unavailable';
  }

  VoidCallback? _tap(HaEntityState ent, VoidCallback? action) {
    if (action == null || _unavailable(ent.state)) return null;
    return () {
      _touch();
      action();
    };
  }

  List<String> _armModes(AlarmControls ctrl) => [
        if (ctrl.onArmHome != null) 'arm_home',
        if (ctrl.onArmAway != null) 'arm_away',
        if (ctrl.onArmNight != null) 'arm_night',
        if (ctrl.onArmVacation != null) 'arm_vacation',
        if (ctrl.onArmCustomBypass != null) 'arm_custom_bypass',
      ];

  String _armLabel(String mode) {
    switch (mode) {
      case 'arm_home':
        return t('alarm.arm_home');
      case 'arm_away':
        return t('alarm.arm_away');
      case 'arm_night':
        return t('alarm.arm_night');
      case 'arm_vacation':
        return t('alarm.arm_vacation');
      case 'arm_custom_bypass':
        return t('alarm.arm_custom_bypass');
      default:
        return mode;
    }
  }

  IconData _armIcon(String mode) {
    switch (mode) {
      case 'arm_home':
        return Icons.home;
      case 'arm_away':
        return Icons.shield;
      case 'arm_night':
        return Icons.nightlight_round;
      case 'arm_vacation':
        return Icons.flight;
      case 'arm_custom_bypass':
        return Icons.tune;
      default:
        return Icons.shield_outlined;
    }
  }

  VoidCallback? _armAction(AlarmControls ctrl, String mode) {
    switch (mode) {
      case 'arm_home':
        return ctrl.onArmHome;
      case 'arm_away':
        return ctrl.onArmAway;
      case 'arm_night':
        return ctrl.onArmNight;
      case 'arm_vacation':
        return ctrl.onArmVacation;
      case 'arm_custom_bypass':
        return ctrl.onArmCustomBypass;
      default:
        return null;
    }
  }

  Widget _controlsPage(HaEntityState ent, AlarmControls ctrl, Color color) {
    final state = ent.state;
    final s = state.trim().toLowerCase();
    final unavailable = _unavailable(state);
    final changedBy = (ent.attributes['changed_by'] ?? '').toString().trim();

    final Widget body;
    if (s == 'disarmed' || unavailable) {
      final modes = _armModes(ctrl);
      if (modes.isNotEmpty) {
        body = OptionList(
          keyPrefix: 'alarm_arm',
          items: modes,
          active: '',
          labelOf: _armLabel,
          iconOf: _armIcon,
          onPick: unavailable ? null : (mode) => _tap(ent, _armAction(ctrl, mode))?.call(),
          onTouch: _touch,
          color: color,
        );
      } else {
        body = Center(
          child: Text(
            t('alarm.no_actions'),
            key: const Key('alarm_popup_no_actions'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white60, fontSize: 13, fontWeight: FontWeight.w600),
          ),
        );
      }
    } else if (ctrl.onDisarm != null) {
      body = HoldConfirmButton(
        key: const Key('alarm_popup_disarm'),
        color: color,
        icon: Icons.shield_outlined,
        label: t('alarm.disarm'),
        hint: t('alarm.hold_to_disarm'),
        onConfirm: _tap(ent, ctrl.onDisarm),
        onTouch: _touch,
      );
    } else {
      body = Center(
        key: const Key('alarm_popup_code_notice'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_outline, color: Colors.white54, size: 28),
            const SizedBox(height: 8),
            Text(
              t('alarm.disarm_requires_code'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        Row(
          children: [
            StatusIconAnimator(
              motion: alarmIconMotion(state),
              child: LightIcon(
                key: const Key('alarm_popup_icon'),
                iconSvgPath: ent.iconSvg,
                fallbackIcon: alarmStatusIcon(state),
                color: color,
                size: 34,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MarqueeText(
                    key: const Key('alarm_popup_state'),
                    text: alarmStatusLabel(state, ent.labels),
                    maxShrinkFactor: 0.8,
                    style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  if (changedBy.isNotEmpty)
                    Text(
                      t('alarm.changed_by', {'who': changedBy}),
                      key: const Key('alarm_popup_changed_by'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(child: body),
      ],
    );
  }

  Widget _triggerPage(HaEntityState ent, AlarmControls ctrl) {
    final s = ent.state.trim().toLowerCase();
    final alreadyTriggered = s == 'triggered';
    final triggerColor = const Color(0xFFFB7185);
    return Column(
      children: [
        Row(
          children: [
            StatusIconAnimator(
              motion: alarmIconMotion(ent.state),
              child: LightIcon(
                iconSvgPath: ent.iconSvg,
                fallbackIcon: alarmStatusIcon(ent.state),
                color: alarmStatusColor(ent.state),
                size: 34,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: MarqueeText(
                text: alarmStatusLabel(ent.state, ent.labels),
                maxShrinkFactor: 0.8,
                style: TextStyle(color: alarmStatusColor(ent.state), fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: HoldConfirmButton(
            key: const Key('alarm_popup_trigger'),
            color: triggerColor,
            icon: Icons.notifications_active,
            label: t('alarm.trigger'),
            hint: t('alarm.hold_to_trigger'),
            onConfirm: alreadyTriggered ? null : _tap(ent, ctrl.onTrigger),
            onTouch: _touch,
          ),
        ),
      ],
    );
  }
}

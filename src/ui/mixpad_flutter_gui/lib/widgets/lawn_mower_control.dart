import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'lawn_mower_widget.dart';
import 'marquee_text.dart';
import 'popup_controls.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';

/// What a remote Home Assistant `lawn_mower` entity can do, from the capabilities the integration sends.
class LawnMowerCapabilities {
  final Set<String> capabilities;

  const LawnMowerCapabilities(this.capabilities);

  factory LawnMowerCapabilities.fromHaEntity(HaEntityState ent) => LawnMowerCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canStart => has('start_mowing');
  bool get canPause => has('pause');
  bool get canDock => has('dock');
  bool get canStop => has('stop');
  bool get hasAnyInteractive => canStart || canPause || canDock || canStop;
}

/// Action callbacks for a controllable [LawnMowerCard] and [LawnMowerControlPopup].
class LawnMowerControls {
  final LawnMowerCapabilities capabilities;
  final LawnMowerControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onStart;
  final VoidCallback? onPause;
  final VoidCallback? onDock;
  final VoidCallback? onStop;

  const LawnMowerControls({required this.capabilities, this.forEntity, this.onStart, this.onPause, this.onDock, this.onStop});

  factory LawnMowerControls.forHaEntity(
    HaEntityState ent, {
    LawnMowerCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? LawnMowerCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'lawn_mower', service, data);
      }
    }

    return LawnMowerControls(
      capabilities: caps,
      forEntity: (next) => LawnMowerControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onStart: caps.canStart ? () => send('start_mowing') : null,
      onPause: caps.canPause ? () => send('pause') : null,
      onDock: caps.canDock ? () => send('dock') : null,
      onStop: caps.canStop ? () => send('stop') : null,
    );
  }
}

/// Popup for a controllable lawn mower. Page 1 is the state and what to do now: one big button that is Pause while it
/// mows (Stop when it cannot pause) and Mow otherwise (Resume when paused), and under it Dock and Stop. A second page has
/// the details a mower reports (zone, area, time, next start, status, error), when it reports any.
class LawnMowerControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final LawnMowerControls controls;

  const LawnMowerControlPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<LawnMowerControlPopup> createState() => _LawnMowerControlPopupState();
}

class _LawnMowerControlPopupState extends State<LawnMowerControlPopup> {
  late final bool _hasInfo;
  VoidCallback _touch = () {};

  @override
  void initState() {
    super.initState();
    _hasInfo = lawnMowerExtraAttributes(widget.entity.attributes, widget.entity.state).isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'lawn_mower',
      title: widget.title,
      fallbackTitle: t('name.lawn_mower'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => widget.hasCustomAccent ? widget.accentColor : lawnMowerStatusColor(ent.state),
      pageCount: _hasInfo ? 2 : 1,
      pageBuilder: (i, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        return i == 0 ? _controlsPage(ent, ctrl, color) : _infoPage(ent, color);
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

  Widget _controlsPage(HaEntityState ent, LawnMowerControls ctrl, Color color) {
    final state = ent.state;
    final s = state.trim().toLowerCase();
    final mowing = s == 'mowing';
    final error = (ent.attributes['error'] ?? '').toString().trim();

    String label;
    IconData icon;
    VoidCallback? action;
    if (mowing) {
      if (ctrl.onPause != null) {
        label = t('lawn_mower.pause');
        icon = Icons.pause;
        action = ctrl.onPause;
      } else {
        label = t('lawn_mower.stop');
        icon = Icons.stop;
        action = ctrl.onStop;
      }
    } else {
      label = s == 'paused' ? t('lawn_mower.resume') : t('lawn_mower.start');
      icon = Icons.play_arrow;
      action = ctrl.onStart;
    }
    final hasPrimary = mowing ? (ctrl.onPause != null || ctrl.onStop != null) : ctrl.onStart != null;
    final stopIsOwnButton = !mowing || ctrl.onPause != null;
    final secondary = <Widget>[
      if (ctrl.onDock != null)
        ChoiceCell(
          key: const Key('lawn_mower_popup_dock'),
          label: t('lawn_mower.dock'),
          icon: Icons.home,
          lit: s == 'returning',
          color: color,
          onTap: (s == 'docked' || s == 'returning') ? null : _tap(ent, ctrl.onDock),
        ),
      if (ctrl.onStop != null && stopIsOwnButton)
        ChoiceCell(
          key: const Key('lawn_mower_popup_stop'),
          label: t('lawn_mower.stop'),
          icon: Icons.stop,
          lit: false,
          color: color,
          onTap: (s == 'docked') ? null : _tap(ent, ctrl.onStop),
        ),
    ];

    return Column(
      children: [
        Row(
          children: [
            StatusIconAnimator(
              motion: lawnMowerIconMotion(state),
              child: LightIcon(
                key: const Key('lawn_mower_popup_icon'),
                iconSvgPath: ent.iconSvg,
                fallbackIcon: lawnMowerStatusIcon(state),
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
                    key: const Key('lawn_mower_popup_state'),
                    text: lawnMowerStatusLabel(state, ent.labels),
                    maxShrinkFactor: 0.8,
                    style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  if (error.isNotEmpty && error.toLowerCase() != s)
                    Text(
                      error,
                      key: const Key('lawn_mower_popup_error'),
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
        Expanded(
          child: hasPrimary
              ? BigButton(
                  key: const Key('lawn_mower_popup_primary'),
                  label: label,
                  icon: icon,
                  color: color,
                  onTap: _tap(ent, action),
                )
              : const SizedBox.shrink(),
        ),
        if (secondary.isNotEmpty) ...[const SizedBox(height: 8), ButtonRow(children: secondary)],
      ],
    );
  }

  Widget _infoPage(HaEntityState ent, Color color) {
    final details = lawnMowerExtraAttributes(ent.attributes, ent.state);
    return Column(
      children: [
        Text(t('lawn_mower.details'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        for (final d in details.take(7))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                // What does not fit scrolls, so a long label or value can always be read in full.
                Flexible(
                  flex: 3,
                  child: MarqueeText(
                    text: d.key,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: MarqueeText(
                    key: Key('lawn_mower_popup_${d.key.toLowerCase().replaceAll(' ', '_')}'),
                    text: d.value,
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

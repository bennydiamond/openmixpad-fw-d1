import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'lock_widget.dart';
import 'popup_controls.dart';
import 'svg_icon.dart';

/// What a remote Home Assistant `lock` entity can do without a keypad,
/// from the capabilities the integration sends.
class LockCapabilities {
  final Set<String> capabilities;

  const LockCapabilities(this.capabilities);

  factory LockCapabilities.fromHaEntity(HaEntityState ent) => LockCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canLock => has('lock');
  bool get canUnlock => has('unlock');
  bool get canOpen => has('open');
  bool get hasAnyInteractive => canLock || canUnlock || canOpen;
}

/// Action callbacks for a controllable [LockCard] and [LockControlPopup].
class LockControls {
  final LockCapabilities capabilities;
  final LockControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onLock;
  final VoidCallback? onUnlock;
  final VoidCallback? onOpen;

  const LockControls({
    required this.capabilities,
    this.forEntity,
    this.onLock,
    this.onUnlock,
    this.onOpen,
  });

  factory LockControls.forHaEntity(
    HaEntityState ent, {
    LockCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? LockCapabilities.fromHaEntity(ent);
    void send(String service) {
      if (dispatch != null) {
        dispatch(service, const {});
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'lock', service, const {});
      }
    }

    return LockControls(
      capabilities: caps,
      forEntity: (next) => LockControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onLock: caps.canLock ? () => send('lock') : null,
      onUnlock: caps.canUnlock ? () => send('unlock') : null,
      onOpen: caps.canOpen ? () => send('open') : null,
    );
  }
}

/// Keypad-free popup for a controllable `lock` entity using [ControlPopupShell] (single page).
///
/// - When `locked` / `locking` / `jammed`: **Hold to Unlock** (800 ms hold progress fill).
/// - When `unlocked` / `open` / `unlocking` / `opening`: single-tap **Lock** [BigButton],
///   plus **Hold to Open** unlatch button below when `open` capability is present.
class LockControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final LockControls controls;

  const LockControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<LockControlPopup> createState() => _LockControlPopupState();
}

class _LockControlPopupState extends State<LockControlPopup> {
  VoidCallback _touch = () {};

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'lock',
      title: widget.title,
      fallbackTitle: t('name.lock'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => widget.hasCustomAccent ? widget.accentColor : lockStatusColor(ent.state),
      pageCount: 1,
      pageBuilder: (_, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        return _controlsPage(ent, ctrl, color);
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

  Widget _controlsPage(HaEntityState ent, LockControls ctrl, Color color) {
    final state = ent.state;
    final s = state.trim().toLowerCase();
    final changedBy = (ent.attributes['changed_by'] ?? '').toString().trim();
    final isUnlockedOrOpen = s == 'unlocked' || s == 'open' || s == 'unlocking' || s == 'opening';
    final isAlreadyOpen = s == 'open' || s == 'opening';
    final showOpen = ctrl.onOpen != null && !isAlreadyOpen;

    Widget openButton() => SizedBox(
          height: 58,
          child: HoldConfirmButton(
            key: const Key('lock_popup_open'),
            color: color,
            icon: Icons.door_front_door_outlined,
            label: t('lock.open'),
            hint: t('lock.hold_to_open'),
            onConfirm: _tap(ent, ctrl.onOpen),
            onTouch: _touch,
            compact: true,
          ),
        );

    final Widget body;
    if (isUnlockedOrOpen) {
      body = Column(
        children: [
          Expanded(
            child: BigButton(
              key: const Key('lock_popup_lock'),
              label: t('lock.lock'),
              icon: Icons.lock,
              color: color,
              onTap: _tap(ent, ctrl.onLock),
            ),
          ),
          if (showOpen) ...[const SizedBox(height: 8), openButton()],
        ],
      );
    } else {
      body = Column(
        children: [
          Expanded(
            child: HoldConfirmButton(
              key: const Key('lock_popup_unlock'),
              color: color,
              icon: Icons.lock_open,
              label: t('lock.unlock'),
              hint: t('lock.hold_to_unlock'),
              onConfirm: _tap(ent, ctrl.onUnlock),
              onTouch: _touch,
            ),
          ),
          if (showOpen) ...[const SizedBox(height: 8), openButton()],
        ],
      );
    }

    return Column(
      children: [
        Row(
          children: [
            LightIcon(
              key: const Key('lock_popup_icon'),
              iconSvgPath: ent.iconSvg,
              fallbackIcon: lockStatusIcon(state),
              color: color,
              size: 34,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lockStatusLabel(state, ent.labels),
                    key: const Key('lock_popup_state'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  if (changedBy.isNotEmpty)
                    Text(
                      t('alarm.changed_by', {'who': changedBy}),
                      key: const Key('lock_popup_changed_by'),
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
}

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'popup_controls.dart';
import 'svg_icon.dart';

/// Capabilities sent by the Home Assistant integration for `counter.*` entities.
class CounterCapabilities {
  final Set<String> capabilities;

  const CounterCapabilities(this.capabilities);

  factory CounterCapabilities.fromHaEntity(HaEntityState ent) => CounterCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canIncrement => has('increment');
  bool get canDecrement => has('decrement');
  bool get canReset => has('reset');
  bool get canSetValue => has('set_value');
  bool get hasAnyInteractive => canIncrement || canDecrement || canReset || canSetValue;
}

/// Action callbacks for [CounterControlPopup].
class CounterControls {
  final CounterCapabilities capabilities;
  final CounterControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onIncrement;
  final VoidCallback? onDecrement;
  final VoidCallback? onReset;
  final void Function(int value)? onSetValue;

  const CounterControls({
    required this.capabilities,
    this.forEntity,
    this.onIncrement,
    this.onDecrement,
    this.onReset,
    this.onSetValue,
  });

  factory CounterControls.forHaEntity(
    HaEntityState ent, {
    CounterCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? CounterCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'counter', service, data);
      }
    }

    return CounterControls(
      capabilities: caps,
      forEntity: (next) => CounterControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onIncrement: caps.canIncrement ? () => send('increment') : null,
      onDecrement: caps.canDecrement ? () => send('decrement') : null,
      onReset: caps.canReset ? () => send('reset') : null,
      onSetValue: caps.canSetValue ? (v) => send('set_value', {'value': v}) : null,
    );
  }
}

/// Interactive popup for a controllable `counter` entity using [ControlPopupShell].
class CounterControlPopup extends StatelessWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final CounterControls controls;

  const CounterControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.controls,
    this.entityListenable,
  });

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'counter',
      title: title,
      fallbackTitle: t('name.counter'),
      entity: entity,
      entityListenable: entityListenable,
      watchControl: true,
      colorOf: (_) => accentColor,
      pageCount: 1,
      pageBuilder: (page, ent, color, touch) {
        final ctrls = controls.forEntity?.call(ent) ?? controls;
        final int value = int.tryParse(ent.state.trim()) ?? 0;
        final int? min = (ent.attributes['minimum'] as num?)?.round();
        final int? max = (ent.attributes['maximum'] as num?)?.round();
        final bool atMin = min != null && value <= min;
        final bool atMax = max != null && value >= max;

        return Column(
          children: [
            Expanded(
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LightIcon(
                        iconSvgPath: ent.iconSvg,
                        color: color,
                        size: 32,
                        fallbackIcon: Icons.tag,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '$value',
                        key: const Key('counter_popup_value'),
                        maxLines: 1,
                        style: TextStyle(
                          color: color,
                          fontSize: 44,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (min != null && max != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          t('counter.bounds', {'min': '$min', 'max': '$max'}),
                          key: const Key('counter_popup_bounds'),
                          maxLines: 1,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            ButtonRow(
              children: [
                if (ctrls.onDecrement != null)
                  BigButton(
                    key: const Key('counter_btn_decrement'),
                    label: t('counter.decrement'),
                    icon: Icons.remove,
                    color: color,
                    lit: !atMin,
                    onTap: atMin
                        ? null
                        : () {
                            touch();
                            ctrls.onDecrement!();
                          },
                  ),
                if (ctrls.onIncrement != null)
                  BigButton(
                    key: const Key('counter_btn_increment'),
                    label: t('counter.increment'),
                    icon: Icons.add,
                    color: color,
                    lit: !atMax,
                    onTap: atMax
                        ? null
                        : () {
                            touch();
                            ctrls.onIncrement!();
                          },
                  ),
              ],
            ),
            if (ctrls.onReset != null) ...[
              const SizedBox(height: 8),
              ButtonRow(
                children: [
                  ChoiceCell(
                    key: const Key('counter_btn_reset'),
                    label: t('counter.reset'),
                    icon: Icons.restart_alt,
                    lit: false,
                    color: color,
                    onTap: () {
                      touch();
                      ctrls.onReset!();
                    },
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

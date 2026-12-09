import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'climate_control.dart' show climateTempStep;
import 'climate_widget.dart' show ClimateCard;
import 'popup_controls.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'water_heater_widget.dart';

/// What a remote Home Assistant `water_heater` entity can do, from the capabilities the integration sends.
class WaterHeaterCapabilities {
  final Set<String> capabilities;

  const WaterHeaterCapabilities(this.capabilities);

  factory WaterHeaterCapabilities.fromHaEntity(HaEntityState ent) => WaterHeaterCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canSetTemperature => has('target_temperature');
  bool get canSetOperation => has('operation_mode');
  bool get canSetAway => has('away_mode');
  bool get canTurnOn => has('turn_on');
  bool get canTurnOff => has('turn_off');
  bool get hasAnyInteractive => canSetTemperature || canSetOperation || canSetAway || canTurnOn || canTurnOff;
}

/// Action callbacks for a controllable [WaterHeaterCard] and [WaterHeaterControlPopup].
class WaterHeaterControls {
  final WaterHeaterCapabilities capabilities;
  final WaterHeaterControls Function(HaEntityState ent)? forEntity;
  final ValueChanged<double>? onSetTemperature;
  final ValueChanged<String>? onSetOperation;
  final ValueChanged<bool>? onSetAway;
  final VoidCallback? onTurnOn;
  final VoidCallback? onTurnOff;

  const WaterHeaterControls({
    required this.capabilities,
    this.forEntity,
    this.onSetTemperature,
    this.onSetOperation,
    this.onSetAway,
    this.onTurnOn,
    this.onTurnOff,
  });

  factory WaterHeaterControls.forHaEntity(
    HaEntityState ent, {
    WaterHeaterCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? WaterHeaterCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'water_heater', service, data);
      }
    }

    return WaterHeaterControls(
      capabilities: caps,
      forEntity: (next) => WaterHeaterControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onSetTemperature: caps.canSetTemperature ? (v) => send('set_temperature', {'temperature': v}) : null,
      onSetOperation: caps.canSetOperation ? (m) => send('set_operation_mode', {'operation_mode': m}) : null,
      onSetAway: caps.canSetAway ? (on) => send('set_away_mode', {'away_mode': on}) : null,
      onTurnOn: caps.canTurnOn ? () => send('turn_on') : null,
      onTurnOff: caps.canTurnOff ? () => send('turn_off') : null,
    );
  }
}

/// The operation modes the water heater lists, empty when it lists none.
List<String> waterHeaterOperations(Map<String, dynamic> attrs) {
  final raw = attrs['operation_list'];
  if (raw is! List) return const [];
  return [for (final m in raw) if (m is String && m.trim().isNotEmpty) m];
}

/// An operation mode as it is shown: `heat_pump` is `Heat pump`.
String waterHeaterOperationLabel(String raw) {
  final p = raw.trim().replaceAll('_', ' ');
  if (p.isEmpty) return p;
  return p == p.toLowerCase() ? p[0].toUpperCase() + p.substring(1) : p;
}

double? _num(Object? raw) => raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '');

/// Popup for a controllable water heater. Page 1 is the target temperature (big `-` and `+`) with the temperature now and
/// the mode above it, and a row of buttons under it: the away switch, a power button (only when the heater can be turned
/// off and `off` is not one of its modes) and, when there are only a few, the modes. More modes are a page of their own, a
/// grid of at most 2 columns by 5 rows. Off, page 1 is one big `Turn on` button.
class WaterHeaterControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final WaterHeaterControls controls;

  const WaterHeaterControlPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<WaterHeaterControlPopup> createState() => _WaterHeaterControlPopupState();
}

class _WaterHeaterControlPopupState extends State<WaterHeaterControlPopup> {
  late final WaterHeaterCapabilities _caps;
  late final bool _hasOperations;
  late final bool _foldOperations; // the modes are buttons in the row under the setpoint, not a page
  late final bool _showPower; // a power button, when `off` is not one of the modes
  // With a page of modes, the away switch and the power button go on it too: page 1 is then only the setpoint.
  bool get _optionsOnPage2 => _hasOperations && !_foldOperations;
  VoidCallback _touch = () {};

  @override
  void initState() {
    super.initState();
    _caps = widget.controls.capabilities;
    final ops = waterHeaterOperations(widget.entity.attributes);
    _hasOperations = _caps.canSetOperation && ops.isNotEmpty;
    _showPower = _caps.canTurnOn && _caps.canTurnOff && !ops.contains('off');
    final others = (_caps.canSetAway ? 1 : 0) + (_showPower ? 1 : 0);
    _foldOperations = _hasOperations && ops.length + others <= 3;
  }

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'water_heater',
      title: widget.title,
      fallbackTitle: t('name.water_heater'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => widget.hasCustomAccent ? widget.accentColor : waterHeaterColor(ent.state, ent.attributes),
      pageCount: (_hasOperations && !_foldOperations) ? 2 : 1,
      pageBuilder: (i, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        return i == 0 ? _temperaturePage(ent, ctrl, color) : _operationPage(ent, ctrl, color);
      },
    );
  }

  bool _unavailable(HaEntityState ent) => waterHeaterUnavailable(ent.state, ent.attributes);

  Widget _temperaturePage(HaEntityState ent, WaterHeaterControls ctrl, Color color) {
    final attrs = ent.attributes;
    final unit = waterHeaterUnit(ent);
    final off = waterHeaterIsOff(ent.state);
    final offline = _unavailable(ent);
    final now = waterHeaterNow(attrs, unit);
    final ops = orderChoices(waterHeaterOperations(attrs));

    final header = Row(
      children: [
        StatusIconAnimator(
          motion: waterHeaterIconMotion(ent.state, attrs),
          child: LightIcon(
            key: const Key('water_heater_popup_icon'),
            iconSvgPath: ent.iconSvg,
            color: color,
            size: 30,
            fallbackIcon: waterHeaterFallbackIcon(ent.state),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (now.isNotEmpty)
                Text(
                  now,
                  key: const Key('water_heater_popup_current'),
                  style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700, height: 1.0),
                ),
              // With no reading the mode is the header, not a small line under nothing.
              Text(
                waterHeaterStatusLine(ent.state, attrs, ent.labels),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: now.isNotEmpty ? 12 : 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    if (off) {
      // Off: nothing to set. One big button to turn it on (or a prompt to pick a mode), and the modes when they are folded.
      return Column(
        children: [
          header,
          const SizedBox(height: 10),
          Expanded(
            child: GestureDetector(
              key: const Key('water_heater_popup_turn_on'),
              behavior: HitTestBehavior.opaque,
              onTap: (offline || ctrl.onTurnOn == null)
                  ? null
                  : () {
                      _touch();
                      ctrl.onTurnOn!();
                    },
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white24),
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.power_settings_new, color: Colors.white, size: 34),
                      const SizedBox(height: 6),
                      Text(
                        ctrl.onTurnOn != null ? t('water_heater.turn_on') : t('water_heater.pick_mode'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_foldOperations) ...[const SizedBox(height: 8), _row(ent, ctrl, color, ops)],
        ],
      );
    }

    if (!_caps.canSetTemperature) {
      // A water heater with no target to set: its state, and the row of buttons it has.
      return Column(
        children: [
          header,
          const Spacer(),
          if (!_optionsOnPage2 && (_caps.canSetAway || _showPower || _foldOperations)) _row(ent, ctrl, color, ops),
        ],
      );
    }

    final min = _num(attrs['min_temp']) ?? 40;
    final max = _num(attrs['max_temp']) ?? 70;
    final step = climateTempStep(attrs, unit);
    final target = _num(attrs['temperature']) ?? _num(attrs['current_temperature']) ?? min;
    final hasRow = !_optionsOnPage2 && (_caps.canSetAway || _showPower || _foldOperations);
    return Column(
      children: [
        header,
        const SizedBox(height: 8),
        Expanded(
          child: SetpointStepper(
            key: const Key('water_heater_popup_target'),
            keyName: 'water_heater_popup_target',
            label: t('water_heater.target'),
            value: target,
            min: min,
            max: max,
            step: step,
            format: (v) => '${ClimateCard.formatTemp(v)}$unit',
            color: color,
            onTouch: _touch,
            onCommit: (v) => ctrl.onSetTemperature?.call(v),
          ),
        ),
        if (hasRow) ...[const SizedBox(height: 8), _row(ent, ctrl, color, ops)],
      ],
    );
  }

  /// The row under the setpoint: the away switch, the power button, and the modes when they are folded in.
  Widget _row(HaEntityState ent, WaterHeaterControls ctrl, Color color, List<String> ops) {
    final attrs = ent.attributes;
    final offline = _unavailable(ent);
    final away = waterHeaterAway(attrs);
    final active = (attrs['operation_mode'] ?? ent.state).toString();
    return ButtonRow(
      children: [
        if (_caps.canSetAway && !waterHeaterIsOff(ent.state))
          ChoiceCell(
            key: const Key('water_heater_popup_away'),
            label: away ? t('water_heater.away_on') : t('water_heater.away_off'),
            icon: Icons.luggage,
            lit: away,
            color: color,
            onTap: (offline || ctrl.onSetAway == null)
                ? null
                : () {
                    _touch();
                    ctrl.onSetAway!(!away);
                  },
          ),
        if (_showPower && !waterHeaterIsOff(ent.state))
          ChoiceCell(
            key: const Key('water_heater_popup_power'),
            label: t('water_heater.turn_off'),
            icon: Icons.power_settings_new,
            lit: false,
            color: color,
            onTap: (offline || ctrl.onTurnOff == null)
                ? null
                : () {
                    _touch();
                    ctrl.onTurnOff!();
                  },
          ),
        if (_foldOperations)
          for (var i = 0; i < ops.length; i++)
            ChoiceCell(
              key: Key('water_heater_popup_mode_$i'),
              label: waterHeaterOperationLabel(ops[i]),
              icon: Icons.tune,
              lit: ops[i] == active,
              color: color,
              onTap: ctrl.onSetOperation == null
                  ? null
                  : () {
                      _touch();
                      ctrl.onSetOperation!(ops[i]);
                    },
            ),
      ],
    );
  }

  /// Page 2: the modes, one choice (the current one lit), in a list that scrolls vertically, with the away switch and the
  /// power button pinned under it, so they stay in reach however many modes there are.
  Widget _operationPage(HaEntityState ent, WaterHeaterControls ctrl, Color color) {
    final attrs = ent.attributes;
    final ops = orderChoices(waterHeaterOperations(attrs));
    final active = (attrs['operation_mode'] ?? ent.state).toString();
    final offline = _unavailable(ent);
    final off = waterHeaterIsOff(ent.state);
    final away = waterHeaterAway(attrs);
    final pinned = <Widget>[
      if (_caps.canSetAway && !off)
        ChoiceCell(
          key: const Key('water_heater_popup_away'),
          label: away ? t('water_heater.away_on') : t('water_heater.away_off'),
          icon: Icons.luggage,
          lit: away,
          color: color,
          onTap: (offline || ctrl.onSetAway == null)
              ? null
              : () {
                  _touch();
                  ctrl.onSetAway!(!away);
                },
        ),
      if (_showPower && !off)
        ChoiceCell(
          key: const Key('water_heater_popup_power'),
          label: t('water_heater.turn_off'),
          icon: Icons.power_settings_new,
          lit: false,
          color: color,
          onTap: (offline || ctrl.onTurnOff == null)
              ? null
              : () {
                  _touch();
                  ctrl.onTurnOff!();
                },
        ),
    ];
    return Column(
      children: [
        Text(t('water_heater.modes'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Expanded(
          child: CellList(
            keyName: 'water_heater_popup_mode',
            cells: [
              for (var i = 0; i < ops.length; i++)
                ChoiceCell(
                  key: Key('water_heater_popup_mode_$i'),
                  scrollLabel: true,
                  label: waterHeaterOperationLabel(ops[i]),
                  icon: Icons.tune,
                  lit: ops[i] == active,
                  color: color,
                  onTap: ctrl.onSetOperation == null
                      ? null
                      : () {
                          _touch();
                          ctrl.onSetOperation!(ops[i]);
                        },
                ),
            ],
          ),
        ),
        if (pinned.isNotEmpty) ...[const SizedBox(height: 8), ButtonRow(children: pinned)],
      ],
    );
  }
}

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'climate_widget.dart';
import 'popup_controls.dart';

/// What a remote Home Assistant `climate` entity can do, from the capabilities the integration sends.
class ClimateCapabilities {
  final Set<String> capabilities;

  const ClimateCapabilities(this.capabilities);

  factory ClimateCapabilities.fromHaEntity(HaEntityState ent) => ClimateCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canSetMode => has('hvac_mode');
  bool get canSetTemperature => has('target_temperature');
  bool get canSetRange => has('target_temperature_range');
  bool get canSetHumidity => has('target_humidity');
  bool get canSetFan => has('fan_mode');
  bool get canSetPreset => has('preset_mode');
  bool get canSetSwing => has('swing_mode');
  bool get canSetSwingH => has('swing_horizontal_mode');
  bool get canTurnOn => has('turn_on');
  bool get canTurnOff => has('turn_off');
  bool get hasAnyInteractive =>
      canSetMode ||
      canSetTemperature ||
      canSetRange ||
      canSetHumidity ||
      canSetFan ||
      canSetPreset ||
      canSetSwing ||
      canSetSwingH ||
      canTurnOn ||
      canTurnOff;
}

/// Action callbacks for a controllable [ClimateCard] and [ClimateControlPopup].
class ClimateControls {
  final ClimateCapabilities capabilities;
  final ClimateControls Function(HaEntityState ent)? forEntity;
  final ValueChanged<double>? onSetTemperature;
  final void Function(double low, double high)? onSetRange;
  final ValueChanged<String>? onSetHvacMode;
  final ValueChanged<int>? onSetHumidity;
  final ValueChanged<String>? onSetFanMode;
  final ValueChanged<String>? onSetPreset;
  final ValueChanged<String>? onSetSwing;
  final ValueChanged<String>? onSetSwingH;
  final VoidCallback? onTurnOn;
  final VoidCallback? onTurnOff;

  const ClimateControls({
    required this.capabilities,
    this.forEntity,
    this.onSetTemperature,
    this.onSetRange,
    this.onSetHvacMode,
    this.onSetHumidity,
    this.onSetFanMode,
    this.onSetPreset,
    this.onSetSwing,
    this.onSetSwingH,
    this.onTurnOn,
    this.onTurnOff,
  });

  factory ClimateControls.forHaEntity(
    HaEntityState ent, {
    ClimateCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? ClimateCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'climate', service, data);
      }
    }

    return ClimateControls(
      capabilities: caps,
      forEntity: (next) => ClimateControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onSetTemperature:
          (caps.canSetTemperature || caps.canSetRange) ? (v) => send('set_temperature', {'temperature': v}) : null,
      onSetRange: caps.canSetRange ? (lo, hi) => send('set_temperature', {'target_temp_low': lo, 'target_temp_high': hi}) : null,
      onSetHvacMode: caps.canSetMode ? (m) => send('set_hvac_mode', {'hvac_mode': m}) : null,
      onSetHumidity: caps.canSetHumidity ? (h) => send('set_humidity', {'humidity': h}) : null,
      onSetFanMode: caps.canSetFan ? (m) => send('set_fan_mode', {'fan_mode': m}) : null,
      onSetPreset: caps.canSetPreset ? (m) => send('set_preset_mode', {'preset_mode': m}) : null,
      onSetSwing: caps.canSetSwing ? (m) => send('set_swing_mode', {'swing_mode': m}) : null,
      onSetSwingH: caps.canSetSwingH ? (m) => send('set_swing_horizontal_mode', {'swing_horizontal_mode': m}) : null,
      onTurnOn: caps.canTurnOn ? () => send('turn_on') : null,
      onTurnOff: caps.canTurnOff ? () => send('turn_off') : null,
    );
  }
}

double? _num(Object? raw) => raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '');

/// The choices a climate lists for [key] (`hvac_modes`, `fan_modes`...), empty when it lists none.
List<String> climateOptions(Map<String, dynamic> attrs, String key) {
  final raw = attrs[key];
  if (raw is! List) return const [];
  return [for (final m in raw) if (m is String && m.trim().isNotEmpty) m];
}

/// A mode as it is shown: `on_low` is `On low`. Home Assistant translates these; the device does not have those words, so
/// it words the raw key.
String climateOptionLabel(String raw) {
  final p = raw.trim().replaceAll('_', ' ');
  if (p.isEmpty) return p;
  return p == p.toLowerCase() ? p[0].toUpperCase() + p.substring(1) : p;
}

/// The size of one step of the temperature, 0.5 for Celsius and 1 for Fahrenheit when the entity does not say.
double climateTempStep(Map<String, dynamic> attrs, String unit) {
  final step = _num(attrs['target_temp_step']) ?? _num(attrs['target_temperature_step']);
  if (step != null && step > 0) return step;
  return unit.contains('F') ? 1.0 : 0.5;
}

/// True when the target is a range (a low and a high) rather than one temperature.
bool climateUsesRange(ClimateCapabilities caps, String hvacMode, Map<String, dynamic> attrs) {
  if (!caps.canSetRange) return false;
  if (!caps.canSetTemperature) return true;
  return hvacMode.trim().toLowerCase() == 'heat_cool' && _num(attrs['target_temp_low']) != null;
}

IconData climateModeIcon(String mode) {
  switch (mode.trim().toLowerCase()) {
    case 'off':
      return Icons.power_settings_new;
    case 'heat':
      return Icons.local_fire_department;
    case 'cool':
      return Icons.ac_unit;
    case 'heat_cool':
      return Icons.thermostat;
    case 'auto':
      return Icons.autorenew;
    case 'dry':
      return Icons.water_drop_outlined;
    case 'fan_only':
      return Icons.air;
    default:
      return Icons.tune;
  }
}

/// Popup for a controllable climate entity. One page per thing to set, in this order: the temperature, the mode, the fan,
/// the preset, the swing, the horizontal swing, the humidity. A page is a setpoint with big `-` / `+` buttons, or a grid of
/// at most 2 columns by 5 rows of big buttons (more scroll). Swipe sideways, or `prev` / `next` from the web console's
/// LCD mirror, to change page. Swipe up, the close button, or 12 s without a touch closes it.
class ClimateControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final ClimateControls controls;

  const ClimateControlPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<ClimateControlPopup> createState() => _ClimateControlPopupState();
}

enum _Page { temperature, mode, fan, preset, swing, swingH, humidity }

class _ClimateControlPopupState extends State<ClimateControlPopup> {
  late final ClimateCapabilities _caps;
  late final List<_Page> _order;
  late final bool _foldModes; // the modes are a row on the temperature page, not a page
  VoidCallback _touch = () {};

  @override
  void initState() {
    super.initState();
    // The pages are fixed when the popup opens, so the dots and the order do not move while it is open.
    _caps = widget.controls.capabilities;
    // A thermostat with one setpoint, a few modes (a heat pump: Heat and Off) and nothing else needs no page for them:
    // the modes are one row under the setpoint, and the popup is a single page.
    final modeCount = climateOptions(widget.entity.attributes, 'hvac_modes').length;
    _foldModes = _caps.canSetTemperature &&
        !_caps.canSetRange &&
        _caps.canSetMode &&
        modeCount > 0 &&
        modeCount <= 3 &&
        !(_caps.canSetFan || _caps.canSetPreset || _caps.canSetSwing || _caps.canSetSwingH || _caps.canSetHumidity);
    _order = [
      if (_caps.canSetTemperature || _caps.canSetRange) _Page.temperature,
      if (_caps.canSetMode && !_foldModes) _Page.mode,
      if (_caps.canSetFan) _Page.fan,
      if (_caps.canSetPreset) _Page.preset,
      if (_caps.canSetSwing) _Page.swing,
      if (_caps.canSetSwingH) _Page.swingH,
      if (_caps.canSetHumidity) _Page.humidity,
    ];
  }

  void _resetInactivityTimer() => _touch();

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'climate',
      title: widget.title,
      fallbackTitle: t('name.climate'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => widget.hasCustomAccent
          ? widget.accentColor
          : climateStatusColor((ent.attributes['hvac_action'] ?? '').toString(), ent.state),
      pageCount: _order.length,
      pageBuilder: (i, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        return _pageFor(_order[i], ent, ctrl, color);
      },
    );
  }

  Widget _pageFor(_Page page, HaEntityState ent, ClimateControls ctrl, Color color) {
    final attrs = ent.attributes;
    switch (page) {
      case _Page.temperature:
        return _temperaturePage(ent, ctrl, color);
      case _Page.mode:
        return _optionPage(
          label: t('climate.mode'),
          keyPrefix: 'climate_popup_mode',
          items: climateOptions(attrs, 'hvac_modes'),
          active: ent.state,
          labelOf: (m) => climateActionLabel('', m),
          iconOf: (m) => climateModeIcon(m),
          iconSvgOf: (m) => _controlIcon(attrs, 'hvac_$m'),
          onPick: ctrl.onSetHvacMode,
          color: color,
        );
      case _Page.fan:
        return _optionPage(
          label: t('climate.fan'),
          levels: true,
          keyPrefix: 'climate_popup_fan',
          items: climateOptions(attrs, 'fan_modes'),
          active: (attrs['fan_mode'] ?? '').toString(),
          labelOf: climateOptionLabel,
          onPick: ctrl.onSetFanMode,
          color: color,
        );
      case _Page.preset:
        return _optionPage(
          label: t('climate.preset'),
          keyPrefix: 'climate_popup_preset',
          items: climateOptions(attrs, 'preset_modes'),
          active: (attrs['preset_mode'] ?? '').toString(),
          labelOf: climateOptionLabel,
          onPick: ctrl.onSetPreset,
          color: color,
        );
      case _Page.swing:
        return _optionPage(
          label: t('climate.swing'),
          levels: true,
          keyPrefix: 'climate_popup_swing',
          items: climateOptions(attrs, 'swing_modes'),
          active: (attrs['swing_mode'] ?? '').toString(),
          labelOf: climateOptionLabel,
          onPick: ctrl.onSetSwing,
          color: color,
        );
      case _Page.swingH:
        return _optionPage(
          label: t('climate.swing_h'),
          levels: true,
          keyPrefix: 'climate_popup_swing_h',
          items: climateOptions(attrs, 'swing_horizontal_modes'),
          active: (attrs['swing_horizontal_mode'] ?? '').toString(),
          labelOf: climateOptionLabel,
          onPick: ctrl.onSetSwingH,
          color: color,
        );
      case _Page.humidity:
        return _humidityPage(ent, ctrl, color);
    }
  }

  String? _controlIcon(Map<String, dynamic> attrs, String key) {
    final icons = attrs['control_icons'];
    final path = icons is Map ? icons[key] : null;
    return path is String && path.isNotEmpty ? path : null;
  }

  // ---- the temperature page -------------------------------------------------------------------------------------

  Widget _temperaturePage(HaEntityState ent, ClimateControls ctrl, Color color) {
    final attrs = ent.attributes;
    final unit = (attrs['temperature_unit'] ?? ent.unit).toString().trim();
    final suffix = unit.isNotEmpty ? unit : '°';
    final hvacAction = (attrs['hvac_action'] ?? '').toString();
    final cur = _num(attrs['current_temperature']);
    final off = ent.state.trim().toLowerCase() == 'off';
    final min = _num(attrs['min_temp']) ?? 7;
    final max = _num(attrs['max_temp']) ?? 35;
    final step = climateTempStep(attrs, unit);
    String fmt(double v) => '${ClimateCard.formatTemp(v)}$suffix';

    final header = Row(
      children: [
        ClimateStatusIcon(hvacAction: hvacAction, hvacMode: ent.state, color: color, size: 30, animate: false),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (cur != null)
                Text(
                  fmt(cur),
                  key: const Key('climate_popup_current'),
                  style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700, height: 1.0),
                ),
              // With no reading the action is the header, not a small line under nothing.
              Text(
                climateActionLabel(hvacAction, ent.state, ent.labels),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: cur != null ? 12 : 18, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ],
    );

    if (off) {
      // Off: nothing to set. A prompt to turn it on (or, without that, to pick a mode on the next page).
      return Column(
        children: [
          header,
          const SizedBox(height: 10),
          Expanded(
            child: GestureDetector(
              key: const Key('climate_popup_turn_on'),
              behavior: HitTestBehavior.opaque,
              onTap: ctrl.onTurnOn == null
                  ? null
                  : () {
                      _resetInactivityTimer();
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
                        ctrl.onTurnOn != null ? t('climate.turn_on') : t('climate.pick_mode'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_foldModes) ...[const SizedBox(height: 8), _modeRow(ent, ctrl, color)],
        ],
      );
    }

    if (climateUsesRange(_caps, ent.state, attrs)) {
      final lo = _num(attrs['target_temp_low']) ?? min;
      final hi = _num(attrs['target_temp_high']) ?? max;
      return Column(
        children: [
          header,
          const SizedBox(height: 8),
          Expanded(
            child: SetpointStepper(
              key: const Key('climate_popup_low'),
              keyName: 'climate_popup_low',
              label: t('climate.heat_to'),
              value: lo,
              min: min,
              max: (hi - step).clamp(min, max).toDouble(),
              step: step,
              format: fmt,
              valueSize: 26,
              color: climateStatusColor('heating', ''),
              onTouch: _resetInactivityTimer,
              onCommit: (v) => ctrl.onSetRange?.call(v, hi),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: SetpointStepper(
              key: const Key('climate_popup_high'),
              keyName: 'climate_popup_high',
              label: t('climate.cool_to'),
              value: hi,
              min: (lo + step).clamp(min, max).toDouble(),
              max: max,
              step: step,
              format: fmt,
              valueSize: 26,
              color: climateStatusColor('cooling', ''),
              onTouch: _resetInactivityTimer,
              onCommit: (v) => ctrl.onSetRange?.call(lo, v),
            ),
          ),
        ],
      );
    }

    final target = _num(attrs['temperature']) ?? cur ?? min;
    return Column(
      children: [
        header,
        const SizedBox(height: 8),
        Expanded(
          child: SetpointStepper(
            key: const Key('climate_popup_target'),
            keyName: 'climate_popup_target',
            label: t('climate.target'),
            value: target,
            min: min,
            max: max,
            step: step,
            format: fmt,
            color: color,
            onTouch: _resetInactivityTimer,
            onCommit: (v) => ctrl.onSetTemperature?.call(v),
          ),
        ),
        if (_foldModes) ...[const SizedBox(height: 8), _modeRow(ent, ctrl, color)],
      ],
    );
  }

  /// The modes as one row of big buttons under the setpoint (`_foldModes`), the active one lit.
  Widget _modeRow(HaEntityState ent, ClimateControls ctrl, Color color) {
    final modes = orderChoices(climateOptions(ent.attributes, 'hvac_modes'));
    return ButtonRow(
      children: [
        for (var i = 0; i < modes.length; i++)
          ChoiceCell(
            key: Key('climate_popup_mode_$i'),
            label: climateActionLabel('', modes[i]),
            icon: climateModeIcon(modes[i]),
            iconSvg: _controlIcon(ent.attributes, 'hvac_${modes[i]}'),
            lit: modes[i] == ent.state,
            color: color,
            onTap: ctrl.onSetHvacMode == null
                ? null
                : () {
                    _resetInactivityTimer();
                    ctrl.onSetHvacMode!(modes[i]);
                  },
          ),
      ],
    );
  }

  // ---- the humidity page ----------------------------------------------------------------------------------------

  Widget _humidityPage(HaEntityState ent, ClimateControls ctrl, Color color) {
    final attrs = ent.attributes;
    final min = _num(attrs['min_humidity']) ?? 0;
    final max = _num(attrs['max_humidity']) ?? 100;
    final step = _num(attrs['target_humidity_step']) ?? 1;
    final cur = _num(attrs['current_humidity']);
    final target = _num(attrs['humidity']) ?? cur ?? min;
    return Column(
      children: [
        Text(t('climate.target_humidity'),
            style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        if (cur != null)
          Text(t('climate.humidity_now', {'value': ClimateCard.formatTemp(cur)}),
              key: const Key('climate_popup_humidity_now'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
        const SizedBox(height: 6),
        Expanded(
          child: SetpointStepper(
            key: const Key('climate_popup_humidity'),
            keyName: 'climate_popup_humidity',
            value: target,
            min: min,
            max: max,
            step: step,
            format: (v) => '${v.round()}%',
            color: color,
            onTouch: _resetInactivityTimer,
            onCommit: (v) => ctrl.onSetHumidity?.call(v.round()),
          ),
        ),
      ],
    );
  }

  // ---- the option pages -----------------------------------------------------------------------------------------

  /// A page of choices: a title and the grid of big buttons, the active one lit.
  Widget _optionPage({
    required String label,
    required String keyPrefix,
    required List<String> items,
    required String active,
    required String Function(String) labelOf,
    IconData Function(String)? iconOf,
    String? Function(String)? iconSvgOf,
    required ValueChanged<String>? onPick,
    required Color color,
    bool levels = false,
  }) {
    return Column(
      children: [
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Expanded(
          child: OptionList(
            keyPrefix: keyPrefix,
            items: items,
            active: active,
            labelOf: labelOf,
            iconOf: iconOf,
            iconSvgOf: iconSvgOf,
            onPick: onPick,
            onTouch: _resetInactivityTimer,
            color: color,
            levels: levels,
          ),
        ),
      ],
    );
  }
}

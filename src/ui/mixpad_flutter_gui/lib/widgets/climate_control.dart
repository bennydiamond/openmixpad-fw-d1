import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import '../services/ui_ipc_service.dart';
import 'climate_widget.dart';
import 'marquee_text.dart';
import 'popup_swipe.dart';
import 'svg_icon.dart';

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

/// A big `-` or `+` button: a tap steps once, holding steps on repeat. Taps are `onTap` / `onLongPress`, so a swipe
/// between pages that starts on it does not step.
class _StepButton extends StatefulWidget {
  final IconData icon;
  final Color color;
  final VoidCallback? onStep;

  const _StepButton({super.key, required this.icon, required this.color, required this.onStep});

  @override
  State<_StepButton> createState() => _StepButtonState();
}

class _StepButtonState extends State<_StepButton> {
  Timer? _repeat;

  void _stop() {
    _repeat?.cancel();
    _repeat = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onStep = widget.onStep;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onStep,
      onLongPressStart: onStep == null
          ? null
          : (_) {
              onStep();
              _repeat = Timer.periodic(const Duration(milliseconds: 140), (_) => onStep());
            },
      onLongPressEnd: (_) => _stop(),
      onLongPressCancel: _stop,
      child: Container(
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: onStep == null ? 0.06 : 0.20),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: onStep == null ? Colors.white12 : widget.color.withValues(alpha: 0.7)),
        ),
        child: Center(child: Icon(widget.icon, color: onStep == null ? Colors.white30 : Colors.white, size: 30)),
      ),
    );
  }
}

/// A value with a big `-` and a big `+` under it. The value changes on the screen at once and is sent 600 ms after the
/// last tap (and when the popup closes), so stepping from 20 to 22.5 sends one call, not five.
class _SetpointStepper extends StatefulWidget {
  final double value;
  final double min;
  final double max;
  final double step;
  final String Function(double) format;
  final ValueChanged<double> onCommit;
  final VoidCallback onTouch;
  final Color color;
  final String? label;
  final double valueSize;
  final String keyName;

  const _SetpointStepper({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.format,
    required this.onCommit,
    required this.onTouch,
    required this.color,
    required this.keyName,
    this.label,
    this.valueSize = 40,
  });

  @override
  State<_SetpointStepper> createState() => _SetpointStepperState();
}

class _SetpointStepperState extends State<_SetpointStepper> {
  double? _pending;
  Timer? _commitTimer;
  Timer? _clearTimer;

  @override
  void didUpdateWidget(covariant _SetpointStepper old) {
    super.didUpdateWidget(old);
    // Home Assistant has answered with the value we sent: show its value again.
    final p = _pending;
    if (p != null && _commitTimer?.isActive != true && (widget.value - p).abs() < widget.step / 2) {
      _pending = null;
    }
  }

  @override
  void dispose() {
    if (_commitTimer?.isActive == true) {
      _commitTimer!.cancel();
      final p = _pending;
      if (p != null) widget.onCommit(p);
    }
    _clearTimer?.cancel();
    super.dispose();
  }

  double get _shown => _pending ?? widget.value;

  void _bump(int dir) {
    widget.onTouch();
    final next = ((_shown + dir * widget.step) * 100).round() / 100;
    final clamped = next.clamp(widget.min, widget.max).toDouble();
    if (clamped == _shown) return;
    setState(() => _pending = clamped);
    _clearTimer?.cancel();
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(milliseconds: 600), _commit);
  }

  void _commit() {
    final p = _pending;
    if (p == null) return;
    widget.onCommit(p);
    // Keep showing what was asked for until Home Assistant echoes it, but not for ever.
    _clearTimer?.cancel();
    _clearTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _pending = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final canDown = _shown - widget.step >= widget.min - 1e-9;
    final canUp = _shown + widget.step <= widget.max + 1e-9;
    return Column(
      children: [
        if (widget.label != null)
          Text(widget.label!, style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            widget.format(_shown),
            key: Key('${widget.keyName}_value'),
            style: TextStyle(color: Colors.white, fontSize: widget.valueSize, fontWeight: FontWeight.w700, height: 1.1),
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: _StepButton(
                  key: Key('${widget.keyName}_minus'),
                  icon: Icons.remove,
                  color: widget.color,
                  onStep: canDown ? () => _bump(-1) : null,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StepButton(
                  key: Key('${widget.keyName}_plus'),
                  icon: Icons.add,
                  color: widget.color,
                  onStep: canUp ? () => _bump(1) : null,
                ),
              ),
            ],
          ),
        ),
      ],
    );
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
  Timer? _inactivityTimer;
  final PageController _pages = LoopingPageView.newController();
  final Map<String, ScrollController> _scrolls = {}; // one per scrolling page: a controller serves one list
  VoidCallback? _unregisterPopupNav;
  late final ClimateCapabilities _caps;
  late final List<_Page> _order;
  late final bool _foldModes; // the modes are a row on the temperature page, not a page
  int _page = 0;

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
    _unregisterPopupNav = PopupNavigation.register(_handleRemotePageStep);
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _unregisterPopupNav?.call();
    _inactivityTimer?.cancel();
    _pages.dispose();
    for (final c in _scrolls.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool _handleRemotePageStep(int delta) {
    if (!mounted) return false;
    _resetInactivityTimer();
    final next = PopupNavigation.stepLooping(_pages, pageCount: _order.length, delta: delta);
    if (next != _page) setState(() => _page = next);
    return true;
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), _close);
  }

  void _close() {
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.entityListenable;
    if (listenable == null) return _buildWithEntity(widget.entity);
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (context, map, _) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
    if (widget.controls.forEntity != null && !ent.controllable) {
      // Remote control was withdrawn while the popup was open: leave rather than show dead buttons.
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
    final attrs = ent.attributes;
    final hvacAction = (attrs['hvac_action'] ?? '').toString();
    final color = widget.hasCustomAccent ? widget.accentColor : climateStatusColor(hvacAction, ent.state);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('climate_details_popup'),
        onClose: _close,
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            // The pages reach from edge to edge, so a swipe can start anywhere; the side margin belongs to the title and
            // to each page, whose backdrop swipes with it.
            child: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 10),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: MarqueeText(
                            key: const Key('climate_popup_title'),
                            text: widget.title.isNotEmpty ? widget.title : t('name.climate'),
                            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          key: const Key('climate_popup_close'),
                          onTap: _close,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(Icons.close, color: Colors.white70, size: 16),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: LoopingPageView(
                      key: const Key('climate_popup_pages'),
                      controller: _pages,
                      onPageChanged: (i) {
                        _resetInactivityTimer();
                        setState(() => _page = i);
                      },
                      children: [
                        for (final p in _order)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Container(
                              width: double.infinity,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [color.withValues(alpha: 0.18), const Color(0xFF141418)],
                                ),
                                borderRadius: BorderRadius.circular(14.0),
                                border: Border.all(color: color.withValues(alpha: 0.45)),
                              ),
                              padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                              child: _pageFor(p, ent, ctrl, color),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_order.length > 1) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < _order.length; i++)
                          Container(
                            width: 6,
                            height: 6,
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: i == _page ? Colors.white : Colors.white24,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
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
              Text(
                cur != null ? fmt(cur) : '--',
                key: const Key('climate_popup_current'),
                style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700, height: 1.0),
              ),
              Text(
                climateActionLabel(hvacAction, ent.state, ent.labels),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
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
            child: _SetpointStepper(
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
            child: _SetpointStepper(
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
          child: _SetpointStepper(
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
    final modes = climateOptions(ent.attributes, 'hvac_modes');
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          for (var i = 0; i < modes.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(
              child: GestureDetector(
                key: Key('climate_popup_mode_$i'),
                behavior: HitTestBehavior.opaque,
                onTap: ctrl.onSetHvacMode == null
                    ? null
                    : () {
                        _resetInactivityTimer();
                        ctrl.onSetHvacMode!(modes[i]);
                      },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  decoration: BoxDecoration(
                    color: modes[i] == ent.state ? color.withValues(alpha: 0.28) : Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: modes[i] == ent.state ? color : Colors.white24),
                  ),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LightIcon(
                            iconSvgPath: _controlIcon(ent.attributes, 'hvac_${modes[i]}'),
                            color: Colors.white,
                            size: 18,
                            fallbackIcon: climateModeIcon(modes[i]),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            climateActionLabel('', modes[i]),
                            maxLines: 1,
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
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
          child: _SetpointStepper(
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

  /// A page of choices: a grid of 2 columns by up to 5 rows of big buttons, the active one lit; more than 10 scroll.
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
  }) {
    Widget cell(int i) {
      final m = items[i];
      final lit = m == active;
      return GestureDetector(
        key: Key('${keyPrefix}_$i'),
        behavior: HitTestBehavior.opaque,
        onTap: onPick == null
            ? null
            : () {
                _resetInactivityTimer();
                onPick(m);
              },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          decoration: BoxDecoration(
            color: lit ? color.withValues(alpha: 0.28) : Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: lit ? color : Colors.white24),
          ),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (iconOf != null) ...[
                    LightIcon(iconSvgPath: iconSvgOf?.call(m), color: Colors.white, size: 18, fallbackIcon: iconOf(m)),
                    const SizedBox(height: 2),
                  ],
                  Text(
                    labelOf(m),
                    maxLines: 1,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final rows = (items.length + 1) ~/ 2;
    final Widget grid = rows <= 5
        ? Column(
            key: Key('${keyPrefix}_grid'),
            children: [
              for (var r = 0; r < rows; r++) ...[
                if (r > 0) const SizedBox(height: 6),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: cell(r * 2)),
                      const SizedBox(width: 6),
                      Expanded(child: r * 2 + 1 < items.length ? cell(r * 2 + 1) : const SizedBox.shrink()),
                    ],
                  ),
                ),
              ],
            ],
          )
        : ScrollbarTheme(
            data: const ScrollbarThemeData(thickness: WidgetStatePropertyAll(4), radius: Radius.circular(2)),
            child: Scrollbar(
              controller: _scrolls.putIfAbsent(keyPrefix, ScrollController.new),
              thumbVisibility: true,
              child: ListView.separated(
                key: Key('${keyPrefix}_grid'),
                controller: _scrolls[keyPrefix],
                padding: const EdgeInsets.only(right: 14),
                itemCount: rows,
                separatorBuilder: (_, __) => const SizedBox(height: 6),
                itemBuilder: (_, r) => SizedBox(
                  height: 44,
                  child: Row(
                    children: [
                      Expanded(child: cell(r * 2)),
                      const SizedBox(width: 6),
                      Expanded(child: r * 2 + 1 < items.length ? cell(r * 2 + 1) : const SizedBox.shrink()),
                    ],
                  ),
                ),
              ),
            ),
          );
    return Column(
      children: [
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Expanded(child: grid),
      ],
    );
  }
}

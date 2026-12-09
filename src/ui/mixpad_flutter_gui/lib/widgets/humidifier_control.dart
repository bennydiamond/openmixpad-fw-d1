import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'humidifier_widget.dart';
import 'popup_controls.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';

/// What a remote Home Assistant `humidifier` entity can do, from the capabilities the integration sends.
class HumidifierCapabilities {
  final Set<String> capabilities;

  const HumidifierCapabilities(this.capabilities);

  factory HumidifierCapabilities.fromHaEntity(HaEntityState ent) => HumidifierCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canToggle => has('toggle');
  bool get canSetHumidity => has('set_humidity');
  bool get canSetMode => has('mode');
  bool get hasAnyInteractive => canToggle || canSetHumidity || canSetMode;
}

/// Action callbacks for a controllable [HumidifierCard] and [HumidifierControlPopup].
class HumidifierControls {
  final HumidifierCapabilities capabilities;
  final HumidifierControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onToggle;
  final VoidCallback? onTurnOn;
  final VoidCallback? onTurnOff;
  final ValueChanged<int>? onSetHumidity;
  final ValueChanged<String>? onSetMode;

  const HumidifierControls({
    required this.capabilities,
    this.forEntity,
    this.onToggle,
    this.onTurnOn,
    this.onTurnOff,
    this.onSetHumidity,
    this.onSetMode,
  });

  factory HumidifierControls.forHaEntity(
    HaEntityState ent, {
    HumidifierCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? HumidifierCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'humidifier', service, data);
      }
    }

    return HumidifierControls(
      capabilities: caps,
      forEntity: (next) => HumidifierControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onToggle: caps.canToggle ? () => send('toggle') : null,
      onTurnOn: caps.canToggle ? () => send('turn_on') : null,
      onTurnOff: caps.canToggle ? () => send('turn_off') : null,
      onSetHumidity: caps.canSetHumidity ? (h) => send('set_humidity', {'humidity': h}) : null,
      onSetMode: caps.canSetMode ? (m) => send('set_mode', {'mode': m}) : null,
    );
  }
}

/// The modes the humidifier lists, empty when it lists none.
List<String> humidifierModes(Map<String, dynamic> attrs) {
  final raw = attrs['available_modes'];
  if (raw is! List) return const [];
  return [for (final m in raw) if (m is String && m.trim().isNotEmpty) m];
}

/// A mode as it is shown: `sleep` is `Sleep`, `low_noise` is `Low noise`.
String humidifierModeLabel(String raw) {
  final p = raw.trim().replaceAll('_', ' ');
  if (p.isEmpty) return p;
  return p == p.toLowerCase() ? p[0].toUpperCase() + p.substring(1) : p;
}

double? _num(Object? raw) => raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '');

/// Popup for a controllable humidifier. Page 1 is the target humidity (big `-` and `+`) with the current humidity and
/// what the device is doing above it, and a power button under it. With one or two modes they are buttons beside the
/// power button; with more they are a page of their own, a grid of at most 2 columns by 5 rows. Off, page 1 is one big
/// `Turn on` button.
class HumidifierControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final HumidifierControls controls;

  const HumidifierControlPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<HumidifierControlPopup> createState() => _HumidifierControlPopupState();
}

class _HumidifierControlPopupState extends State<HumidifierControlPopup> {
  late final HumidifierCapabilities _caps;
  late final bool _hasModes;
  late final bool _foldModes; // the modes are buttons beside the power button, not a page
  VoidCallback _touch = () {};

  @override
  void initState() {
    super.initState();
    _caps = widget.controls.capabilities;
    final modeCount = humidifierModes(widget.entity.attributes).length;
    _hasModes = _caps.canSetMode && modeCount > 0;
    _foldModes = _hasModes && modeCount <= 2;
  }

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'humidifier',
      title: widget.title,
      fallbackTitle: t('name.humidifier'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => widget.hasCustomAccent ? widget.accentColor : humidifierColor(ent.state, ent.attributes),
      pageCount: (_hasModes && !_foldModes) ? 2 : 1,
      pageBuilder: (i, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        return i == 0 ? _humidityPage(ent, ctrl, color) : _modePage(ent, ctrl, color);
      },
    );
  }

  bool _unavailable(String state) {
    final s = state.trim().toLowerCase();
    return s.isEmpty || s == 'unknown' || s == 'unavailable';
  }

  Widget _humidityPage(HaEntityState ent, HumidifierControls ctrl, Color color) {
    final attrs = ent.attributes;
    final on = humidifierIsOn(ent.state);
    final offline = _unavailable(ent.state);
    final current = humidityPercent(attrs['current_humidity']);
    final action = humidifierActionLabel(ent.state, attrs, ent.labels);

    final header = Row(
      children: [
        StatusIconAnimator(
          motion: humidifierIconMotion(ent.state, attrs),
          child: LightIcon(
            key: const Key('humidifier_popup_icon'),
            iconSvgPath: ent.iconSvg,
            color: color,
            size: 30,
            fallbackIcon: humidifierFallbackIcon(ent.state),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (current != null)
                Text(
                  '$current%',
                  key: const Key('humidifier_popup_current'),
                  style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700, height: 1.0),
                ),
              // With no reading the action is the header, not a small line under nothing.
              Text(
                action,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: current != null ? 12 : 18, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ],
    );

    if (!on) {
      // Off: nothing to set. One big button to turn it on.
      return Column(
        children: [
          header,
          const SizedBox(height: 10),
          Expanded(
            child: GestureDetector(
              key: const Key('humidifier_popup_turn_on'),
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
                        t('humidifier.turn_on'),
                        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final min = _num(attrs['min_humidity']) ?? 0;
    final max = _num(attrs['max_humidity']) ?? 100;
    final step = _num(attrs['target_humidity_step']) ?? 1;
    final target = _num(attrs['humidity']) ?? current?.toDouble() ?? min;
    final modes = orderChoices(humidifierModes(attrs));
    final activeMode = (attrs['mode'] ?? '').toString();
    return Column(
      children: [
        header,
        const SizedBox(height: 8),
        Expanded(
          child: SetpointStepper(
            key: const Key('humidifier_popup_target'),
            keyName: 'humidifier_popup_target',
            label: t('humidifier.target'),
            value: target,
            min: min,
            max: max,
            step: step,
            format: (v) => '${v.round()}%',
            color: color,
            onTouch: _touch,
            onCommit: (v) => ctrl.onSetHumidity?.call(v.round()),
          ),
        ),
        const SizedBox(height: 8),
        ButtonRow(
          children: [
            ChoiceCell(
              key: const Key('humidifier_popup_power'),
              label: t('humidifier.turn_off'),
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
            if (_foldModes)
              for (var i = 0; i < modes.length; i++)
                ChoiceCell(
                  key: Key('humidifier_popup_mode_$i'),
                  label: humidifierModeLabel(modes[i]),
                  icon: Icons.auto_awesome,
                  lit: modes[i] == activeMode,
                  color: color,
                  onTap: ctrl.onSetMode == null
                      ? null
                      : () {
                          _touch();
                          ctrl.onSetMode!(modes[i]);
                        },
                ),
          ],
        ),
      ],
    );
  }

  Widget _modePage(HaEntityState ent, HumidifierControls ctrl, Color color) {
    return Column(
      children: [
        Text(t('humidifier.modes'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Expanded(
          child: OptionList(
            keyPrefix: 'humidifier_popup_mode',
            items: humidifierModes(ent.attributes),
            active: (ent.attributes['mode'] ?? '').toString(),
            labelOf: humidifierModeLabel,
            iconOf: (_) => Icons.auto_awesome,
            onPick: ctrl.onSetMode,
            onTouch: _touch,
            color: color,
          ),
        ),
      ],
    );
  }
}

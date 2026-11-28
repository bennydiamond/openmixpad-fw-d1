import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'card_backdrop.dart';
import 'dimmer_slider.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';

const Color _kLightAmber = Color(0xFFFF9500);
const Color _kLightOff = Color(0xFF64748B);
const Duration _kSliderThrottle = Duration(milliseconds: 200);
const Duration _kEchoSuppressDuration = Duration(seconds: 2);

const List<({String id, List<int> rgb, Color color})> _kColorSwatches = [
  (id: 'white', rgb: [255, 255, 255], color: Color(0xFFFFFFFF)),
  (id: 'warm', rgb: [255, 214, 170], color: Color(0xFFFFD6AA)),
  (id: 'red', rgb: [255, 59, 48], color: Color(0xFFFF3B30)),
  (id: 'coral', rgb: [255, 107, 107], color: Color(0xFFFF6B6B)),
  (id: 'orange', rgb: [255, 149, 0], color: Color(0xFFFF9500)),
  (id: 'amber', rgb: [255, 204, 0], color: Color(0xFFFFCC00)),
  (id: 'lime', rgb: [163, 230, 53], color: Color(0xFFA3E635)),
  (id: 'green', rgb: [52, 211, 153], color: Color(0xFF34D399)),
  (id: 'teal', rgb: [45, 212, 191], color: Color(0xFF2DD4BF)),
  (id: 'cyan', rgb: [34, 211, 238], color: Color(0xFF22D3EE)),
  (id: 'blue', rgb: [59, 130, 246], color: Color(0xFF3B82F6)),
  (id: 'purple', rgb: [168, 85, 247], color: Color(0xFFA855F7)),
];

/// Normalized capability set for a remote Home Assistant `light` entity.
class LightCapabilities {
  final Set<String> capabilities;

  const LightCapabilities(this.capabilities);

  factory LightCapabilities.fromHaEntity(HaEntityState ent) => LightCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canOnOff => has('on_off');
  bool get canBrightness => has('brightness');
  bool get canColorTemp => has('color_temp');
  bool get canColor => has('color');
  bool get canEffect => has('effect');
  bool get canTransition => has('transition');
  bool get isEmpty => capabilities.isEmpty;
  bool get hasPopupPages => canBrightness || canColorTemp || canColor || canEffect;
}

/// Action callbacks for a controllable [RemoteLightCard] and [RemoteLightDetailsPopup].
class RemoteLightControls {
  final LightCapabilities capabilities;
  final RemoteLightControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onToggle;
  final VoidCallback? onTurnOn;
  final VoidCallback? onTurnOff;
  final ValueChanged<int>? onSetBrightnessPct;
  final ValueChanged<int>? onSetColorTemp;
  final ValueChanged<List<int>>? onSetRgb;
  final ValueChanged<String>? onSelectEffect;

  const RemoteLightControls({
    required this.capabilities,
    this.forEntity,
    this.onToggle,
    this.onTurnOn,
    this.onTurnOff,
    this.onSetBrightnessPct,
    this.onSetColorTemp,
    this.onSetRgb,
    this.onSelectEffect,
  });

  factory RemoteLightControls.forHaEntity(
    HaEntityState ent, {
    LightCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? LightCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'light', service, data);
      }
    }

    return RemoteLightControls(
      capabilities: caps,
      forEntity: (nextEnt) => RemoteLightControls.forHaEntity(nextEnt, capabilities: caps, dispatch: dispatch),
      onToggle: caps.canOnOff ? () => send('toggle') : null,
      onTurnOn: caps.canOnOff ? () => send('turn_on') : null,
      onTurnOff: caps.canOnOff ? () => send('turn_off') : null,
      onSetBrightnessPct: caps.canBrightness
          ? (pct) => send('turn_on', {'brightness_pct': pct.clamp(1, 100)})
          : null,
      onSetColorTemp: caps.canColorTemp
          ? (kelvin) => send('turn_on', {'color_temp_kelvin': kelvin})
          : null,
      onSetRgb: caps.canColor
          ? (rgb) => send('turn_on', {'rgb_color': rgb})
          : null,
      onSelectEffect: caps.canEffect
          ? (effect) => send('turn_on', {'effect': effect})
          : null,
    );
  }
}

/// Localized status label for a Home Assistant `light` entity.
String lightStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final lower = state.trim().toLowerCase();
  final english = haEnglishWord('light.', '', 'state', lower);
  if (english != null) return english;
  switch (lower) {
    case 'on':
      return t('state.on');
    case 'off':
      return t('main.off');
    case '':
    case 'unknown':
    case 'unavailable':
      return t('state.unavailable');
    default:
      return state;
  }
}

/// Returns brightness as `1..100` when reported in `attributes['brightness']` (`0..255`), or `null`.
int? lightBrightnessPct(HaEntityState ent) {
  final raw = ent.attributes['brightness'];
  if (raw is! num) return null;
  if (raw <= 0) return 0;
  return ((raw * 100) / 255).round().clamp(1, 100);
}

/// Derives a display color from `rgb_color` or `color_temp_kelvin` while the light is `on`.
Color lightColorFromAttributes(HaEntityState ent, {Color fallback = _kLightAmber}) {
  if (ent.state.trim().toLowerCase() != 'on') return _kLightOff;
  final rawRgb = ent.attributes['rgb_color'];
  if (rawRgb is List && rawRgb.length == 3 && rawRgb.every((e) => e is num)) {
    final r = (rawRgb[0] as num).round().clamp(0, 255);
    final g = (rawRgb[1] as num).round().clamp(0, 255);
    final b = (rawRgb[2] as num).round().clamp(0, 255);
    if (r + g + b > 30) {
      return Color.fromARGB(255, r, g, b);
    }
  }
  final kelvin = ent.attributes['color_temp_kelvin'];
  if (kelvin is num && kelvin > 0) {
    final tNorm = ((kelvin - 2200) / (6500 - 2200)).clamp(0.0, 1.0);
    if (tNorm < 0.5) {
      return Color.lerp(const Color(0xFFFF9500), const Color(0xFFFFF1D6), tNorm * 2.0)!;
    }
    return Color.lerp(const Color(0xFFFFF1D6), const Color(0xFF93C5FD), (tNorm - 0.5) * 2.0)!;
  }
  return fallback;
}

/// 1u/2u/3u card for remote Home Assistant `light.*` entities.
class RemoteLightCard extends StatefulWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final RemoteLightControls? controls;

  const RemoteLightCard({
    super.key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
  });

  @override
  State<RemoteLightCard> createState() => _RemoteLightCardState();
}

class _RemoteLightCardState extends State<RemoteLightCard> {
  final ValueNotifier<double?> _previewLevel = ValueNotifier<double?>(null);
  Timer? _throttleTimer;
  int? _pendingPct;
  DateTime? _echoSuppressUntil;

  @override
  void dispose() {
    _throttleTimer?.cancel();
    _previewLevel.dispose();
    super.dispose();
  }

  void _sendBrightnessThrottled(int pct, RemoteLightControls ctrl) {
    _pendingPct = pct;
    if (_throttleTimer?.isActive ?? false) return;
    ctrl.onSetBrightnessPct?.call(pct);
    _pendingPct = null;
    _throttleTimer = Timer(_kSliderThrottle, () {
      final trailing = _pendingPct;
      if (trailing != null) {
        _pendingPct = null;
        ctrl.onSetBrightnessPct?.call(trailing);
      }
    });
  }

  void _flushBrightnessOnRelease(int pct, RemoteLightControls ctrl) {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _pendingPct = null;
    _echoSuppressUntil = DateTime.now().add(_kEchoSuppressDuration);
    ctrl.onSetBrightnessPct?.call(pct);
    _previewLevel.value = pct / 100.0;
  }

  void _openDetailsPopup(BuildContext context, HaEntityState ent, RemoteLightControls ctrl) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, __, ___) => RemoteLightDetailsPopup(
          title: widget.slot.title.trim().isNotEmpty ? widget.slot.title.trim() : ent.name,
          entity: ent,
          accentColor: widget.accentColor,
          hasCustomAccent: widget.hasCustomAccent,
          entityListenable: widget.entityListenable,
          controls: ctrl,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ent = widget.entity;
    final title = widget.slot.title.trim().isNotEmpty
        ? widget.slot.title.trim()
        : (ent != null && ent.name.isNotEmpty ? ent.name : t('name.light'));

    if (ent == null) {
      final msg = widget.isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha');
      return Container(
        key: const Key('remote_light_card'),
        decoration: cardBackdrop(null),
        padding: const EdgeInsets.all(10),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            LightIcon(
              iconSvgPath: widget.slot.icon.isNotEmpty ? widget.slot.icon : null,
              fallbackIcon: Icons.lightbulb_outline,
              size: 24,
              color: _kLightOff,
            ),
            const SizedBox(height: 6),
            MarqueeText(
              text: title,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              msg,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white54, fontSize: 10),
            ),
          ],
        ),
      );
    }

    final isOn = ent.state.trim().toLowerCase() == 'on';
    final Color activeColor = widget.hasCustomAccent
        ? widget.accentColor
        : lightColorFromAttributes(ent, fallback: _kLightAmber);
    final Color iconColor = isOn ? activeColor : _kLightOff;
    final ctrl = widget.controls;
    final caps = ctrl?.capabilities;
    final bool isInteractive = ctrl != null && caps != null && caps.canOnOff;
    final bool hasPopup = isInteractive && (caps.canBrightness || caps.canColorTemp || caps.canColor || caps.canEffect);
    final int? reportedPct = lightBrightnessPct(ent);
    final String stateWord = lightStatusLabel(ent.state, ent.labels);
    final String statusLine = (isOn && reportedPct != null && reportedPct > 0) ? '$reportedPct%' : stateWord;

    final Widget iconWidget = LightIcon(
      iconSvgPath: widget.slot.icon.isNotEmpty ? widget.slot.icon : ent.iconSvg,
      fallbackIcon: isOn ? Icons.lightbulb : Icons.lightbulb_outline,
      size: widget.slot.size == WidgetSize.small ? 24 : 30,
      color: iconColor,
    );

    if (widget.slot.size == WidgetSize.large && isInteractive && caps.canBrightness) {
      return ValueListenableBuilder<double?>(
        valueListenable: _previewLevel,
        builder: (context, preview, _) {
          final bool suppressingEcho = _echoSuppressUntil != null && DateTime.now().isBefore(_echoSuppressUntil!);
          final double effectiveSliderVal = preview ??
              (suppressingEcho ? ((reportedPct ?? 100) / 100.0) : ((reportedPct ?? (isOn ? 100 : 50)) / 100.0)).clamp(0.01, 1.0);
          final int displayPct = (effectiveSliderVal * 100).round().clamp(1, 100);
          final bool hasExtras = caps.canColorTemp || caps.canColor || caps.canEffect;

          return Container(
            key: const Key('remote_light_card'),
            decoration: cardBackdrop(isOn ? activeColor : null),
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
            child: Column(
              children: [
                GestureDetector(
                  key: const Key('light_card_power_btn'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _previewLevel.value = null;
                    _echoSuppressUntil = null;
                    ctrl.onToggle?.call();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: isOn ? activeColor.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: isOn ? activeColor : Colors.white12),
                    ),
                    child: Row(
                      children: [
                        Icon(isOn ? Icons.lightbulb : Icons.lightbulb_outline, color: iconColor, size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: MarqueeText(
                            text: title,
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isOn ? '$displayPct%' : (preview != null ? t('main.off_pct', {'pct': '$displayPct'}) : stateWord),
                          style: TextStyle(
                            color: isOn ? activeColor : Colors.white54,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: RepaintBoundary(
                    child: VerticalDimmerSlider(
                      key: const Key('remote_light_3u_slider'),
                      value: effectiveSliderVal,
                      isPowered: isOn || preview != null,
                      accentColor: activeColor,
                      onChanged: (v) {
                        _previewLevel.value = v;
                        _sendBrightnessThrottled((v * 100).round().clamp(1, 100), ctrl);
                      },
                      onChangeEnd: (v) {
                        _flushBrightnessOnRelease((v * 100).round().clamp(1, 100), ctrl);
                      },
                    ),
                  ),
                ),
                if (hasExtras) ...[
                  const SizedBox(height: 6),
                  GestureDetector(
                    key: const Key('light_card_more_btn'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _openDetailsPopup(context, ent, ctrl),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 8),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.tune, color: activeColor, size: 14),
                          const SizedBox(width: 4),
                          Text(
                            caps.canColor ? t('light.color') : (caps.canColorTemp ? t('light.color_temp') : t('light.effects')),
                            style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      );
    }

    Widget content;
    if (widget.slot.size == WidgetSize.small) {
      content = Stack(
        children: [
          Padding(
            padding: EdgeInsets.only(right: hasPopup ? 16 : 0),
            child: Row(
              children: [
                iconWidget,
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MarqueeText(
                        text: title,
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        statusLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: isOn ? activeColor : Colors.white54, fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (hasPopup)
            Positioned(
              top: 0,
              right: 0,
              child: GestureDetector(
                key: const Key('light_card_more_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _openDetailsPopup(context, ent, ctrl),
                child: const Icon(Icons.tune, color: Colors.white54, size: 13),
              ),
            ),
        ],
      );
    } else {
      content = Stack(
        children: [
          Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                iconWidget,
                const SizedBox(height: 8),
                MarqueeText(
                  text: title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  statusLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: isOn ? activeColor : Colors.white54, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          if (hasPopup && widget.slot.size == WidgetSize.medium)
            Positioned(
              top: 0,
              right: 0,
              child: GestureDetector(
                key: const Key('light_card_more_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _openDetailsPopup(context, ent, ctrl),
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.tune, color: Colors.white54, size: 16),
                ),
              ),
            ),
        ],
      );
    }

    final Widget card = Container(
      key: const Key('remote_light_card'),
      decoration: cardBackdrop(isOn ? activeColor : null),
      padding: EdgeInsets.all(widget.slot.size == WidgetSize.small ? 10 : 12),
      child: content,
    );

    if (!isInteractive) return card;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: ctrl.onToggle,
      onLongPress: hasPopup ? () => _openDetailsPopup(context, ent, ctrl) : null,
      child: card,
    );
  }
}

/// Multi-page popup for remote `light` control (Brightness, Color Temp, Color swatches, Effects).
class RemoteLightDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final RemoteLightControls controls;

  const RemoteLightDetailsPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<RemoteLightDetailsPopup> createState() => _RemoteLightDetailsPopupState();
}

class _RemoteLightDetailsPopupState extends State<RemoteLightDetailsPopup> {
  Timer? _inactivityTimer;
  Timer? _throttleTimer;
  int? _pendingPct;
  final ValueNotifier<double?> _previewLevel = ValueNotifier<double?>(null);
  late final LightCapabilities _caps;
  late final bool _hasBrightnessPage;
  late final bool _hasColorTempPage;
  late final bool _hasColorPage;
  late final bool _hasEffectsPage;
  late final PageController _pageController;
  int _pageIndex = 0;
  int _effectsPage = 0;

  static List<String> _stringList(dynamic raw) {
    if (raw is! List) return const [];
    return raw.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  }

  @override
  void initState() {
    super.initState();
    _caps = widget.controls.capabilities;
    _hasBrightnessPage = _caps.canBrightness;
    _hasColorTempPage = _caps.canColorTemp;
    _hasColorPage = _caps.canColor;
    _hasEffectsPage = _caps.canEffect && _stringList(widget.entity.attributes['effect_list']).isNotEmpty;
    _pageController = PageController();
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    _throttleTimer?.cancel();
    _previewLevel.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  void _sendBrightnessThrottled(int pct, RemoteLightControls ctrl) {
    _pendingPct = pct;
    if (_throttleTimer?.isActive ?? false) return;
    ctrl.onSetBrightnessPct?.call(pct);
    _pendingPct = null;
    _throttleTimer = Timer(_kSliderThrottle, () {
      final trailing = _pendingPct;
      if (trailing != null) {
        _pendingPct = null;
        ctrl.onSetBrightnessPct?.call(trailing);
      }
    });
  }

  void _flushBrightnessOnRelease(int pct, RemoteLightControls ctrl) {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _pendingPct = null;
    ctrl.onSetBrightnessPct?.call(pct);
    _previewLevel.value = pct / 100.0;
  }

  Widget _buildBrightnessPage(HaEntityState ent, RemoteLightControls ctrl, Color activeColor) {
    final bool isOn = ent.state.trim().toLowerCase() == 'on';
    final int? reportedPct = lightBrightnessPct(ent);
    return ValueListenableBuilder<double?>(
      valueListenable: _previewLevel,
      builder: (context, preview, _) {
        final double val = (preview ?? ((reportedPct ?? (isOn ? 100 : 50)) / 100.0)).clamp(0.01, 1.0);
        final int displayPct = (val * 100).round().clamp(1, 100);
        return Column(
          key: const Key('light_popup_brightness_page'),
          children: [
            Row(
              children: [
                Text(t('light.brightness'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
                const Spacer(),
                GestureDetector(
                  key: const Key('light_popup_power_btn'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _resetInactivityTimer();
                    _previewLevel.value = null;
                    ctrl.onToggle?.call();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: isOn ? activeColor.withValues(alpha: 0.25) : Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: isOn ? activeColor : Colors.white24),
                    ),
                    child: Text(
                      isOn ? '$displayPct%' : (preview != null ? t('main.off_pct', {'pct': '$displayPct'}) : t('main.off')),
                      style: TextStyle(color: isOn ? Colors.white : Colors.white70, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: RepaintBoundary(
                child: VerticalDimmerSlider(
                  key: const Key('light_popup_brightness_slider'),
                  value: val,
                  isPowered: isOn || preview != null,
                  accentColor: activeColor,
                  onChanged: (v) {
                    _resetInactivityTimer();
                    _previewLevel.value = v;
                    if (isOn) {
                      _sendBrightnessThrottled((v * 100).round().clamp(1, 100), ctrl);
                    }
                  },
                  onChangeEnd: (v) {
                    _resetInactivityTimer();
                    _flushBrightnessOnRelease((v * 100).round().clamp(1, 100), ctrl);
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildColorTempPage(HaEntityState ent, RemoteLightControls ctrl, Color activeColor) {
    final attrs = ent.attributes;
    final int minK = (attrs['min_color_temp_kelvin'] is num && (attrs['min_color_temp_kelvin'] as num) > 0)
        ? (attrs['min_color_temp_kelvin'] as num).round()
        : 2200;
    final int maxK = (attrs['max_color_temp_kelvin'] is num && (attrs['max_color_temp_kelvin'] as num) > minK)
        ? (attrs['max_color_temp_kelvin'] as num).round()
        : 6500;
    final int curK = (attrs['color_temp_kelvin'] is num && (attrs['color_temp_kelvin'] as num) > 0)
        ? (attrs['color_temp_kelvin'] as num).round().clamp(minK, maxK)
        : ((minK + maxK) ~/ 2);
    final int midK = ((minK + maxK) ~/ 2).clamp(minK, maxK);

    Widget presetBtn(String label, int targetK, Key btnKey) {
      final int clamped = targetK.clamp(minK, maxK);
      final bool selected = (curK - clamped).abs() <= 150;
      return Expanded(
        child: GestureDetector(
          key: btnKey,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            _resetInactivityTimer();
            ctrl.onSetColorTemp?.call(clamped);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: selected ? activeColor.withValues(alpha: 0.25) : Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: selected ? activeColor : Colors.white12),
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    }

    return Column(
      key: const Key('light_popup_color_temp_page'),
      children: [
        Text(t('light.color_temp'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const Spacer(),
        Text('$curK K', style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            GestureDetector(
              key: const Key('light_popup_ct_warmer'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                _resetInactivityTimer();
                ctrl.onSetColorTemp?.call((curK - 250).clamp(minK, maxK));
              },
              child: Container(
                width: 48,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFFF9500).withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFFF9500).withValues(alpha: 0.5)),
                ),
                child: const Icon(Icons.remove, color: Colors.white, size: 20),
              ),
            ),
            const SizedBox(width: 18),
            GestureDetector(
              key: const Key('light_popup_ct_cooler'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                _resetInactivityTimer();
                ctrl.onSetColorTemp?.call((curK + 250).clamp(minK, maxK));
              },
              child: Container(
                width: 48,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF93C5FD).withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF93C5FD).withValues(alpha: 0.5)),
                ),
                child: const Icon(Icons.add, color: Colors.white, size: 20),
              ),
            ),
          ],
        ),
        const Spacer(),
        Row(
          children: [
            presetBtn(t('light.warm'), 2700, const Key('light_popup_ct_warm')),
            const SizedBox(width: 6),
            presetBtn(t('light.neutral'), midK, const Key('light_popup_ct_neutral')),
            const SizedBox(width: 6),
            presetBtn(t('light.cool'), 6000, const Key('light_popup_ct_cool')),
          ],
        ),
      ],
    );
  }

  Widget _buildColorPage(HaEntityState ent, RemoteLightControls ctrl) {
    final rawRgb = ent.attributes['rgb_color'];
    final List<int>? curRgb = (rawRgb is List && rawRgb.length == 3 && rawRgb.every((e) => e is num))
        ? rawRgb.map((e) => (e as num).round()).toList()
        : null;

    return Column(
      key: const Key('light_popup_color_page'),
      children: [
        Text(t('light.color'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        Expanded(
          child: GridView.count(
            crossAxisCount: 4,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final sw in _kColorSwatches)
                GestureDetector(
                  key: ValueKey<String>('light_swatch_' + sw.id),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _resetInactivityTimer();
                    ctrl.onSetRgb?.call(sw.rgb);
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: sw.color,
                      border: Border.all(
                        color: curRgb != null &&
                                (curRgb[0] - sw.rgb[0]).abs() < 12 &&
                                (curRgb[1] - sw.rgb[1]).abs() < 12 &&
                                (curRgb[2] - sw.rgb[2]).abs() < 12
                            ? Colors.white
                            : Colors.white24,
                        width: curRgb != null &&
                                (curRgb[0] - sw.rgb[0]).abs() < 12 &&
                                (curRgb[1] - sw.rgb[1]).abs() < 12 &&
                                (curRgb[2] - sw.rgb[2]).abs() < 12
                            ? 3
                            : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEffectsPage(HaEntityState ent, RemoteLightControls ctrl, Color activeColor) {
    final items = _stringList(ent.attributes['effect_list']);
    final activeEffect = (ent.attributes['effect'] ?? '').toString().trim();
    const int perPage = 5;
    final int totalPages = (items.length / perPage).ceil().clamp(1, 999);
    final int page = _effectsPage.clamp(0, totalPages - 1);
    final List<String> visible = items.skip(page * perPage).take(perPage).toList();

    return Column(
      key: const Key('light_popup_effects_page'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(t('light.effects'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
            ),
            if (totalPages > 1) ...[
              GestureDetector(
                onTap: page > 0 ? () => setState(() => _effectsPage = page - 1) : null,
                child: Icon(Icons.chevron_left, color: page > 0 ? Colors.white : Colors.white24, size: 18),
              ),
              Text('${page + 1}/$totalPages', style: const TextStyle(color: Colors.white54, fontSize: 10)),
              GestureDetector(
                onTap: page < totalPages - 1 ? () => setState(() => _effectsPage = page + 1) : null,
                child: Icon(Icons.chevron_right, color: page < totalPages - 1 ? Colors.white : Colors.white24, size: 18),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _resetInactivityTimer();
              ctrl.onSelectEffect?.call(visible[i]);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: visible[i] == activeEffect ? activeColor.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: visible[i] == activeEffect ? activeColor : Colors.white12),
              ),
              child: Text(
                visible[i],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: visible[i] == activeEffect ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight: visible[i] == activeEffect ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final bool lostRemoteControl = widget.controls.forEntity != null && !ent.controllable;
    if (lostRemoteControl) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
    final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
    final Color activeColor = widget.hasCustomAccent
        ? widget.accentColor
        : lightColorFromAttributes(ent, fallback: _kLightAmber);

    final pages = <Widget>[
      if (_hasBrightnessPage) _buildBrightnessPage(ent, ctrl, activeColor),
      if (_hasColorTempPage) _buildColorTempPage(ent, ctrl, activeColor),
      if (_hasColorPage) _buildColorPage(ent, ctrl),
      if (_hasEffectsPage) _buildEffectsPage(ent, ctrl, activeColor),
    ];

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('remote_light_details_popup'),
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) < -250) {
            Navigator.of(context).maybePop();
          }
        },
        child: Material(
          color: Colors.black.withValues(alpha: 0.86),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('remote_light_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.light'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      GestureDetector(
                        key: const Key('remote_light_popup_close'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(context).maybePop(),
                        child: const Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(Icons.close, color: Colors.white70, size: 18),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: pages.isEmpty
                      ? const SizedBox.shrink()
                      : PageView(
                          key: const Key('light_popup_pageview'),
                          controller: _pageController,
                          onPageChanged: (idx) {
                            _resetInactivityTimer();
                            setState(() => _pageIndex = idx);
                          },
                          children: [
                            for (final page in pages)
                              Container(
                                width: double.infinity,
                                margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [activeColor.withValues(alpha: 0.16), const Color(0xFF141418)],
                                  ),
                                  borderRadius: BorderRadius.circular(14.0),
                                  border: Border.all(color: activeColor.withValues(alpha: 0.45)),
                                ),
                                padding: const EdgeInsets.all(10),
                                child: page,
                              ),
                          ],
                        ),
                ),
                if (pages.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < pages.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _pageIndex == i ? activeColor : Colors.white24,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.entityListenable;
    if (listenable == null) return _buildWithEntity(widget.entity);
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (_, map, __) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }
}

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'climate_widget.dart' show ClimateCard;
import 'marquee_text.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import 'water_heater_control.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

const Color _kEco = Color(0xFF34D399);
const Color _kHeatPump = Color(0xFF2DD4BF);
const Color _kHeating = Color(0xFFFF9500);
const Color _kOff = Color(0xFF64748B);

bool waterHeaterIsOff(String state) => state.trim().toLowerCase() == 'off';

bool _unavailable(String state, [Map<String, dynamic> attrs = const {}]) {
  final s = state.trim().toLowerCase();
  // A water heater with no operation modes has nothing to be the state: Home Assistant says `unknown` and the heater is
  // simply on.
  if (s == 'unknown' && waterHeaterHasNoModes(attrs)) return false;
  return s.isEmpty || s == 'unknown' || s == 'unavailable';
}

/// True for a water heater that has no operation modes at all (no mode, no list of them), whatever its state says.
bool waterHeaterHasNoModes(Map<String, dynamic> attrs) =>
    attrs.isNotEmpty && !attrs.containsKey('operation_mode') && !attrs.containsKey('operation_list');

/// Whether the state means the water heater cannot be reached (an `unknown` with no modes does not).
bool waterHeaterUnavailable(String state, Map<String, dynamic> attrs) => _unavailable(state, attrs);

/// The operation mode as text: `Eco`, `High demand`, `Heat pump`; `Off` when off. A water heater's state is its
/// operation mode, so there is no separate on and off.
String waterHeaterModeLabel(String state, Map<String, dynamic> attrs, [Map<String, String> labels = const {}]) {
  if (_unavailable(state, attrs)) return t('state.unavailable');
  if (state.trim().toLowerCase() == 'unknown') return t('state.on');
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('water_heater.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  if (waterHeaterIsOff(state)) return t('state.off');
  var mode = (attrs['operation_mode'] ?? '').toString().trim();
  if (mode.isEmpty) mode = state.trim();
  mode = mode.replaceAll('_', ' ');
  return mode[0].toUpperCase() + mode.substring(1);
}

IconMotion? waterHeaterIconMotion(String state, Map<String, dynamic> attrs) {
  final s = state.trim().toLowerCase();
  const inactive = {'', 'off', 'eco', 'away', 'idle', 'unavailable', 'unknown'};
  return inactive.contains(s) ? null : IconMotion.pulse;
}

Color waterHeaterColor(String state, Map<String, dynamic> attrs) {
  if (_unavailable(state, attrs) || waterHeaterIsOff(state)) return _kOff;
  final mode = (attrs['operation_mode'] ?? state).toString().trim().toLowerCase();
  switch (mode) {
    case 'eco':
      return _kEco;
    case 'heat_pump':
      return _kHeatPump;
    default:
      return _kHeating; // electric, gas, performance, high demand: it is heating at full tilt
  }
}

/// True when away mode is on. Home Assistant sends it as the text `on` or `off`.
bool waterHeaterAway(Map<String, dynamic> attrs) {
  final v = attrs['away_mode'];
  return v == true || v.toString().trim().toLowerCase() == 'on';
}

/// The temperature unit: the entity's own, else what it says, else just a degree sign.
String waterHeaterUnit(HaEntityState ent) {
  final own = ent.unit.trim();
  if (own.isNotEmpty) return own;
  final said = (ent.attributes['temperature_unit'] ?? '').toString().trim();
  return said.isNotEmpty ? said : '°';
}

/// The temperature now, as text with its unit, or '' when the water heater does not report one.
String waterHeaterNow(Map<String, dynamic> attrs, String unit) {
  final t = ClimateCard.formatTemp(attrs['current_temperature']);
  return t.isEmpty ? '' : '$t$unit';
}

/// The target as text with its unit (`55°C`, or `45–55°C` for a range), or '' when there is none.
String waterHeaterTarget(Map<String, dynamic> attrs, String unit) => ClimateCard.targetText(attrs, unit);

/// The big number: the temperature now, else the target when there is no reading.
String waterHeaterHeadline(Map<String, dynamic> attrs, String unit) {
  final now = waterHeaterNow(attrs, unit);
  return now.isNotEmpty ? now : waterHeaterTarget(attrs, unit);
}

/// The line under the big number: `Target 55°C`, or just `Target` when the big number already is the target.
String waterHeaterTargetLine(Map<String, dynamic> attrs, String unit) {
  final target = waterHeaterTarget(attrs, unit);
  if (target.isEmpty) return '';
  return waterHeaterNow(attrs, unit).isEmpty ? t('water_heater.target') : t('water_heater.target_value', {'value': target});
}

/// The 1u card's second line: `52°C → 55°C`, `Target 55°C`, the temperature alone, or the mode.
String waterHeaterShortLine(String state, Map<String, dynamic> attrs, String unit, [Map<String, String> labels = const {}]) {
  if (waterHeaterIsOff(state) || _unavailable(state, attrs)) return waterHeaterModeLabel(state, attrs, labels);
  final now = waterHeaterNow(attrs, unit);
  final target = waterHeaterTarget(attrs, unit);
  if (now.isNotEmpty && target.isNotEmpty) return '$now → $target';
  if (target.isNotEmpty) return t('water_heater.target_value', {'value': target});
  if (now.isNotEmpty) return now;
  return waterHeaterModeLabel(state, attrs, labels);
}

/// The last line of the 2u and 3u cards: the mode, and `Away` after it when away mode is on (`Eco · Away`).
String waterHeaterStatusLine(String state, Map<String, dynamic> attrs, [Map<String, String> labels = const {}]) {
  final label = waterHeaterModeLabel(state, attrs, labels);
  final away = !waterHeaterIsOff(state) && !_unavailable(state, attrs) && waterHeaterAway(attrs);
  return away ? t('water_heater.mode_away', {'label': label}) : label;
}

IconData waterHeaterFallbackIcon(String state) =>
    waterHeaterIsOff(state) ? Icons.hot_tub_outlined : Icons.hot_tub;

/// 1u/2u/3u card for Home Assistant `water_heater.*` entities: the temperature now and the target, and the operation mode.
/// A tap opens the popup: read-only, or with [controls] (remote control allowed) the popup that sets the target, the mode
/// and away mode. A tap never changes anything itself: cutting the hot water by brushing the glass is too easy.
class WaterHeaterCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final WaterHeaterControls? controls;

  const WaterHeaterCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
  }) : super(key: key);

  bool get _interactive => controls != null && controls!.capabilities.hasAnyInteractive;

  @override
  Widget build(BuildContext context) {
    final state = entity?.state ?? '';
    final attrs = entity?.attributes ?? const <String, dynamic>{};
    final color = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : waterHeaterColor(state, attrs));
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.water_heater'));

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('water_heater_card'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: isUnlisted ? color.withValues(alpha: 0.14) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(color: isUnlisted ? color.withValues(alpha: 0.72) : const Color(0xFF26262A)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.hot_tub_outlined, color: color, size: 24),
            const SizedBox(height: 4),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
              style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('water_heater_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: slot.size == WidgetSize.small
            ? const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0)
            : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          icon: _interactive ? Icons.tune : Icons.info_outline,
          badgeKey: _interactive ? const Key('water_heater_card_more_icon') : null,
          child: _buildBody(name: name, state: state, attrs: attrs, color: color),
        ),
      ),
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    final title = slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name;
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => _interactive
            ? WaterHeaterControlPopup(
                title: title,
                entity: ent,
                accentColor: accentColor,
                hasCustomAccent: hasCustomAccent,
                entityListenable: entityListenable,
                controls: controls!,
              )
            : WaterHeaterDetailsPopup(
                title: title,
                entity: ent,
                accentColor: accentColor,
                hasCustomAccent: hasCustomAccent,
                entityListenable: entityListenable,
              ),
    );
  }

  Widget _buildBody({
    required String name,
    required String state,
    required Map<String, dynamic> attrs,
    required Color color,
  }) {
    final unit = waterHeaterUnit(entity!);
    final icon = StatusIconAnimator(
      motion: waterHeaterIconMotion(state, attrs),
      child: LightIcon(
        key: const Key('water_heater_icon'),
        iconSvgPath: entity!.iconSvg,
        color: color,
        size: slot.size == WidgetSize.large ? 64 : (slot.size == WidgetSize.medium ? 44 : 26),
        fallbackIcon: waterHeaterFallbackIcon(state),
      ),
    );
    if (slot.size == WidgetSize.small) {
      return Row(
        children: [
          icon,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MarqueeText(
                  text: name,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                MarqueeText(
                  text: waterHeaterShortLine(state, attrs, unit, wordsOf(entity)),
                  style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final large = slot.size == WidgetSize.large;
    final active = !waterHeaterIsOff(state) && !_unavailable(state, attrs);
    final headline = active ? waterHeaterHeadline(attrs, unit) : '';
    final targetLine = active ? waterHeaterTargetLine(attrs, unit) : '';
    // The content sits a little above the middle; the safety net scales it down a touch rather than overflow.
    return LayoutBuilder(
      builder: (context, box) => Align(
        alignment: const Alignment(0, -0.2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: box.maxWidth,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(height: 6),
                MarqueeText(
                  text: name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  headline.isNotEmpty ? headline : waterHeaterModeLabel(state, attrs, wordsOf(entity)),
                  key: const Key('water_heater_card_headline'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: large ? 28 : 22, fontWeight: FontWeight.w700),
                ),
                if (targetLine.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    targetLine,
                    key: const Key('water_heater_card_target'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white70, fontSize: large ? 14 : 12, fontWeight: FontWeight.w600),
                  ),
                ],
                // The mode, with Away after it; only when the headline is a temperature (off already says off).
                if (headline.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  MarqueeText(
                    key: const Key('water_heater_card_status'),
                    text: waterHeaterStatusLine(state, attrs, wordsOf(entity)),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: color, fontSize: large ? 14 : 12, fontWeight: FontWeight.w700),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Read-only popup for a water heater: the mode, the temperature now and the target, and whether away mode is on. One
/// page, no scrolling. Swipe up, the close button, or 12 s without a touch closes it.
class WaterHeaterDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const WaterHeaterDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<WaterHeaterDetailsPopup> createState() => _WaterHeaterDetailsPopupState();
}

class _WaterHeaterDetailsPopupState extends State<WaterHeaterDetailsPopup> {
  Timer? _inactivityTimer;

  @override
  void initState() {
    super.initState();
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    super.dispose();
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), _close);
  }

  void _close() {
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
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
    final attrs = ent.attributes;
    final state = ent.state;
    final active = !waterHeaterIsOff(state) && !_unavailable(state, attrs);
    final color = widget.hasCustomAccent ? widget.accentColor : waterHeaterColor(state, attrs);
    final unit = waterHeaterUnit(ent);
    final now = active ? waterHeaterNow(attrs, unit) : '';
    final target = active ? waterHeaterTarget(attrs, unit) : '';
    final away = active && waterHeaterAway(attrs);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('water_heater_details_popup'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) < -250) _close();
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('water_heater_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.water_heater'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('water_heater_popup_close'),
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
                  const SizedBox(height: 6),
                  Expanded(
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
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
                      // Short and fixed, but the safety net keeps it on the page whatever the device reports.
                      child: LayoutBuilder(
                        builder: (context, box) => FittedBox(
                          fit: BoxFit.scaleDown,
                          child: SizedBox(
                            width: box.maxWidth,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                StatusIconAnimator(
                                  motion: waterHeaterIconMotion(state, attrs),
                                  child: LightIcon(
                                    key: const Key('water_heater_popup_icon'),
                                    iconSvgPath: ent.iconSvg,
                                    color: color,
                                    size: 56,
                                    fallbackIcon: waterHeaterFallbackIcon(state),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                MarqueeText(
                                  key: const Key('water_heater_popup_mode'),
                                  text: waterHeaterModeLabel(state, attrs, ent.labels),
                                  textAlign: TextAlign.center,
                                  maxShrinkFactor: 0.8,
                                  style: TextStyle(color: color, fontSize: 20, fontWeight: FontWeight.w700),
                                ),
                                if (now.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Text(t('water_heater.temperature_now'), style: TextStyle(color: Colors.white54, fontSize: 12)),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      now,
                                      key: const Key('water_heater_popup_now'),
                                      style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                ],
                                if (target.isNotEmpty) ...[
                                  SizedBox(height: now.isNotEmpty ? 6 : 10),
                                  Text(t('water_heater.target'), style: TextStyle(color: Colors.white54, fontSize: 12)),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      target,
                                      key: const Key('water_heater_popup_target'),
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: now.isNotEmpty ? 22 : 34,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                                if (away) ...[
                                  const SizedBox(height: 10),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Container(
                                    key: const Key('water_heater_popup_away'),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.22),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: color),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.directions_walk, color: Colors.white, size: 13),
                                        const SizedBox(width: 4),
                                        Text(
                                          t('water_heater.away_mode'),
                                          style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                                        ),
                                      ],
                                    ),
                                  ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

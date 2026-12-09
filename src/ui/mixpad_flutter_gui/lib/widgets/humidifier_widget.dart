import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'marquee_text.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import 'humidifier_control.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

const Color _kHumidifying = Color(0xFF38BDF8);
const Color _kDrying = Color(0xFF2DD4BF); // the same teal the climate card uses for drying
const Color _kIdle = Color(0xFF94A3B8);
const Color _kOff = Color(0xFF64748B);

bool humidifierIsOn(String state) => state.trim().toLowerCase() == 'on';

/// What the device is doing: `humidifying`, `drying`, `idle`, or `off` when it is off. '' when it is on but does not
/// say (a hygrostat only has a target and a mode).
String humidifierAction(String state, Map<String, dynamic> attrs) {
  if (!humidifierIsOn(state)) return 'off';
  return (attrs['action'] ?? '').toString().trim().toLowerCase();
}

String humidifierActionLabel(String state, Map<String, dynamic> attrs, [Map<String, String> labels = const {}]) {
  final s = state.trim().toLowerCase();
  if (s == '' || s == 'unknown' || s == 'unavailable') return t('state.unavailable');
  // The action's word when the entity reports one, else the word for its state (on or off).
  final action = humidifierAction(state, attrs);
  final word = (action.isNotEmpty ? labels['action'] : null) ?? labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = action.isNotEmpty
      ? haEnglishWord('humidifier.', '', 'action', action)
      : haEnglishWord('humidifier.', '', 'state', s);
  if (english != null) return english;
  switch (humidifierAction(state, attrs)) {
    case '':
      return 'On';
    default:
      final a = humidifierAction(state, attrs);
      return a[0].toUpperCase() + a.substring(1);
  }
}

IconMotion? humidifierIconMotion(String state, Map<String, dynamic> attrs) {
  final action = (attrs['action'] ?? '').toString().trim().toLowerCase();
  if (action == 'humidifying' || action == 'drying') return IconMotion.pulse;
  if (action == 'idle' || action == 'off') return null;
  return state.trim().toLowerCase() == 'on' ? IconMotion.pulse : null;
}

Color humidifierColor(String state, Map<String, dynamic> attrs) {
  switch (humidifierAction(state, attrs)) {
    case 'humidifying':
      return _kHumidifying;
    case 'drying':
      return _kDrying;
    case 'off':
      return _kOff;
    case 'idle':
      return _kIdle;
    default:
      return _kHumidifying; // on, and does not say what it is doing
  }
}

/// A humidity as a whole percent (0 to 100), or null when absent.
int? humidityPercent(Object? raw) {
  final num? n = raw is num ? raw : num.tryParse(raw?.toString() ?? '');
  if (n == null) return null;
  return n.round().clamp(0, 100);
}

/// The mode ("eco", "sleep"...) with a capital, or '' when there is none.
String humidifierMode(Map<String, dynamic> attrs) {
  final m = (attrs['mode'] ?? '').toString().trim();
  if (m.isEmpty || m.toLowerCase() == 'none') return '';
  return m[0].toUpperCase() + m.substring(1);
}

/// The big number: the humidity now, else the target when the device does not report the humidity now.
int? humidifierHeadline(Map<String, dynamic> attrs) =>
    humidityPercent(attrs['current_humidity']) ?? humidityPercent(attrs['humidity']);

/// The line under the big number: `Target 65%`, or just `Target` when the big number already is the target.
String humidifierTargetLine(Map<String, dynamic> attrs) {
  final current = humidityPercent(attrs['current_humidity']);
  final target = humidityPercent(attrs['humidity']);
  if (target == null) return '';
  return current == null ? t('humidifier.target') : t('humidifier.target_value', {'value': target});
}

/// The 1u card's second line: `45% → 65%` (now to target), `Target 50%`, the humidity alone, or the state.
String humidifierShortLine(String state, Map<String, dynamic> attrs, [Map<String, String> labels = const {}]) {
  if (!humidifierIsOn(state)) return humidifierActionLabel(state, attrs, labels);
  final current = humidityPercent(attrs['current_humidity']);
  final target = humidityPercent(attrs['humidity']);
  if (current != null && target != null) return '$current% → $target%';
  if (target != null) return t('humidifier.target_value', {'value': target});
  if (current != null) return '$current%';
  return humidifierActionLabel(state, attrs, labels);
}

/// The last line of the 2u and 3u cards: the action, and the mode after it when there is one (`Humidifying · Eco`).
String humidifierStatusLine(String state, Map<String, dynamic> attrs, [Map<String, String> labels = const {}]) {
  final label = humidifierActionLabel(state, attrs, labels);
  final mode = humidifierIsOn(state) ? humidifierMode(attrs) : '';
  return mode.isEmpty ? label : '$label · $mode';
}

IconData humidifierFallbackIcon(String state) => humidifierIsOn(state) ? Icons.water_drop : Icons.water_drop_outlined;

/// 1u/2u/3u card for Home Assistant `humidifier.*` entities: the humidity now and the target, and what the device is doing.
/// Read-only, a tap opens the popup; with [controls] (remote control allowed) a tap switches it and a long press opens the
/// popup that sets the target humidity and the mode.
class HumidifierCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final HumidifierControls? controls;

  const HumidifierCard({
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
        : (hasCustomAccent ? accentColor : humidifierColor(state, attrs));
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.humidifier'));

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('humidifier_card'),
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
            Icon(Icons.water_drop_outlined, color: color, size: 24),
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

    final ctrl = controls;
    final stateLower = state.trim().toLowerCase();
    // A tap never changes the card ahead of Home Assistant, and does nothing while the humidifier is offline.
    final bool canTap = _interactive &&
        ctrl!.onToggle != null &&
        stateLower != 'unavailable' &&
        stateLower != 'unknown';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _interactive ? (canTap ? ctrl.onToggle : null) : () => _openDetailsPopup(context),
      onLongPress: _interactive ? () => _openDetailsPopup(context) : null,
      child: Container(
        key: const Key('humidifier_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: slot.size == WidgetSize.small
            ? const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0)
            : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          icon: _interactive ? Icons.tune : Icons.info_outline,
          badgeKey: _interactive ? const Key('humidifier_card_more_icon') : null,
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
            ? HumidifierControlPopup(
                title: title,
                entity: ent,
                accentColor: accentColor,
                hasCustomAccent: hasCustomAccent,
                entityListenable: entityListenable,
                controls: controls!,
              )
            : HumidifierDetailsPopup(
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
    final icon = StatusIconAnimator(
      motion: humidifierIconMotion(state, attrs),
      child: LightIcon(
        key: const Key('humidifier_icon'),
        iconSvgPath: entity!.iconSvg,
        color: color,
        size: slot.size == WidgetSize.large ? 64 : (slot.size == WidgetSize.medium ? 44 : 26),
        fallbackIcon: humidifierFallbackIcon(state),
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
                  text: humidifierShortLine(state, attrs, wordsOf(entity)),
                  style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final large = slot.size == WidgetSize.large;
    final on = humidifierIsOn(state);
    final headline = on ? humidifierHeadline(attrs) : null;
    final targetLine = on ? humidifierTargetLine(attrs) : '';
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
                  maxShrinkFactor: 0.8,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  headline != null ? '$headline%' : humidifierActionLabel(state, attrs, wordsOf(entity)),
                  key: const Key('humidifier_card_headline'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: large ? 28 : 22, fontWeight: FontWeight.w700),
                ),
                if (targetLine.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    targetLine,
                    key: const Key('humidifier_card_target'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white70, fontSize: large ? 14 : 12, fontWeight: FontWeight.w600),
                  ),
                ],
                // What it is doing, and the mode after it; only when the headline is a humidity (off already says off).
                if (headline != null) ...[
                  const SizedBox(height: 4),
                  MarqueeText(
                    key: const Key('humidifier_card_status'),
                    text: humidifierStatusLine(state, attrs, wordsOf(entity)),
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

/// Read-only popup for a humidifier: what it is doing, the humidity now and the target, and the mode. One page, no
/// scrolling. Swipe up, the close button, or 12 s without a touch closes it.
class HumidifierDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const HumidifierDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<HumidifierDetailsPopup> createState() => _HumidifierDetailsPopupState();
}

class _HumidifierDetailsPopupState extends State<HumidifierDetailsPopup> {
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
    final on = humidifierIsOn(state);
    final color = widget.hasCustomAccent ? widget.accentColor : humidifierColor(state, attrs);
    final current = on ? humidityPercent(attrs['current_humidity']) : null;
    final target = on ? humidityPercent(attrs['humidity']) : null;
    final mode = on ? humidifierMode(attrs) : '';

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('humidifier_details_popup'),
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
                          key: const Key('humidifier_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.humidifier'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('humidifier_popup_close'),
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
                                  motion: humidifierIconMotion(state, attrs),
                                  child: LightIcon(
                                    key: const Key('humidifier_popup_icon'),
                                    iconSvgPath: ent.iconSvg,
                                    color: color,
                                    size: 56,
                                    fallbackIcon: humidifierFallbackIcon(state),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                MarqueeText(
                                  key: const Key('humidifier_popup_action'),
                                  text: humidifierActionLabel(state, attrs, ent.labels),
                                  textAlign: TextAlign.center,
                                  maxShrinkFactor: 0.8,
                                  style: TextStyle(color: color, fontSize: 20, fontWeight: FontWeight.w700),
                                ),
                                if (current != null) ...[
                                  const SizedBox(height: 10),
                                  Text(t('humidifier.humidity_now'), style: TextStyle(color: Colors.white54, fontSize: 12)),
                                  Text(
                                    '$current%',
                                    key: const Key('humidifier_popup_current'),
                                    style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w700),
                                  ),
                                ],
                                if (target != null) ...[
                                  SizedBox(height: current != null ? 6 : 10),
                                  Text(t('humidifier.target'), style: TextStyle(color: Colors.white54, fontSize: 12)),
                                  Text(
                                    '$target%',
                                    key: const Key('humidifier_popup_target'),
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: current != null ? 22 : 34,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                                if (mode.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    key: const Key('humidifier_popup_mode'),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.22),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: color),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.auto_awesome, color: Colors.white, size: 13),
                                        const SizedBox(width: 4),
                                        Text(
                                          mode,
                                          style: const TextStyle(
                                              color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                                        ),
                                      ],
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

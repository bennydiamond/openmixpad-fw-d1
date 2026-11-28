import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

const Color _kOn = Color(0xFF22D3EE); // the same cyan the climate card uses for a fan
const Color _kOff = Color(0xFF64748B);

/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String fanStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('fan.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (state.trim().toLowerCase()) {
    case '':
    case 'unknown':
    case 'unavailable':
      return t('state.unavailable');
    default:
      return state;
  }
}

bool fanIsOn(String state) => state.trim().toLowerCase() == 'on';

Color fanStatusColor(String state) => fanIsOn(state) ? _kOn : _kOff;

IconData fanStatusIcon(String state) => fanIsOn(state) ? Icons.toys : Icons.toys_outlined;

/// The speed as 0-100, or null when the fan does not report one (it is off, or it only has presets).
int? fanPercent(Map<String, dynamic> attrs) {
  final raw = attrs['percentage'];
  final num? n = raw is num ? raw : num.tryParse(raw?.toString() ?? '');
  if (n == null) return null;
  return n.round().clamp(0, 100);
}

/// The preset mode ("auto", "sleep"...), or '' when none is set.
String fanPreset(Map<String, dynamic> attrs) {
  final p = (attrs['preset_mode'] ?? '').toString().trim();
  return p.toLowerCase() == 'none' ? '' : p;
}

/// "Speed 2 of 3" for a fan with a few fixed speeds (its step is 20% or more), else ''. `percentage_step` is the
/// size of one speed; a fan with a fine step (1%) has no useful "of N".
String fanSpeedText(Map<String, dynamic> attrs) {
  final pct = fanPercent(attrs);
  final stepRaw = attrs['percentage_step'];
  final step = stepRaw is num ? stepRaw.toDouble() : double.tryParse(stepRaw?.toString() ?? '');
  if (pct == null || pct <= 0 || step == null || step < 20) return '';
  final steps = (100 / step).round();
  final speed = (pct / step).ceil().clamp(1, steps);
  return t('fan.speed_of', {'speed': speed, 'steps': steps});
}

/// True when the fan runs in reverse.
bool fanIsReverse(Map<String, dynamic> attrs) =>
    (attrs['direction'] ?? '').toString().trim().toLowerCase() == 'reverse';

/// The tags to show: the direction when the fan reports one (`Forward` or `Reverse`), then `Oscillating` when it is
/// on. A fan that reports neither has none.
List<({IconData icon, String label})> fanModes(Map<String, dynamic> attrs) {
  final out = <({IconData icon, String label})>[];
  final direction = (attrs['direction'] ?? '').toString().trim().toLowerCase();
  if (direction == 'reverse') out.add((icon: Icons.rotate_left, label: t('fan.reverse')));
  if (direction == 'forward') out.add((icon: Icons.rotate_right, label: t('fan.forward')));
  if (attrs['oscillating'] == true) out.add((icon: Icons.swap_horiz, label: t('fan.oscillating')));
  return out;
}

/// The line under the fan's name on the 1u card, and the big line on the others: `66%`, `Auto`, `On`, `Off`.
String fanHeadline(String state, Map<String, dynamic> attrs, [Map<String, String> labels = const {}]) {
  if (!fanIsOn(state)) return fanStatusLabel(state, labels);
  final pct = fanPercent(attrs);
  if (pct != null) return '$pct%';
  final preset = fanPreset(attrs);
  return preset.isNotEmpty ? preset : 'On';
}

/// How long one turn of the spinning icon takes: about 2.2 s at a crawl down to 0.5 s at full speed; a fan that does
/// not report a speed turns at a medium pace.
Duration fanSpinPeriod(Map<String, dynamic> attrs) {
  final pct = fanPercent(attrs);
  if (pct == null) return const Duration(milliseconds: 1400);
  return Duration(milliseconds: (2200 - pct / 100 * 1700).round().clamp(500, 2200));
}

/// Turns [child] once every [period] while [spinning] (clockwise, or the other way when [reverse]), and stands still (at rest, no animation running) otherwise.
/// A continuous animation keeps the screen redrawing and costs a large share of a core (see the performance
/// guidelines): it runs only while the fan is on.
class FanSpinner extends StatefulWidget {
  final bool spinning;
  final bool reverse; // turn the other way: counter-clockwise
  final Duration period;
  final Widget child;

  const FanSpinner({
    Key? key,
    required this.spinning,
    required this.period,
    required this.child,
    this.reverse = false,
  }) : super(key: key);

  @override
  State<FanSpinner> createState() => _FanSpinnerState();
}

class _FanSpinnerState extends State<FanSpinner> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: widget.period);

  @override
  void initState() {
    super.initState();
    if (widget.spinning) _controller.repeat(period: widget.period);
  }

  @override
  void didUpdateWidget(covariant FanSpinner old) {
    super.didUpdateWidget(old);
    if (widget.spinning) {
      if (!_controller.isAnimating || old.period != widget.period) _controller.repeat(period: widget.period);
    } else if (_controller.isAnimating) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.spinning) return widget.child;
    final turns = widget.reverse ? ReverseAnimation(_controller) : _controller;
    return RepaintBoundary(child: RotationTransition(turns: turns, child: widget.child));
  }
}

/// The fan's icon: the real fan icon Home Assistant sent (its MDI path), or the pinwheel when there is none, turning
/// while the fan is on.
class FanIcon extends StatelessWidget {
  final String? iconSvgPath;
  final String state;
  final Map<String, dynamic> attrs;
  final Color color;
  final double size;

  const FanIcon({
    Key? key,
    required this.iconSvgPath,
    required this.state,
    required this.attrs,
    required this.color,
    required this.size,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return FanSpinner(
      spinning: fanIsOn(state),
      reverse: fanIsReverse(attrs),
      period: fanSpinPeriod(attrs),
      child: LightIcon(
        key: const Key('fan_icon'),
        iconSvgPath: iconSvgPath,
        color: color,
        size: size,
        fallbackIcon: fanStatusIcon(state),
      ),
    );
  }
}

/// The fan's tags (direction, oscillating). By default they share one line, scaled down to the width if need be so they
/// never clip. With [stacked] each has its own line, all as wide as the widest, which lets the text be larger than two
/// tags side by side could be in the card's width.
class FanTags extends StatelessWidget {
  final List<({IconData icon, String label})> modes;
  final double fontSize;
  final bool stacked;

  const FanTags({Key? key, required this.modes, this.fontSize = 11, this.stacked = false}) : super(key: key);

  Widget _tag(({IconData icon, String label}) m) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: fontSize * 0.7, vertical: fontSize * 0.4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(fontSize),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(m.icon, color: Colors.white, size: fontSize + 2),
          SizedBox(width: fontSize * 0.35),
          Text(
            m.label,
            style: TextStyle(color: Colors.white, fontSize: fontSize, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget content = stacked
        ? IntrinsicWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < modes.length; i++) ...[
                  if (i > 0) SizedBox(height: fontSize * 0.35),
                  _tag(modes[i]),
                ],
              ],
            ),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < modes.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                _tag(modes[i]),
              ],
            ],
          );
    return FittedBox(fit: BoxFit.scaleDown, child: content);
  }
}

/// Read-only 1u/2u/3u card for Home Assistant `fan.*` entities: on or off, the speed, and the preset.
class FanCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const FanCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final color = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : fanStatusColor(rawState));
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.fan'));

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('fan_card'),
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
            Icon(Icons.toys_outlined, color: color, size: 24),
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

    final attrs = entity!.attributes;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('fan_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: slot.size == WidgetSize.small
            ? const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0)
            : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          child: _buildBody(name: name, attrs: attrs, color: color),
        ),
      ),
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, __, ___) => FanDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Widget _buildBody({required String name, required Map<String, dynamic> attrs, required Color color}) {
    final state = entity!.state;
    final headline = fanHeadline(state, attrs, wordsOf(entity));
    final preset = fanPreset(attrs);
    final pct = fanIsOn(state) ? fanPercent(attrs) : null;
    if (slot.size == WidgetSize.small) {
      return Row(
        children: [
          FanIcon(iconSvgPath: entity!.iconSvg, state: state, attrs: attrs, color: color, size: 26),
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
                  text: headline,
                  style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      );
    }
    final large = slot.size == WidgetSize.large;
    final modes = fanIsOn(state) ? fanModes(attrs) : const <({IconData icon, String label})>[];
    // Two tags are stacked, one per line, so their text can be large (about 14 px on 3u, 11 px on the shorter 2u);
    // a single tag stays on its own line at the same size. A 2u card gives up a little icon for the second line.
    final stacked = modes.length > 1;
    final iconSize = large ? 64.0 : (stacked ? 40.0 : 46.0);
    // The content sits a little above the middle, to leave room for the tags at its foot; the safety net scales it
    // down a touch rather than overflow.
    return LayoutBuilder(
      builder: (context, box) => Align(
        alignment: const Alignment(0, -0.25),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: box.maxWidth,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FanIcon(iconSvgPath: entity!.iconSvg, state: state, attrs: attrs, color: color, size: iconSize),
                const SizedBox(height: 6),
                MarqueeText(
                  text: name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  headline,
                  key: const Key('fan_card_headline'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: large ? 26 : 20, fontWeight: FontWeight.w700),
                ),
                // The preset next to a speed ("Auto" under "66%"); when the headline already is the preset, nothing
                // repeats it.
                if (fanIsOn(state) && preset.isNotEmpty && pct != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    preset,
                    key: const Key('fan_card_preset'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ],
                if (modes.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  FanTags(key: const Key('fan_card_tags'), modes: modes, fontSize: large ? 14 : 11, stacked: stacked),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Read-only popup for a fan: the speed, the preset, and what is switched on. One page, no scrolling. Swipe
/// up, the close button, or 12 s without a touch closes it.
class FanDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const FanDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<FanDetailsPopup> createState() => _FanDetailsPopupState();
}

class _FanDetailsPopupState extends State<FanDetailsPopup> {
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
    final on = fanIsOn(ent.state);
    final color = widget.hasCustomAccent ? widget.accentColor : fanStatusColor(ent.state);
    final pct = on ? fanPercent(attrs) : null;
    final preset = on ? fanPreset(attrs) : '';
    final speed = on ? fanSpeedText(attrs) : '';
    final modes = on ? fanModes(attrs) : const <({IconData icon, String label})>[];

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('fan_details_popup'),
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
                          key: const Key('fan_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.fan'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('fan_popup_close'),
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
                      padding: const EdgeInsets.all(12),
                      // Everything here is short and fixed, but the safety net keeps it on the page whatever the
                      // fan reports: it scales down a little rather than overflow.
                      child: LayoutBuilder(
                        builder: (context, box) => FittedBox(
                          fit: BoxFit.scaleDown,
                          child: SizedBox(
                            width: box.maxWidth,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FanIcon(iconSvgPath: ent.iconSvg, state: ent.state, attrs: attrs, color: color, size: 56),
                                // A speed already says the fan is on, so "On" is left out when it is shown.
                                if (pct == null) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    fanStatusLabel(ent.state, ent.labels),
                                    key: const Key('fan_popup_state'),
                                    style: TextStyle(color: color, fontSize: 20, fontWeight: FontWeight.w700),
                                  ),
                                ],
                                if (pct != null) ...[
                                  const SizedBox(height: 10),
                                  Text(
                                    '$pct%',
                                    key: const Key('fan_popup_percent'),
                                    style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w700),
                                  ),
                                  if (speed.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      speed,
                                      key: const Key('fan_popup_speed'),
                                      style: const TextStyle(color: Colors.white70, fontSize: 13),
                                    ),
                                  ],
                                ],
                                if (preset.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    key: const Key('fan_popup_preset'),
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
                                          preset,
                                          style: const TextStyle(
                                              color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                if (modes.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  // Two tags are stacked and large, as on the 3u card.
                                  FanTags(key: const Key('fan_popup_modes'), modes: modes, fontSize: 13, stacked: modes.length > 1),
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

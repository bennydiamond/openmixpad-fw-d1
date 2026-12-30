import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import '../services/ui_ipc_service.dart';
import 'dimmer_slider.dart';
import 'marquee_text.dart';
import 'popup_swipe.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import 'small_card.dart';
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

/// Which speed (1 = slowest) the fan runs at, for a fan with a few fixed speeds, 0 when it is off or reports none.
/// The nearest level, not a rounded-up division: a 3-speed fan reports 67% for its middle speed, and 67 / 33.33 is
/// just over 2.
int fanSpeedIndex(Map<String, dynamic> attrs) {
  final pct = fanPercent(attrs);
  if (pct == null || pct <= 0) return 0;
  final levels = fanSpeedLevels(attrs);
  var best = 0;
  for (var i = 1; i < levels.length; i++) {
    if ((levels[i] - pct).abs() < (levels[best] - pct).abs()) best = i;
  }
  return best + 1;
}

/// A preset as it is shown: Home Assistant's own dialog capitalises the names a fan reports in lower case ("auto" is
/// "Auto"), and so does this. Only the display: what is sent and compared stays as the fan reports it.
String fanPresetLabel(String preset) {
  final p = preset.trim();
  if (p.isEmpty || p != p.toLowerCase()) return p; // already worded for display
  return p[0].toUpperCase() + p.substring(1);
}

/// How much of its power the fan runs at, 0..1, for the card's backdrop to fill as a dimmer light's does: the speed it
/// reports (66% fills two thirds, Low / Medium / High a third, two thirds, all). 0 when it is off or has no speed (a
/// fan that only has presets has no level to show).
double fanFillFraction(String state, Map<String, dynamic> attrs) {
  if (!fanIsOn(state)) return 0;
  return ((fanPercent(attrs) ?? 0) / 100.0).clamp(0.0, 1.0);
}

/// "Speed 2 of 3" for a fan with a few fixed speeds (its step is 20% or more), else ''. `percentage_step` is the
/// size of one speed; a fan with a fine step (1%) has no useful "of N".
String fanSpeedText(Map<String, dynamic> attrs) {
  final pct = fanPercent(attrs);
  final stepRaw = attrs['percentage_step'];
  final step = stepRaw is num ? stepRaw.toDouble() : double.tryParse(stepRaw?.toString() ?? '');
  if (pct == null || pct <= 0 || step == null || step < 20) return '';
  return t('fan.speed_of', {'speed': fanSpeedIndex(attrs), 'steps': fanSpeedLevels(attrs).length});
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
  return preset.isNotEmpty ? fanPresetLabel(preset) : 'On';
}

/// How long one turn of the spinning icon takes: about 2.2 s at a crawl down to 0.5 s at full speed; a fan that does
/// not report a speed turns at a medium pace.
Duration fanSpinPeriod(Map<String, dynamic> attrs) {
  final pct = fanPercent(attrs);
  if (pct == null) return const Duration(milliseconds: 1400);
  return Duration(milliseconds: (2200 - pct / 100 * 1700).round().clamp(500, 2200));
}

/// Turns [child], a square of [size], once every [period] while [spinning] (clockwise, or the other way when [reverse]), and stands still (at rest, no animation running) otherwise.
/// A continuous animation keeps the screen redrawing and costs a large share of a core (see the performance
/// guidelines): it runs only while the fan is on.
class FanSpinner extends StatefulWidget {
  final bool spinning;
  final bool reverse; // turn the other way: counter-clockwise
  final Duration period;
  final double size;
  final Widget child;

  const FanSpinner({
    Key? key,
    required this.spinning,
    required this.period,
    required this.size,
    required this.child,
    this.reverse = false,
  }) : super(key: key);

  @override
  State<FanSpinner> createState() => _FanSpinnerState();
}

class _FanSpinnerState extends State<FanSpinner> with SingleTickerProviderStateMixin {
  // Created in initState, not lazily: a fan that never turned would otherwise create it for the first time in dispose.
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.period);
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
    return SizedBox.square(
      dimension: widget.size,
      child: Flow.unwrapped(
        clipBehavior: Clip.none,
        delegate: _SpinDelegate(_controller, reverse: widget.reverse),
        children: [widget.child],
      ),
    );
  }
}

/// Turns the icon when it is painted, without a rebuild: a widget rebuilt under a [LayoutBuilder] makes it lay out again,
/// with everything around it, on every frame.
class _SpinDelegate extends FlowDelegate {
  final Animation<double> turns;
  final bool reverse;

  _SpinDelegate(this.turns, {required this.reverse}) : super(repaint: turns);

  @override
  void paintChildren(FlowPaintingContext context) {
    final center = context.size.center(Offset.zero);
    final angle = (reverse ? -turns.value : turns.value) * 2 * math.pi;
    context.paintChild(
      0,
      transform: Matrix4.translationValues(center.dx, center.dy, 0)
        ..rotateZ(angle)
        ..translate(-center.dx, -center.dy),
    );
  }

  @override
  bool shouldRepaint(_SpinDelegate oldDelegate) => turns != oldDelegate.turns || reverse != oldDelegate.reverse;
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
      size: size,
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

/// What a remote Home Assistant `fan` entity can do, from the capabilities the integration sends.
class FanCapabilities {
  final Set<String> capabilities;

  const FanCapabilities(this.capabilities);

  factory FanCapabilities.fromHaEntity(HaEntityState ent) => FanCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canToggle => has('toggle');
  bool get canSetSpeed => has('set_speed');
  bool get canOscillate => has('oscillate');
  bool get canSetDirection => has('direction');
  bool get canSetPreset => has('preset_mode');
  bool get hasAnyInteractive => canToggle || canSetSpeed || canOscillate || canSetDirection || canSetPreset;
}

/// The size of one speed step, 1 when the fan does not say.
double fanStep(Map<String, dynamic> attrs) {
  final raw = attrs['percentage_step'];
  final step = raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '');
  return (step == null || step <= 0) ? 1 : step;
}

/// A fan with a few fixed speeds (3 speeds is a step of 33%) is set with one button per speed; one with a fine step
/// with a slider. 20% is the line: five speeds or fewer.
bool fanHasDiscreteSpeeds(Map<String, dynamic> attrs) => fanStep(attrs) >= 20;

/// Up to this many speeds are listed one button each (with Off, four buttons); a fan with more is stepped with up and
/// down arrows, which leave room for the readout and the switches.
const int _kMaxListedSpeeds = 3;

/// The speed levels of a fan with a few fixed speeds, slowest first, each as the percentage that selects it.
List<int> fanSpeedLevels(Map<String, dynamic> attrs) {
  final step = fanStep(attrs);
  final steps = (100 / step).round().clamp(1, 100);
  return [for (var i = 1; i <= steps; i++) (i == steps ? 100 : (i * step).round().clamp(1, 100))];
}

/// The path of one of the icons Home Assistant's fan dialog draws on its buttons (`speed_1`, `oscillate`, `reverse`...),
/// or null when it did not send it.
String? fanControlIcon(Map<String, dynamic> attrs, String key) {
  final icons = attrs['control_icons'];
  final path = icons is Map ? icons[key] : null;
  return path is String && path.isNotEmpty ? path : null;
}

/// What a speed button says: Low, Medium and High for a three-speed fan, as Home Assistant does, else its number.
String fanSpeedLabel(int speed, int speeds) {
  if (speeds == 3) return t(const ['fan.speed_low', 'fan.speed_medium', 'fan.speed_high'][speed - 1]);
  return '$speed';
}

/// The preset modes the fan offers (empty when it has none).
List<String> fanPresetModes(Map<String, dynamic> attrs) {
  final raw = attrs['preset_modes'];
  if (raw is! List) return const [];
  return [for (final m in raw) if (m is String && m.trim().isNotEmpty) m];
}

/// Action callbacks for a controllable [FanCard] and [FanDetailsPopup].
class FanControls {
  final FanCapabilities capabilities;
  final FanControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onToggle;
  final ValueChanged<int>? onSetPercentage;
  final ValueChanged<bool>? onOscillate;
  final ValueChanged<String>? onSetDirection;
  final ValueChanged<String>? onSetPreset;

  const FanControls({
    required this.capabilities,
    this.forEntity,
    this.onToggle,
    this.onSetPercentage,
    this.onOscillate,
    this.onSetDirection,
    this.onSetPreset,
  });

  factory FanControls.forHaEntity(
    HaEntityState ent, {
    FanCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? FanCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'fan', service, data);
      }
    }

    return FanControls(
      capabilities: caps,
      forEntity: (next) => FanControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onToggle: caps.canToggle ? () => send('toggle') : null,
      onSetPercentage: caps.canSetSpeed ? (pct) => send('set_percentage', {'percentage': pct.clamp(0, 100)}) : null,
      onOscillate: caps.canOscillate ? (on) => send('oscillate', {'oscillating': on}) : null,
      onSetDirection: caps.canSetDirection ? (dir) => send('set_direction', {'direction': dir}) : null,
      onSetPreset: caps.canSetPreset ? (mode) => send('set_preset_mode', {'preset_mode': mode}) : null,
    );
  }
}

class _FanBackdropPainter extends CustomPainter {
  final double fillFraction;
  final Color fillColor;
  final Color borderColor;
  final bool horizontal;

  const _FanBackdropPainter({
    required this.fillFraction,
    required this.fillColor,
    required this.borderColor,
    required this.horizontal,
  });

  @override
  void paint(Canvas canvas, Size size) {
    paintProportionalBackdrop(
      canvas,
      size,
      isActive: true,
      fillFraction: fillFraction,
      fillColor: fillColor,
      borderColor: borderColor,
      horizontal: horizontal,
    );
  }

  @override
  bool shouldRepaint(_FanBackdropPainter old) =>
      old.fillFraction != fillFraction ||
      old.fillColor != fillColor ||
      old.borderColor != borderColor ||
      old.horizontal != horizontal;
}

/// 1u/2u/3u card for Home Assistant `fan.*` entities: on or off, the speed, and the preset. Read-only, a tap opens the
/// popup; with [controls] a tap switches the fan and a long press opens the popup.
class FanCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final FanControls? controls;

  const FanCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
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
        padding: slot.size == WidgetSize.small
            ? kSmallCardPadding
            : const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: slot.size == WidgetSize.small
            ? SmallCardNotice(
                icon: Icons.toys_outlined,
                color: color,
                title: name,
                isUnlisted: isUnlisted,
              )
            : Column(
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
    final ctrl = controls;
    final bool interactive = ctrl != null && ctrl.capabilities.hasAnyInteractive;
    final stateLower = rawState.trim().toLowerCase();
    // A tap never changes the card ahead of Home Assistant, and does nothing while the fan is offline.
    final bool canTap = interactive && ctrl.onToggle != null && stateLower != 'unavailable' && stateLower != 'unknown';
    // A fan with a speed fills the card's backdrop with it, as a dimmer light does; the text and icon turn white to
    // read over the fill.
    final double fill = fanFillFraction(rawState, attrs);
    final bool hasFill = fill > 0;
    final Widget card = Container(
      key: const Key('fan_card'),
      width: double.infinity,
      decoration: hasFill ? null : cardBackdrop(null),
      padding: slot.size == WidgetSize.small
          ? kSmallCardPadding
          : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
      child: withPopupCornerBadge(
        show: true,
        isSmall: slot.size == WidgetSize.small,
        icon: interactive ? Icons.tune : Icons.info_outline,
        badgeKey: interactive ? const Key('fan_card_more_icon') : null,
        child: _buildBody(name: name, attrs: attrs, color: color, hasFill: hasFill),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: interactive ? (canTap ? ctrl.onToggle : null) : () => _openDetailsPopup(context),
      onLongPress: interactive ? () => _openDetailsPopup(context) : null,
      child: hasFill
          ? CustomPaint(
              key: const Key('fan_backdrop_paint'),
              painter: _FanBackdropPainter(
                fillFraction: fill,
                fillColor: color,
                borderColor: Color.lerp(color, Colors.white, 0.25) ?? color,
                horizontal: slot.size == WidgetSize.small,
              ),
              child: card,
            )
          : card,
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => FanDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
          controls: controls,
        ),
    );
  }

  Widget _buildBody({
    required String name,
    required Map<String, dynamic> attrs,
    required Color color,
    bool hasFill = false,
  }) {
    // Over the fill the icon and the value are white; on the plain card they are the fan's colour.
    final Color ink = hasFill ? Colors.white : color;
    final state = entity!.state;
    final headline = fanHeadline(state, attrs, wordsOf(entity));
    final preset = fanPreset(attrs);
    final pct = fanIsOn(state) ? fanPercent(attrs) : null;
    if (slot.size == WidgetSize.small) {
      return SmallCardBody(
        icon: (size) => FanIcon(iconSvgPath: entity!.iconSvg, state: state, attrs: attrs, color: ink, size: size),
        figure: pct != null ? '$pct%' : null,
        figureKey: const Key('fan_card_percent'),
        topColor: ink,
        hasBadge: true,
        title: name,
        // Under a speed, the preset it runs in; else the word for the state.
        value: SmallCardValue(
          pct == null ? headline : (preset.isNotEmpty ? fanPresetLabel(preset) : fanStatusLabel(state, wordsOf(entity))),
          color: ink,
          underFigure: pct != null,
        ),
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
                FanIcon(iconSvgPath: entity!.iconSvg, state: state, attrs: attrs, color: ink, size: iconSize),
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
                  style: TextStyle(color: ink, fontSize: large ? 26 : 20, fontWeight: FontWeight.w700),
                ),
                // The preset next to a speed ("Auto" under "66%"); when the headline already is the preset, nothing
                // repeats it.
                if (fanIsOn(state) && preset.isNotEmpty && pct != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    fanPresetLabel(preset),
                    key: const Key('fan_card_preset'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: hasFill ? Colors.white70 : Colors.white60, fontSize: 12, fontWeight: FontWeight.w500),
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

/// Popup for a fan: the speed, the preset, and what is switched on. Read-only, it is one page. With [controls] it also
/// switches the fan, sets its speed, oscillation and direction, and (a second page) its preset. Swipe up, the close
/// button, or 12 s without a touch closes it.
class FanDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final FanControls? controls;

  const FanDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
    this.controls,
  }) : super(key: key);

  @override
  State<FanDetailsPopup> createState() => _FanDetailsPopupState();
}

class _FanDetailsPopupState extends State<FanDetailsPopup> {
  Timer? _inactivityTimer;
  final ValueNotifier<double?> _previewSpeed = ValueNotifier<double?>(null);
  final PageController _pages = LoopingPageView.newController();
  final ScrollController _presetScroll = ScrollController();
  VoidCallback? _unregisterPopupNav;
  int _page = 0;
  int _pageCount = 1; // 2 when the fan offers presets; set while building

  @override
  void initState() {
    super.initState();
    _unregisterPopupNav = PopupNavigation.register(_handleRemotePageStep);
    _resetInactivityTimer();
  }

  /// Previous / next from the web console's LCD mirror: cycle the pages (with wrap-around). The popup always absorbs
  /// the command, so it never reaches the page behind it.
  bool _handleRemotePageStep(int delta) {
    if (!mounted) return false;
    _resetInactivityTimer();
    final next = PopupNavigation.stepLooping(_pages, pageCount: _pageCount, delta: delta);
    if (next != _page) setState(() => _page = next);
    return true;
  }

  @override
  void dispose() {
    _unregisterPopupNav?.call();
    _inactivityTimer?.cancel();
    _previewSpeed.dispose();
    _pages.dispose();
    _presetScroll.dispose();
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

  /// One touch target of the control page: [icon] over a short [label], filled when [highlighted].
  Widget _controlBtn({
    required Key key,
    required IconData icon,
    String? iconSvg,
    required String label,
    required Color color,
    required bool highlighted,
    required VoidCallback? onTap,
    bool inline = false, // icon beside the label, for a button in a tall list
  }) {
    final glyph = LightIcon(iconSvgPath: iconSvg, color: Colors.white, size: 18, fallbackIcon: icon);
    final text = Text(
      label,
      maxLines: 1,
      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
    );
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap == null
          ? null
          : () {
              _resetInactivityTimer();
              onTap();
            },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        decoration: BoxDecoration(
          color: highlighted ? color.withValues(alpha: 0.28) : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: highlighted ? color : Colors.white24),
        ),
        child: inline
            // A list entry: a name that does not fit scrolls.
            ? Row(
                children: [
                  glyph,
                  const SizedBox(width: 6),
                  Expanded(child: MarqueeText(text: label, style: text.style!)),
                ],
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(mainAxisSize: MainAxisSize.min, children: [glyph, const SizedBox(height: 2), text]),
              ),
      ),
    );
  }

  /// A fan with a fine speed step, laid out as the light's brightness page: "Speed" and a pill with the percentage on
  /// the first line (a tap on the pill switches the fan; it reads Off when the fan is), the slider filling the rest.
  Widget _fineSpeedPage(HaEntityState ent, FanControls ctrl, Color color) {
    final attrs = ent.attributes;
    final on = fanIsOn(ent.state);
    final pct = on ? fanPercent(attrs) : null;
    final step = fanStep(attrs);
    final offline = ['unavailable', 'unknown', ''].contains(ent.state.trim().toLowerCase());
    // Text on the filled header: dark on a light accent, white on a dark one.
    final fg = ThemeData.estimateBrightnessForColor(color) == Brightness.light ? const Color(0xFF0A0A0E) : Colors.white;
    return ValueListenableBuilder<double?>(
      valueListenable: _previewSpeed,
      builder: (_, preview, __) {
        final val = (preview ?? ((pct ?? 0) / 100.0)).clamp(0.01, 1.0);
        final shown = (val * 100).round().clamp(1, 100);
        return Column(
          children: [
            // The dimmer's header: one button, the icon on the left, the name over the state in the middle, filled with
            // the accent when the fan is on. A tap switches the fan.
            GestureDetector(
              key: const Key('fan_popup_power_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: offline
                  ? null
                  : () {
                      _resetInactivityTimer();
                      _previewSpeed.value = null;
                      ctrl.onToggle?.call();
                    },
              child: Container(
                width: double.infinity,
                height: 52,
                decoration: BoxDecoration(
                  color: on ? color : const Color(0xFF222226),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: on ? Color.lerp(color, Colors.white, 0.25)! : const Color(0xFF38383F),
                    width: 1.5,
                  ),
                ),
                child: Stack(
                  children: [
                    Positioned(
                      left: 10,
                      top: 0,
                      bottom: 0,
                      child: Center(
                        child: FanIcon(
                          iconSvgPath: ent.iconSvg,
                          state: ent.state,
                          attrs: attrs,
                          color: on ? fg : Colors.white,
                          size: 20,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 32),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              widget.title.isNotEmpty ? widget.title : t('name.fan'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: on ? fg : Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              key: const Key('fan_popup_percent'),
                              on
                                  ? '${preview != null ? shown : (pct ?? shown)}%'
                                  : (preview != null ? t('main.off_pct', {'pct': '$shown'}) : t('main.off')),
                              style: TextStyle(
                                color: on ? fg : (preview != null ? Colors.white70 : Colors.white38),
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: RepaintBoundary(
                child: VerticalDimmerSlider(
                  key: const Key('fan_popup_speed_slider'),
                  value: val,
                  isPowered: on || preview != null,
                  accentColor: color,
                  onChanged: (v) {
                    _resetInactivityTimer();
                    _previewSpeed.value = v;
                  },
                  onChangeEnd: (v) {
                    _resetInactivityTimer();
                    var level = (v * 100).round();
                    if (step > 1) level = ((level / step).round() * step).round();
                    _previewSpeed.value = null;
                    ctrl.onSetPercentage?.call(level.clamp(1, 100));
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// A fan with presets and no speed: the state (or the active preset) on top, then one list, the presets and Off last,
  /// the active entry lit. Picking a preset sets it; Off switches the fan off.
  Widget _presetListPage(HaEntityState ent, FanControls ctrl, Color color) {
    final attrs = ent.attributes;
    final on = fanIsOn(ent.state);
    final offline = ['unavailable', 'unknown', ''].contains(ent.state.trim().toLowerCase());
    final presets = fanPresetModes(attrs);
    final active = on ? fanPreset(attrs) : '';
    Widget presetBtn(int i) => _controlBtn(
          key: Key('fan_popup_preset_$i'),
          icon: Icons.auto_awesome,
          label: fanPresetLabel(presets[i]),
          color: color,
          highlighted: presets[i] == active,
          inline: true,
          onTap: offline ? null : () => ctrl.onSetPreset?.call(presets[i]),
        );
    final off = _controlBtn(
      key: const Key('fan_popup_off_btn'),
      icon: Icons.power_settings_new,
      iconSvg: fanControlIcon(attrs, 'off'),
      label: fanStatusLabel('off'), // not ent.labels: those word the fan's current state
      color: color,
      highlighted: !on,
      inline: true,
      onTap: offline || !on ? null : ctrl.onToggle,
    );
    final readout = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        active.isNotEmpty ? fanPresetLabel(active) : fanStatusLabel(ent.state, ent.labels),
        key: const Key('fan_popup_percent'),
        style: TextStyle(color: active.isNotEmpty ? Colors.white : color, fontSize: 24, fontWeight: FontWeight.w700),
      ),
    );
    // Up to four presets and Off stretch to fill the area. With more, only the presets scroll: Off stays pinned under
    // them, so it is always in reach.
    final Widget list = presets.length <= 4
        ? Column(
            key: const Key('fan_popup_preset_list'),
            children: [
              for (var i = 0; i < presets.length; i++) ...[Expanded(child: presetBtn(i)), const SizedBox(height: 5)],
              Expanded(child: off),
            ],
          )
        : Column(
            children: [
              Expanded(
                // The scrollbar has a gutter of its own at the right edge, clear of the buttons.
                child: ScrollbarTheme(
                  data: const ScrollbarThemeData(thickness: WidgetStatePropertyAll(4), radius: Radius.circular(2)),
                  child: Scrollbar(
                  controller: _presetScroll,
                  thumbVisibility: true,
                  child: ListView.separated(
                    key: const Key('fan_popup_preset_list'),
                    controller: _presetScroll,
                    padding: const EdgeInsets.only(right: 14),
                    itemCount: presets.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, i) => SizedBox(height: 40, child: presetBtn(i)),
                  ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(height: 40, child: off),
            ],
          );
    return Column(children: [readout, const SizedBox(height: 8), Expanded(child: list)]);
  }

  /// A fan with a few fixed speeds, laid out as Home Assistant does: the speed (or the state) on top, one list of
  /// buttons, highest speed first and Off last, and the switches in a row underneath. Off is part of the list, so there
  /// is no separate power button; the active entry is lit.
  Widget _discretePage(HaEntityState ent, FanControls ctrl, Color color, {required bool inline}) {
    final attrs = ent.attributes;
    final caps = ctrl.capabilities;
    final on = fanIsOn(ent.state);
    final pct = on ? fanPercent(attrs) : null;
    final offline = ['unavailable', 'unknown', ''].contains(ent.state.trim().toLowerCase());
    final levels = fanSpeedLevels(attrs);
    final current = fanSpeedIndex(attrs);
    final reverse = fanIsReverse(attrs);
    final bottom = <Widget>[
      if (inline && caps.canOscillate)
        _controlBtn(
          key: const Key('fan_popup_oscillate_btn'),
          icon: Icons.swap_horiz,
          iconSvg: fanControlIcon(attrs, 'oscillate'),
          label: t('fan.oscillate'),
          color: color,
          highlighted: attrs['oscillating'] == true,
          onTap: offline ? null : () => ctrl.onOscillate?.call(attrs['oscillating'] != true),
        ),
      if (inline && caps.canSetDirection)
        _controlBtn(
          key: const Key('fan_popup_direction_btn'),
          icon: reverse ? Icons.rotate_left : Icons.rotate_right,
          iconSvg: fanControlIcon(attrs, reverse ? 'reverse' : 'forward'),
          label: reverse ? t('fan.reverse') : t('fan.forward'),
          color: color,
          highlighted: false,
          onTap: offline ? null : () => ctrl.onSetDirection?.call(reverse ? 'forward' : 'reverse'),
        ),
    ];
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            pct != null ? '$pct%' : fanStatusLabel(ent.state, ent.labels),
            key: const Key('fan_popup_percent'),
            style: TextStyle(color: pct != null ? Colors.white : color, fontSize: 24, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(height: 8),
        if (levels.length > _kMaxListedSpeeds) ...[
          // Too many speeds for a list on this screen: step through them, and Off stays its own button.
          if (current > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                current == levels.length ? t('fan.max') : t('fan.speed_of', {'speed': current, 'steps': levels.length}),
                key: const Key('fan_popup_speed_text'),
                style: const TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          Expanded(
            child: _controlBtn(
              key: const Key('fan_popup_speed_up'),
              icon: Icons.keyboard_arrow_up,
              label: t('fan.faster'),
              color: color,
              highlighted: false,
              onTap: offline || current >= levels.length ? null : () => ctrl.onSetPercentage?.call(levels[current]),
            ),
          ),
          const SizedBox(height: 5),
          Expanded(
            child: _controlBtn(
              key: const Key('fan_popup_speed_down'),
              icon: Icons.keyboard_arrow_down,
              label: t('fan.slower'),
              color: color,
              highlighted: false,
              onTap: offline || current <= 1 ? null : () => ctrl.onSetPercentage?.call(levels[current - 2]),
            ),
          ),
          const SizedBox(height: 5),
        ] else
        for (var i = levels.length; i >= 1; i--) ...[
          Expanded(
            child: _controlBtn(
              key: Key('fan_popup_speed_$i'),
              icon: Icons.toys,
              iconSvg: levels.length == 3 ? fanControlIcon(attrs, 'speed_$i') : null,
              label: fanSpeedLabel(i, levels.length),
              color: color,
              highlighted: current == i,
              inline: true,
              onTap: offline ? null : () => ctrl.onSetPercentage?.call(levels[i - 1]),
            ),
          ),
          const SizedBox(height: 5),
        ],
        Expanded(
          child: _controlBtn(
            key: const Key('fan_popup_off_btn'),
            icon: Icons.power_settings_new,
            iconSvg: fanControlIcon(attrs, 'off'),
            // Not ent.labels: those are Home Assistant's word for the fan's current state, which is not "Off" here.
            label: fanStatusLabel('off'),
            color: color,
            highlighted: !on,
            inline: true,
            // Off is a list entry, but only a fan that is on can be switched off from it; a tap on a lit Off does nothing.
            onTap: offline || !on ? null : ctrl.onToggle,
          ),
        ),
        if (bottom.isNotEmpty) ...[
          const SizedBox(height: 6),
          SizedBox(
            height: 44,
            child: Row(
              children: [
                for (var i = 0; i < bottom.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(child: bottom[i]),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// The control page of a fan without a few fixed speeds: the slider on the left (when the fan has a speed), the
  /// readout, power and the switches on the right.
  Widget _controlPage(HaEntityState ent, FanControls ctrl, Color color, {required bool inline}) {
    final attrs = ent.attributes;
    final caps = ctrl.capabilities;
    if (_isPresetOnly(ctrl, attrs)) return _presetListPage(ent, ctrl, color);
    if (caps.canSetSpeed && fanHasDiscreteSpeeds(attrs)) return _discretePage(ent, ctrl, color, inline: inline);
    if (caps.canSetSpeed) return _fineSpeedPage(ent, ctrl, color);
    final on = fanIsOn(ent.state);
    final pct = on ? fanPercent(attrs) : null;
    final offline = ['unavailable', 'unknown', ''].contains(ent.state.trim().toLowerCase());
    final reverse = fanIsReverse(attrs);

    final right = Column(
      children: [
        ValueListenableBuilder<double?>(
          valueListenable: _previewSpeed,
          builder: (_, preview, __) {
            final shown = preview != null ? (preview * 100).round().clamp(1, 100) : pct;
            return FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                shown != null ? '$shown%' : fanStatusLabel(ent.state, ent.labels),
                key: const Key('fan_popup_percent'),
                style: TextStyle(color: shown != null ? Colors.white : color, fontSize: 22, fontWeight: FontWeight.w700),
              ),
            );
          },
        ),
        const SizedBox(height: 6),
        Expanded(
          child: _controlBtn(
            key: const Key('fan_popup_power_btn'),
            icon: Icons.power_settings_new,
            label: on ? t('fan.turn_off') : t('fan.turn_on'),
            color: color,
            highlighted: on,
            onTap: offline ? null : ctrl.onToggle,
          ),
        ),
        if (inline && caps.canOscillate) ...[
          const SizedBox(height: 6),
          Expanded(
            child: _controlBtn(
              key: const Key('fan_popup_oscillate_btn'),
              icon: Icons.swap_horiz,
              iconSvg: fanControlIcon(attrs, 'oscillate'),
              label: t('fan.oscillate'),
              color: color,
              highlighted: attrs['oscillating'] == true,
              onTap: offline ? null : () => ctrl.onOscillate?.call(attrs['oscillating'] != true),
            ),
          ),
        ],
        if (inline && caps.canSetDirection) ...[
          const SizedBox(height: 6),
          Expanded(
            child: _controlBtn(
              key: const Key('fan_popup_direction_btn'),
              icon: reverse ? Icons.rotate_left : Icons.rotate_right,
              iconSvg: fanControlIcon(attrs, reverse ? 'reverse' : 'forward'),
              label: reverse ? t('fan.reverse') : t('fan.forward'),
              color: color,
              highlighted: false,
              onTap: offline ? null : () => ctrl.onSetDirection?.call(reverse ? 'forward' : 'reverse'),
            ),
          ),
        ],
      ],
    );

    // No speed to set: the icon above the readout, power and switches.
    return Column(
      children: [
        FanIcon(iconSvgPath: ent.iconSvg, state: ent.state, attrs: attrs, color: color, size: 44),
        const SizedBox(height: 8),
        Expanded(child: right),
      ],
    );
  }

  /// Whether the switches and presets get a page of their own, to the right of the speed: when there are presets, or
  /// when there is a speed control that would otherwise share its page with them. A fan with only a power button keeps
  /// its switches on that page.
  bool _hasOptionsPage(FanControls ctrl, Map<String, dynamic> attrs) {
    final caps = ctrl.capabilities;
    final switches = caps.canOscillate || caps.canSetDirection;
    if (_isPresetOnly(ctrl, attrs)) return switches; // the presets are page 1; the switches get the second page
    final hasPresets = caps.canSetPreset && fanPresetModes(attrs).isNotEmpty;
    return hasPresets || (caps.canSetSpeed && switches);
  }

  /// A fan with presets and no speed: its presets and Off are one list on the first page, as the speeds are for a fan
  /// with a few of them.
  bool _isPresetOnly(FanControls ctrl, Map<String, dynamic> attrs) =>
      ctrl.capabilities.canSetPreset && !ctrl.capabilities.canSetSpeed && fanPresetModes(attrs).isNotEmpty;

  /// The second page: Oscillate and Forward / Reverse on top, then the presets filling the rest of the area, the active
  /// one lit. Without presets the two switches share the whole page.
  Widget _optionsPage(HaEntityState ent, FanControls ctrl, Color color) {
    final attrs = ent.attributes;
    final caps = ctrl.capabilities;
    final offline = ['unavailable', 'unknown', ''].contains(ent.state.trim().toLowerCase());
    final presets = caps.canSetPreset && !_isPresetOnly(ctrl, attrs) ? fanPresetModes(attrs) : const <String>[];
    final active = fanIsOn(ent.state) ? fanPreset(attrs) : '';
    final reverse = fanIsReverse(attrs);
    final switches = <Widget>[
      if (caps.canOscillate)
        _controlBtn(
          key: const Key('fan_popup_oscillate_btn'),
          icon: Icons.swap_horiz,
          iconSvg: fanControlIcon(attrs, 'oscillate'),
          label: t('fan.oscillate'),
          color: color,
          highlighted: attrs['oscillating'] == true,
          onTap: offline ? null : () => ctrl.onOscillate?.call(attrs['oscillating'] != true),
        ),
      if (caps.canSetDirection)
        _controlBtn(
          key: const Key('fan_popup_direction_btn'),
          icon: reverse ? Icons.rotate_left : Icons.rotate_right,
          iconSvg: fanControlIcon(attrs, reverse ? 'reverse' : 'forward'),
          label: reverse ? t('fan.reverse') : t('fan.forward'),
          color: color,
          highlighted: false,
          onTap: offline ? null : () => ctrl.onSetDirection?.call(reverse ? 'forward' : 'reverse'),
        ),
    ];
    Widget presetButton(int i) => _controlBtn(
          key: Key('fan_popup_preset_$i'),
          icon: Icons.auto_awesome,
          label: fanPresetLabel(presets[i]),
          color: color,
          highlighted: presets[i] == active,
          inline: true,
          onTap: () => ctrl.onSetPreset?.call(presets[i]),
        );
    if (presets.isEmpty) {
      return Column(
        children: [
          for (var i = 0; i < switches.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            Expanded(child: switches[i]),
          ],
        ],
      );
    }
    // Up to four presets stretch to fill the area, as the speeds do; more scroll.
    final Widget presetArea = presets.length <= 4
        ? Column(
            key: const Key('fan_popup_preset_list'),
            children: [
              for (var i = 0; i < presets.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                Expanded(child: presetButton(i)),
              ],
            ],
          )
        : ListView.separated(
            key: const Key('fan_popup_preset_list'),
            padding: EdgeInsets.zero,
            itemCount: presets.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (_, i) => SizedBox(height: 40, child: presetButton(i)),
          );
    return Column(
      children: [
        if (switches.isNotEmpty) ...[
          SizedBox(
            height: 52,
            child: Row(
              children: [
                for (var i = 0; i < switches.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(child: switches[i]),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        Expanded(child: presetArea),
      ],
    );
  }

  /// The control pages. The page view reaches from edge to edge of the popup, so a swipe can start anywhere; [frame] puts
  /// each page in its own backdrop with the side margin, so the backdrop swipes with its page.
  Widget _controlBody(
    HaEntityState ent,
    FanControls ctrl,
    Color color, {
    required Widget Function(Widget page) frame,
  }) {
    final split = _hasOptionsPage(ctrl, ent.attributes);
    _pageCount = split ? 2 : 1;
    if (!split) return frame(_controlPage(ent, ctrl, color, inline: true));
    return Column(
      children: [
        Expanded(
          child: LoopingPageView(
            key: const Key('fan_popup_pages'),
            controller: _pages,
            onPageChanged: (i) {
              _resetInactivityTimer();
              setState(() => _page = i);
            },
            children: [
              frame(_controlPage(ent, ctrl, color, inline: false)),
              frame(_optionsPage(ent, ctrl, color)),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < 2; i++)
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
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final ctrl = widget.controls?.forEntity?.call(ent) ?? widget.controls;
    if (widget.controls?.forEntity != null && !ent.controllable) {
      // Remote control was withdrawn while the popup was open: leave rather than show dead buttons.
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
    final attrs = ent.attributes;
    final on = fanIsOn(ent.state);
    final color = widget.hasCustomAccent ? widget.accentColor : fanStatusColor(ent.state);
    final pct = on ? fanPercent(attrs) : null;
    final preset = on ? fanPreset(attrs) : '';
    final speed = on ? fanSpeedText(attrs) : '';
    final modes = on ? fanModes(attrs) : const <({IconData icon, String label})>[];

    // A fan with a fine speed step gets the dimmer's screen: black, a Close pill at the top right, the icon, name and
    // state in one button, and the slider taking the rest.
    if (ctrl != null && ctrl.capabilities.canSetSpeed && !fanHasDiscreteSpeeds(attrs) && !_isPresetOnly(ctrl, attrs)) {
      return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _resetInactivityTimer(),
        child: PopupSwipe(
          key: const Key('fan_details_popup'),
          onClose: _close,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        GestureDetector(
                          key: const Key('fan_popup_close'),
                          onTap: _close,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(8)),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.close, color: Colors.white70, size: 14),
                                const SizedBox(width: 3),
                                Text(t('main.close'), style: const TextStyle(color: Colors.white70, fontSize: 11)),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _controlBody(
                        ent,
                        ctrl,
                        color,
                        frame: (page) => Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: page),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('fan_details_popup'),
        onClose: _close,
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            // The control pages reach from edge to edge, so the side margin belongs to the title and to each page.
            child: Padding(
              padding: EdgeInsets.fromLTRB(ctrl != null ? 0 : 10, 8, ctrl != null ? 0 : 10, 10),
              child: Column(
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: ctrl != null ? 10 : 0),
                    child: Row(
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
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: ctrl != null
                        ? _controlBody(
                            ent,
                            ctrl,
                            color,
                            frame: (page) => Padding(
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
                                padding: const EdgeInsets.all(12),
                                child: page,
                              ),
                            ),
                          )
                        : Container(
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
                                  MarqueeText(
                                    key: const Key('fan_popup_state'),
                                    text: fanStatusLabel(ent.state, ent.labels),
                                    textAlign: TextAlign.center,
                                    maxShrinkFactor: 0.8,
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
                                          fanPresetLabel(preset),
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

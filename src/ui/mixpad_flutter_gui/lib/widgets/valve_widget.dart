import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import '../services/ui_ipc_service.dart';
import 'marquee_text.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import 'dimmer_slider.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

const Color _kOpen = Color(0xFF38BDF8);
const Color _kOpenGas = Color(0xFFFF9500);
const Color _kClosed = Color(0xFF34D399);
const Color _kMoving = Color(0xFF2DD4BF);
const Color _kOther = Color(0xFF94A3B8);

String _norm(String state) => state.trim().toLowerCase();

/// `Open`, `Closed`, `Opening`, `Closing`; `Offline` when Home Assistant cannot reach it and `No value` when it has
/// not reported yet.
/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String valveStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('valve.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (_norm(state)) {
    case 'unavailable':
      return t('state.offline');
    case '':
    case 'unknown':
      return t('state.no_value');
    default:
      return state.trim();
  }
}

IconMotion? valveIconMotion(String state) {
  switch (_norm(state)) {
    case 'opening':
      return IconMotion.rise;
    case 'closing':
      return IconMotion.fall;
    default:
      return null;
  }
}

/// How far open it is, 0-100, for a valve that reports a position (`current_position`). Null for one that only opens
/// and closes (it has no percentage to show), and when Home Assistant has no state for it.
int? valvePosition(String state, Map<String, dynamic> attrs) {
  final s = _norm(state);
  if (s == 'unavailable' || s == 'unknown' || s.isEmpty) return null;
  final raw = attrs['current_position'];
  return raw is num ? raw.round().clamp(0, 100) : null;
}

/// Closed is green (nothing flows), open is blue (amber for a gas valve), on the move teal, anything else gray.
Color valveColor(String state, String deviceClass) {
  switch (_norm(state)) {
    case 'closed':
      return _kClosed;
    case 'opening':
    case 'closing':
      return _kMoving;
    case 'open':
      return _norm(deviceClass) == 'gas' ? _kOpenGas : _kOpen;
    default:
      return _kOther;
  }
}

IconData valveFallbackIcon(String state, String deviceClass) {
  if (_norm(deviceClass) == 'gas') return Icons.local_fire_department;
  return _norm(state) == 'closed' ? Icons.water_drop_outlined : Icons.water_drop;
}

/// Normalized capability set for a remote Home Assistant `valve` entity.
class ValveCapabilities {
  final Set<String> capabilities;

  const ValveCapabilities(this.capabilities);

  factory ValveCapabilities.fromHaEntity(HaEntityState ent) => ValveCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canOpen => has('open');
  bool get canClose => has('close');
  bool get canStop => has('stop');
  bool get canSetPosition => has('set_position');
  bool get hasAnyInteractive => canOpen || canClose || canStop || canSetPosition;
}

/// Action callbacks for a controllable [ValveCard] and [ValveDetailsPopup].
class ValveControls {
  final ValveCapabilities capabilities;
  final ValveControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;
  final VoidCallback? onStop;
  final ValueChanged<int>? onSetPosition;
  final ValueChanged<int>? onQuickAction;

  const ValveControls({
    required this.capabilities,
    this.forEntity,
    this.onOpen,
    this.onClose,
    this.onStop,
    this.onSetPosition,
    this.onQuickAction,
  });

  factory ValveControls.forHaEntity(
    HaEntityState ent, {
    ValveCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? ValveCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'valve', service, data);
      }
    }

    final int? pos = valvePosition(ent.state, ent.attributes);
    final bool isOpen = _norm(ent.state) == 'open' || (pos != null && pos > 0);

    return ValveControls(
      capabilities: caps,
      forEntity: (nextEnt) => ValveControls.forHaEntity(nextEnt, capabilities: caps, dispatch: dispatch),
      onOpen: caps.canOpen ? () => send('open_valve') : null,
      onClose: caps.canClose ? () => send('close_valve') : null,
      onStop: caps.canStop ? () => send('stop_valve') : null,
      onSetPosition: caps.canSetPosition
          ? (pos) => send('set_valve_position', {'position': pos.clamp(0, 100)})
          : null,
      onQuickAction: (_) {
        if (isOpen) {
          if (caps.canClose) send('close_valve');
        } else if (caps.canOpen) {
          send('open_valve');
        }
      },
    );
  }
}

/// 1u/2u/3u card for Home Assistant `valve.*` entities: read-only when [controls] is null, or opens
/// [ValveDetailsPopup] on tap when controllable.
class ValveCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final ValveControls? controls;

  const ValveCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
  }) : super(key: key);

  void _openDetailsPopup(BuildContext context, HaEntityState ent, ValveControls ctrl) {
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (ent.name.isNotEmpty ? ent.name : t('name.valve'));
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => ValveDetailsPopup(
          title: title,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
          controls: ctrl,
        ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = entity?.state ?? '';
    final dc = entity?.deviceClass ?? '';
    final attrs = entity?.attributes ?? const <String, dynamic>{};
    final color = isUnlisted ? const Color(0xFFFB7185) : (hasCustomAccent ? accentColor : valveColor(state, dc));
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.valve'));

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('valve_card'),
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
    final bool isInteractive = ctrl != null && ctrl.capabilities.hasAnyInteractive;
    final int? pos = valvePosition(state, attrs);
    Widget card;
    if (pos == null) {
      card = Container(
        key: const Key('valve_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: slot.size == WidgetSize.small
            ? const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0)
            : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
        child: withPopupCornerBadge(
          show: isInteractive,
          isSmall: slot.size == WidgetSize.small,
          icon: Icons.tune,
          badgeKey: const Key('valve_card_more_icon'),
          child: _buildBody(
            name: name,
            state: state,
            dc: dc,
            attrs: attrs,
            color: color,
            fg: Colors.white,
            subFg: Colors.white70,
            valueColor: color,
            iconColor: color,
          ),
        ),
      );
    } else {
      final double fillFraction = (pos / 100.0).clamp(0.0, 1.0);
      final bool hasFill = fillFraction > 0.0;
      final Color activeBorder = Color.lerp(color, Colors.white, 0.25) ?? color;
      const Color fg = Colors.white;
      const Color subFg = Colors.white70;
      final Color valueColor = hasFill ? Colors.white : color;
      final Color iconColor = hasFill ? Colors.white : color;
      const Color badgeColor = Colors.white54;

      card = CustomPaint(
        key: const Key('valve_backdrop_paint'),
        painter: _ValveBackdropPainter(
          fillFraction: fillFraction,
          fillColor: color,
          borderColor: hasFill ? activeBorder : const Color(0xFF38383F),
          horizontal: slot.size == WidgetSize.small,
        ),
        child: Container(
          key: const Key('valve_card'),
          width: double.infinity,
          padding: slot.size == WidgetSize.small
              ? const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0)
              : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
          child: withPopupCornerBadge(
            show: isInteractive,
            isSmall: slot.size == WidgetSize.small,
            icon: Icons.tune,
            color: badgeColor,
            badgeKey: const Key('valve_card_more_icon'),
            child: _buildBody(
              name: name,
              state: state,
              dc: dc,
              attrs: attrs,
              color: color,
              fg: fg,
              subFg: subFg,
              valueColor: valueColor,
              iconColor: iconColor,
            ),
          ),
        ),
      );
    }

    if (!isInteractive) return card;
    final bool isClosedGas = _norm(dc) == 'gas' && _norm(state) == 'closed';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: isClosedGas
          ? () => _openDetailsPopup(context, entity!, ctrl)
          : (ctrl.onQuickAction == null ? null : () => ctrl.onQuickAction!(100)),
      onLongPress: () => _openDetailsPopup(context, entity!, ctrl),
      child: card,
    );
  }

  Widget _buildBody({
    required String name,
    required String state,
    required String dc,
    required Map<String, dynamic> attrs,
    required Color color,
    required Color fg,
    required Color subFg,
    required Color valueColor,
    required Color iconColor,
  }) {
    final icon = StatusIconAnimator(
      motion: valveIconMotion(state),
      child: LightIcon(
        key: const Key('valve_icon'),
        iconSvgPath: entity!.iconSvg,
        color: iconColor,
        size: slot.size == WidgetSize.large ? 64 : (slot.size == WidgetSize.medium ? 44 : 26),
        fallbackIcon: valveFallbackIcon(state, dc),
      ),
    );
    if (slot.size == WidgetSize.small) {
      final pos = valvePosition(state, attrs);
      return Row(
        children: [
          icon,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The name has the whole width; the state and the percentage share the line under it.
                MarqueeText(
                  text: name,
                  style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                Row(
                  children: [
                    Expanded(
                      child: MarqueeText(
                        key: const Key('valve_card_line'),
                        text: valveStatusLabel(state, wordsOf(entity)),
                        style: TextStyle(color: valueColor, fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                    // The percentage is its own piece, so it is always whole and never scrolls away.
                    if (pos != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        '$pos%',
                        key: const Key('valve_card_percent'),
                        maxLines: 1,
                        style: TextStyle(color: valueColor, fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    }

    final large = slot.size == WidgetSize.large;
    final pos = valvePosition(state, attrs);
    // The position is the big number, with the status under it; with no position (offline, moving without one) the
    // status is the headline.
    final headline = pos != null ? '$pos%' : valveStatusLabel(state, wordsOf(entity));
    final showStatus = pos != null;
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
                  style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  headline,
                  key: const Key('valve_card_headline'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: valueColor, fontSize: large ? 28 : 22, fontWeight: FontWeight.w700),
                ),
                if (showStatus) ...[
                  const SizedBox(height: 2),
                  Text(
                    valveStatusLabel(state, wordsOf(entity)),
                    key: const Key('valve_card_status'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: subFg, fontSize: large ? 14 : 12, fontWeight: FontWeight.w600),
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

class _ValveBackdropPainter extends CustomPainter {
  final double fillFraction;
  final Color fillColor;
  final Color borderColor;
  final bool horizontal;

  const _ValveBackdropPainter({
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
      isActive: fillFraction > 0,
      fillFraction: fillFraction,
      fillColor: fillColor,
      borderColor: borderColor,
      horizontal: horizontal,
    );
  }

  @override
  bool shouldRepaint(_ValveBackdropPainter oldDelegate) {
    return oldDelegate.fillFraction != fillFraction ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.borderColor != borderColor ||
        oldDelegate.horizontal != horizontal;
  }
}

/// Control popup for remote `valve` entities (Open/Stop/Close, optional position fader, and gas hold-to-open).
class ValveDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final ValveControls controls;

  const ValveDetailsPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<ValveDetailsPopup> createState() => _ValveDetailsPopupState();
}

class _ValveDetailsPopupState extends State<ValveDetailsPopup> {
  Timer? _inactivityTimer;
  final ValueNotifier<double?> _previewPos = ValueNotifier<double?>(null);
  late final ValveCapabilities _caps;

  @override
  void initState() {
    super.initState();
    _caps = widget.controls.capabilities;
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    _previewPos.dispose();
    super.dispose();
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  Widget _actionBtn({
    required Key key,
    required IconData icon,
    required String label,
    required Color color,
    required bool highlighted,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap == null
          ? null
          : () {
              _resetInactivityTimer();
              onTap();
            },
      onLongPress: onLongPress == null
          ? null
          : () {
              _resetInactivityTimer();
              onLongPress();
            },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: highlighted ? color.withValues(alpha: 0.28) : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: highlighted ? color : Colors.white24),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(height: 4),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActionButtons({
    required ValveControls ctrl,
    required String stateLower,
    required Color color,
    required bool isMoving,
    required bool requireHoldToOpen,
    required double spacing,
  }) {
    final buttons = <Widget>[
      if (_caps.canOpen)
        Expanded(
          child: _actionBtn(
            key: const Key('valve_popup_open_btn'),
            icon: Icons.water_drop,
            label: requireHoldToOpen ? t('safety.hold_to_open') : t('valve.open'),
            color: color,
            highlighted: stateLower == 'open',
            onTap: requireHoldToOpen ? null : ctrl.onOpen,
            onLongPress: requireHoldToOpen ? ctrl.onOpen : null,
          ),
        ),
      if (_caps.canStop)
        Expanded(
          child: _actionBtn(
            key: const Key('valve_popup_stop_btn'),
            icon: Icons.stop,
            label: t('valve.stop'),
            color: _kMoving,
            highlighted: isMoving,
            onTap: ctrl.onStop,
          ),
        ),
      if (_caps.canClose)
        Expanded(
          child: _actionBtn(
            key: const Key('valve_popup_close_btn'),
            icon: Icons.water_drop_outlined,
            label: t('valve.close'),
            color: _kClosed,
            highlighted: stateLower == 'closed',
            onTap: ctrl.onClose,
          ),
        ),
    ];

    return Column(
      children: [
        for (var i = 0; i < buttons.length; i++) ...[
          if (i > 0) SizedBox(height: spacing),
          buttons[i],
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
    final stateLower = _norm(ent.state);
    final dcLower = _norm(ent.deviceClass);
    final color = widget.hasCustomAccent ? widget.accentColor : valveColor(ent.state, ent.deviceClass);
    final int? reportedPos = valvePosition(ent.state, ent.attributes);
    final bool isMoving = stateLower == 'opening' || stateLower == 'closing';
    final bool requireHoldToOpen = dcLower == 'gas' && stateLower == 'closed';

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('valve_details_popup'),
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
                          key: const Key('valve_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.valve'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      GestureDetector(
                        key: const Key('valve_popup_close'),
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
                  child: Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [color.withValues(alpha: 0.16), const Color(0xFF141418)],
                      ),
                      borderRadius: BorderRadius.circular(14.0),
                      border: Border.all(color: color.withValues(alpha: 0.45)),
                    ),
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      children: [
                        ValueListenableBuilder<double?>(
                          valueListenable: _previewPos,
                          builder: (_, preview, __) {
                            final int? displayPos = preview != null
                                ? (preview <= 0.015 ? 0 : (preview * 100).round().clamp(1, 100))
                                : reportedPos;
                            return Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  valveStatusLabel(ent.state, wordsOf(ent)),
                                  key: const Key('valve_popup_state'),
                                  style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w700),
                                ),
                                if (displayPos != null) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    '$displayPos%',
                                    key: const Key('valve_popup_pos'),
                                    style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 10),
                        Expanded(
                          child: _caps.canSetPosition
                              ? Row(
                                  children: [
                                    Expanded(
                                      child: ValueListenableBuilder<double?>(
                                        valueListenable: _previewPos,
                                        builder: (_, preview, __) {
                                          final double sliderVal =
                                              (preview ?? ((reportedPos ?? (stateLower == 'open' ? 100 : 0)) / 100.0))
                                                  .clamp(0.01, 1.0);
                                          return RepaintBoundary(
                                            child: VerticalDimmerSlider(
                                              key: const Key('valve_popup_position_slider'),
                                              value: sliderVal,
                                              isPowered: (reportedPos ?? 0) > 0 || preview != null,
                                              accentColor: color,
                                              onChanged: (v) {
                                                _resetInactivityTimer();
                                                _previewPos.value = v;
                                              },
                                              onChangeEnd: (v) {
                                                _resetInactivityTimer();
                                                final pct = v <= 0.015 ? 0 : (v * 100).round().clamp(1, 100);
                                                _previewPos.value = null;
                                                ctrl.onSetPosition?.call(pct);
                                              },
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: _buildActionButtons(
                                        ctrl: ctrl,
                                        stateLower: stateLower,
                                        color: color,
                                        isMoving: isMoving,
                                        requireHoldToOpen: requireHoldToOpen,
                                        spacing: 8,
                                      ),
                                    ),
                                  ],
                                )
                              : _buildActionButtons(
                                  ctrl: ctrl,
                                  stateLower: stateLower,
                                  color: color,
                                  isMoving: isMoving,
                                  requireHoldToOpen: requireHoldToOpen,
                                  spacing: 10,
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

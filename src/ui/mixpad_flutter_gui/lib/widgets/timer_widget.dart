import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'card_backdrop.dart';
import 'marquee_text.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'tile_slot_view.dart';
import 'timer_control.dart';
import 'card_frame.dart';
import 'medium_card.dart';
import 'small_card.dart';

IconMotion? timerIconMotion(String state) =>
    state.trim().toLowerCase() == 'active' ? IconMotion.pulse : null;

/// 1u/2u/3u card for Home Assistant `timer.*` entities.
///
/// Ticks a 1 Hz local countdown inside a [RepaintBoundary] only while `active`.
/// Tap opens [TimerControlPopup] (interactive or read-only details); long-press
/// toggles start/pause when controllable.
class TimerCard extends StatefulWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final TimerControls? controls;

  const TimerCard({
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
  State<TimerCard> createState() => _TimerCardState();
}

class _TimerCardState extends State<TimerCard> {
  Timer? _ticker;

  bool get _interactive =>
      !widget.isUnlisted &&
      widget.entity != null &&
      widget.controls != null &&
      widget.controls!.capabilities.hasAnyInteractive;

  void _syncTicker() {
    final active = !widget.isUnlisted && (widget.entity?.state.trim().toLowerCase() == 'active');
    if (active && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!active && _ticker != null) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant TimerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _ticker = null;
    super.dispose();
  }

  void _openPopup(BuildContext context) {
    final ent = widget.entity;
    if (widget.isUnlisted || ent == null) return;
    final title = widget.slot.title.trim().isNotEmpty
        ? widget.slot.title.trim()
        : (ent.name.trim().isNotEmpty ? ent.name.trim() : t('name.timer'));
    PopupNavigation.pushHaPopup(
      context,
      entityId: widget.slot.entityId,
      builder: (_) => TimerControlPopup(
        title: title,
        entity: ent,
        accentColor: widget.accentColor,
        hasCustomAccent: widget.hasCustomAccent,
        entityListenable: widget.entityListenable,
        controls: _interactive ? widget.controls : null,
      ),
    );
  }

  void _handleLongPress() {
    if (!_interactive || widget.entity == null) return;
    final state = widget.entity!.state.trim().toLowerCase();
    if (state == 'active') {
      widget.controls?.onPause?.call();
    } else {
      widget.controls?.onStart?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ent = widget.entity;
    final state = widget.isUnlisted ? 'unavailable' : (ent?.state.trim().toLowerCase() ?? 'unavailable');
    final stateKey = ent == null ? null : widget.slot.colors?.stateColorFor(state);
    final Color statusColor = widget.isUnlisted
        ? const Color(0xFF94A3B8)
        : (stateKey != null
            ? TileSlotPage.resolveAccentColor(stateKey, widget.accentColor)
            : (widget.hasCustomAccent ? widget.accentColor : timerStatusColor(state)));

    final String title = widget.slot.title.trim().isNotEmpty
        ? widget.slot.title.trim()
        : (ent != null && ent.name.trim().isNotEmpty
            ? ent.name.trim()
            : (widget.isUnlisted ? widget.slot.entityId : t('name.timer')));

    final IconData fallbackIcon = widget.isUnlisted ? Icons.lock_outline : timerStatusIcon(state);
    final String svgPath = widget.isUnlisted ? '' : (ent?.iconSvg ?? '');
    final bool isSmall = widget.slot.size == WidgetSize.small;

    Widget cardBody = Container(
      width: double.infinity,
      decoration: cardBackdrop(widget.hasCustomAccent || state == 'active' ? statusColor : null,
          strong: widget.hasCustomAccent),
      padding: cardPadding(widget.slot.size, const EdgeInsets.symmetric(horizontal: 12.0, vertical: 14.0)),
      child: withPopupCornerBadge(
        show: !widget.isUnlisted && ent != null,
        isSmall: isSmall,
        icon: _interactive ? Icons.tune : Icons.info_outline,
        badgeKey: const Key('timer_card_badge'),
        child: RepaintBoundary(
          child: Builder(
            builder: (context) {
              final prog = computeTimerProgress(widget.isUnlisted ? null : ent);
              final countdown = widget.isUnlisted
                  ? t('sensor.badge_not_in_allowlist')
                  : formatTimerCountdown(prog.remaining);
              final double fraction = prog.total.inSeconds > 0
                  ? (prog.remaining.inSeconds / prog.total.inSeconds).clamp(0.0, 1.0)
                  : 0.0;

              if (isSmall) {
                return SmallCardBody(
                  icon: (size) => StatusIconAnimator(
                    motion: timerIconMotion(state),
                    child: LightIcon(iconSvgPath: svgPath, color: statusColor, size: size, fallbackIcon: fallbackIcon),
                  ),
                  hasBadge: !widget.isUnlisted && ent != null,
                  title: title,
                  titleColor: Colors.white70,
                  value: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      countdown,
                      key: const Key('timer_card_countdown'),
                      maxLines: 1,
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  footer: !widget.isUnlisted && (state == 'active' || state == 'paused')
                      ? _TimerProgressBar(fraction: fraction, color: statusColor)
                      : null,
                );
              }

              if (widget.slot.size == WidgetSize.medium) {
                return MediumCardBody(
                  icon: (size) => StatusIconAnimator(
                    motion: timerIconMotion(state),
                    child: LightIcon(iconSvgPath: svgPath, color: statusColor, size: size, fallbackIcon: fallbackIcon),
                  ),
                  hasBadge: !widget.isUnlisted && ent != null,
                  title: title,
                  figure: widget.isUnlisted ? null : countdown,
                  figureKey: const Key('timer_card_countdown'),
                  figureColor: statusColor,
                  value: widget.isUnlisted
                      ? MediumCardValue(countdown, textKey: const Key('timer_card_countdown'), color: statusColor)
                      : MediumCardValue(timerStatusLabel(state), color: Colors.white70, underFigure: true),
                  footer: !widget.isUnlisted && (state == 'active' || state == 'paused')
                      ? _TimerProgressBar(fraction: fraction, color: statusColor)
                      : null,
                );
              }

              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  StatusIconAnimator(
                    motion: timerIconMotion(state),
                    child: LightIcon(
                      iconSvgPath: svgPath,
                      color: statusColor,
                      size: 64,
                      fallbackIcon: fallbackIcon,
                    ),
                  ),
                  SizedBox(height: 10),
                  MarqueeText(
                    text: title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  SizedBox(height: 6),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      countdown,
                      key: const Key('timer_card_countdown'),
                      maxLines: 1,
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 32,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    timerStatusLabel(state),
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (!widget.isUnlisted && (state == 'active' || state == 'paused')) ...[
                    SizedBox(height: 10),
                    _TimerProgressBar(fraction: fraction, color: statusColor),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );

    if (widget.isUnlisted || ent == null) return cardBody;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openPopup(context),
      onLongPress: _interactive ? _handleLongPress : null,
      child: cardBody,
    );
  }
}

class _TimerProgressBar extends StatelessWidget {
  final double fraction;
  final Color color;

  const _TimerProgressBar({required this.fraction, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 4,
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white12,
        borderRadius: BorderRadius.circular(2),
      ),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: fraction,
        child: Container(
          height: 4,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}

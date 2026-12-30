import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'marquee_text.dart';
import 'card_backdrop.dart';
import 'climate_control.dart';
import 'popup_swipe.dart';
import 'small_card.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

String climateActionLabel(String hvacAction, String hvacMode, [Map<String, String> labels = const {}]) {
  final act = hvacAction.trim().toLowerCase();
  // The action's word when the entity reports an action, else the word for its mode (its state).
  final word = act.isNotEmpty ? labels['hvac_action'] : labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = act.isNotEmpty
      ? haEnglishWord('climate.', '', 'hvac_action', act)
      : haEnglishWord('climate.', '', 'state', hvacMode.trim().toLowerCase());
  if (english != null) return english;
  if (act.isNotEmpty) {
    switch (act) {
      default:
        return act[0].toUpperCase() + act.substring(1);
    }
  }
  final mode = hvacMode.trim().toLowerCase();
  switch (mode) {
    default:
      return mode.isEmpty ? t('name.climate') : mode;
  }
}

Color climateStatusColor(String hvacAction, String hvacMode) {
  final act = hvacAction.trim().toLowerCase();
  final key = act.isNotEmpty ? act : hvacMode.trim().toLowerCase();
  switch (key) {
    case 'heating':
    case 'preheating':
    case 'heat':
      return const Color(0xFFFF9500);
    case 'cooling':
    case 'cool':
      return const Color(0xFF38BDF8);
    case 'drying':
    case 'dry':
      return const Color(0xFF2DD4BF);
    case 'fan':
    case 'fan_only':
      return const Color(0xFF22D3EE);
    case 'heat_cool':
    case 'auto':
      return const Color(0xFF34D399);
    case 'idle':
      return const Color(0xFF94A3B8);
    case 'off':
      return const Color(0xFF64748B);
    default:
      return const Color(0xFFFF9500);
  }
}

class _ClimateMetric {
  final IconData icon;
  final String label;
  final String value;
  const _ClimateMetric(this.icon, this.label, this.value);
}

/// Animated / crisp HVAC status icon for `climate.*` cards.
class ClimateStatusIcon extends StatefulWidget {
  final String hvacAction;
  final String hvacMode;
  final Color color;
  final double size;
  final bool animate;

  const ClimateStatusIcon({
    Key? key,
    required this.hvacAction,
    required this.hvacMode,
    required this.color,
    required this.size,
    this.animate = true,
  }) : super(key: key);

  @override
  State<ClimateStatusIcon> createState() => _ClimateStatusIconState();
}

class _ClimateStatusIconState extends State<ClimateStatusIcon> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool get _shouldAnimate {
    if (!widget.animate) return false;
    final act = widget.hvacAction.trim().toLowerCase();
    final key = act.isNotEmpty ? act : widget.hvacMode.trim().toLowerCase();
    return key == 'heating' ||
        key == 'preheating' ||
        key == 'cooling' ||
        key == 'fan' ||
        key == 'fan_only';
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    );
    if (_shouldAnimate) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant ClimateStatusIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shouldAnimate && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!_shouldAnimate && _controller.isAnimating) {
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
    final act = widget.hvacAction.trim().toLowerCase();
    final key = act.isNotEmpty ? act : widget.hvacMode.trim().toLowerCase();

    final IconData icon;
    if (key == 'heating' || key == 'preheating' || key == 'heat') {
      icon = Icons.local_fire_department;
    } else if (key == 'cooling' || key == 'cool') {
      icon = Icons.ac_unit;
    } else if (key == 'drying' || key == 'dry') {
      icon = Icons.water_drop_outlined;
    } else if (key == 'fan' || key == 'fan_only') {
      icon = Icons.air;
    } else if (key == 'off') {
      icon = Icons.power_settings_new;
    } else {
      icon = Icons.thermostat;
    }

    if (!_shouldAnimate) {
      return Icon(icon, color: widget.color, size: widget.size);
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final t = _controller.value;
          if (key == 'cooling') {
            return Transform.rotate(
              angle: t * 2 * math.pi,
              child: child,
            );
          }
          final pulse = 1.0 + 0.08 * math.sin(t * 2 * math.pi);
          return Transform.scale(scale: pulse, child: child);
        },
        child: Icon(icon, color: widget.color, size: widget.size),
      ),
    );
  }
}

/// 1u/2u/3u thermostat card for Home Assistant `climate.*` entities. A tap opens the popup: read-only, or with [controls]
/// (remote control allowed) the popup that sets the temperature, mode, fan, preset, swing and humidity. A tap never changes
/// anything itself: turning a heating off by brushing the glass is too easy.
class ClimateCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final ClimateControls? controls;

  const ClimateCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
  }) : super(key: key);

  static String formatTemp(dynamic raw) {
    if (raw is num) {
      if (raw == raw.roundToDouble()) return raw.round().toString();
      return raw.toStringAsFixed(1).replaceFirst(RegExp(r'\.?0+$'), '');
    }
    final parsed = double.tryParse(raw?.toString() ?? '');
    if (parsed == null) return '';
    if (parsed == parsed.roundToDouble()) return parsed.round().toString();
    return parsed.toStringAsFixed(1).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static String targetText(Map<String, dynamic> attrs, String unitSuffix) {
    final t = formatTemp(attrs['temperature']);
    if (t.isNotEmpty) return '$t$unitSuffix';
    final hi = formatTemp(attrs['target_temp_high']);
    final lo = formatTemp(attrs['target_temp_low']);
    if (lo.isNotEmpty && hi.isNotEmpty) return '$lo–$hi$unitSuffix';
    if (hi.isNotEmpty) return '$hi$unitSuffix';
    if (lo.isNotEmpty) return '$lo$unitSuffix';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final attrs = entity?.attributes ?? const <String, dynamic>{};
    final hvacMode = entity?.state ?? '';
    final hvacAction = (attrs['hvac_action'] ?? '').toString();
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : climateStatusColor(hvacAction, hvacMode));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.climate'));

    if (isUnlisted || entity == null) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.10) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(
            color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.72) : const Color(0xFF26262A),
          ),
        ),
        padding: slot.size == WidgetSize.small
            ? kSmallCardPadding
            : const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: slot.size == WidgetSize.small
            ? SmallCardNotice(
                icon: isUnlisted ? Icons.lock_outline : Icons.thermostat_outlined,
                color: statusColor,
                title: title,
                isUnlisted: isUnlisted,
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(isUnlisted ? Icons.lock_outline : Icons.thermostat_outlined, color: statusColor, size: 24),
                  const SizedBox(height: 4),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
                    style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
      );
    }

    final rawUnit = (attrs['temperature_unit'] ?? entity!.unit).toString().trim();
    final unitSuffix = rawUnit.isNotEmpty ? rawUnit : '°';
    final curTemp = formatTemp(attrs['current_temperature']);
    final curDisplay = curTemp.isNotEmpty ? '$curTemp$unitSuffix' : '--';
    final targetDisplay = targetText(attrs, unitSuffix);
    final statusLabel = climateActionLabel(hvacAction, hvacMode, wordsOf(entity));

    final metrics = <_ClimateMetric>[];
    if (targetDisplay.isNotEmpty) {
      metrics.add(_ClimateMetric(Icons.track_changes, t('climate.target'), targetDisplay));
    }
    final hum = formatTemp(attrs['current_humidity']);
    if (hum.isNotEmpty) {
      metrics.add(_ClimateMetric(Icons.water_drop_outlined, t('climate.humidity'), '$hum%'));
    }
    if (hvacMode.isNotEmpty) {
      metrics.add(_ClimateMetric(Icons.tune, t('climate.mode'), climateActionLabel('', hvacMode, wordsOf(entity))));
    }
    final preset = (attrs['preset_mode'] ?? '').toString().trim();
    if (preset.isNotEmpty && preset.toLowerCase() != 'none') {
      metrics.add(_ClimateMetric(Icons.auto_awesome, t('climate.preset'), preset));
    }
    final fan = (attrs['fan_mode'] ?? '').toString().trim();
    if (fan.isNotEmpty) {
      metrics.add(_ClimateMetric(Icons.air, t('climate.fan'), fan));
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('climate_card'),
        width: double.infinity,
        decoration: cardBackdrop(statusColor, strong: hasCustomAccent),
        padding: slot.size == WidgetSize.small ? kSmallCardPadding : const EdgeInsets.symmetric(horizontal: 10.0, vertical: 10.0),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          icon: _interactive ? Icons.tune : Icons.info_outline,
          badgeKey: _interactive ? const Key('climate_card_more_icon') : null,
          child: _buildBody(
            title: title,
            statusColor: statusColor,
            statusLabel: statusLabel,
            hvacAction: hvacAction,
            hvacMode: hvacMode,
            curDisplay: curDisplay,
            targetDisplay: targetDisplay,
            metrics: metrics,
          ),
        ),
      ),
    );
  }

  bool get _interactive => controls != null && controls!.capabilities.hasAnyInteractive;

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    final title = slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name;
    final ctrl = controls;
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => _interactive
            ? ClimateControlPopup(
                title: title,
                entity: ent,
                accentColor: accentColor,
                hasCustomAccent: hasCustomAccent,
                entityListenable: entityListenable,
                controls: ctrl!,
              )
            : ClimateDetailsPopup(
                title: title,
                entity: ent,
                accentColor: accentColor,
                hasCustomAccent: hasCustomAccent,
                entityListenable: entityListenable,
              ),
    );
  }

  Widget _buildBody({
    required String title,
    required Color statusColor,
    required String statusLabel,
    required String hvacAction,
    required String hvacMode,
    required String curDisplay,
    required String targetDisplay,
    required List<_ClimateMetric> metrics,
  }) {
    if (slot.size == WidgetSize.small) {
      final humMetric = metrics.where((m) => m.label == t('climate.humidity')).firstOrNull;
      return Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: kSmallCardBadgeRoom),
              child: Row(
                children: [
                  ClimateStatusIcon(
                    hvacAction: hvacAction,
                    hvacMode: hvacMode,
                    color: statusColor,
                    size: 30,
                    animate: true,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            curDisplay,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              height: 1.0,
                            ),
                          ),
                        ),
                        if (targetDisplay.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            '→ $targetDisplay',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: MarqueeText(
                  text: statusLabel,
                  style: TextStyle(color: statusColor, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              if (humMetric != null) ...[
                const SizedBox(width: 6),
                Icon(humMetric.icon, size: 12, color: Colors.white60),
                const SizedBox(width: 2),
                Text(
                  humMetric.value,
                  style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ],
            ],
          ),
        ],
      );
    }

    if (slot.size == WidgetSize.medium) {
      final shown = metrics.take(3).toList();
      return Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    ClimateStatusIcon(
                      hvacAction: hvacAction,
                      hvacMode: hvacMode,
                      color: statusColor,
                      size: 46,
                      animate: true,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Text(
                              curDisplay,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 30,
                                fontWeight: FontWeight.w700,
                                height: 1.05,
                              ),
                            ),
                          ),
                          if (targetDisplay.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              t('climate.target_value', {'value': targetDisplay}),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                MarqueeText(
                  text: '$title • $statusLabel',
                  style: TextStyle(color: statusColor, fontSize: 13, fontWeight: FontWeight.w600),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
          if (shown.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                for (int i = 0; i < shown.length; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(child: _buildMetricPill(shown[i], statusColor)),
                ],
              ],
            ),
          ],
        ],
      );
    }

    // 3u (large) hero card
    final shown = metrics.take(4).toList();
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ClimateStatusIcon(
                hvacAction: hvacAction,
                hvacMode: hvacMode,
                color: statusColor,
                size: 64,
                animate: true,
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  curDisplay,
                  style: const TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.w700, height: 1.05),
                ),
              ),
              const SizedBox(height: 2),
              MarqueeText(
                text: statusLabel,
                textAlign: TextAlign.center,
                maxShrinkFactor: 0.8,
                style: TextStyle(color: statusColor, fontSize: 15, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
        if (shown.isNotEmpty) ...[
          const SizedBox(height: 8),
          _buildGrid(shown, statusColor),
        ],
      ],
    );
  }

  Widget _buildGrid(List<_ClimateMetric> shown, Color statusColor) {
    if (shown.length <= 2) {
      return Row(
        children: [
          for (int i = 0; i < shown.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(child: _buildMetricPill(shown[i], statusColor)),
          ],
        ],
      );
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: _buildMetricPill(shown[0], statusColor)),
            const SizedBox(width: 6),
            Expanded(child: _buildMetricPill(shown[1], statusColor)),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: _buildMetricPill(shown[2], statusColor)),
            if (shown.length > 3) ...[
              const SizedBox(width: 6),
              Expanded(child: _buildMetricPill(shown[3], statusColor)),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildMetricPill(_ClimateMetric m, Color statusColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(m.icon, size: 14, color: statusColor),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              m.value,
              maxLines: 1,
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-screen read-only climate details popup opened by tapping any climate card.
class ClimateDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const ClimateDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<ClimateDetailsPopup> createState() => _ClimateDetailsPopupState();
}

class _ClimateDetailsPopupState extends State<ClimateDetailsPopup> {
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

  /// One detail of the read-only popup: an icon over its value, filling its cell of the grid.
  Widget _detailPill(_ClimateMetric d, Color statusColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(d.icon, size: 14, color: statusColor),
              const SizedBox(height: 2),
              Text(
                d.value,
                maxLines: 1,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.entityListenable;
    if (listenable == null) {
      return _buildWithEntity(widget.entity);
    }
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (context, map, _) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }

  Widget _buildWithEntity(HaEntityState currentEntity) {
    final attrs = currentEntity.attributes;
    final hvacMode = currentEntity.state;
    final hvacAction = (attrs['hvac_action'] ?? '').toString();
    final statusColor =
        widget.hasCustomAccent ? widget.accentColor : climateStatusColor(hvacAction, hvacMode);
    final rawUnit = (attrs['temperature_unit'] ?? currentEntity.unit).toString().trim();
    final unitSuffix = rawUnit.isNotEmpty ? rawUnit : '°';
    final curTemp = ClimateCard.formatTemp(attrs['current_temperature']);
    final curDisplay = curTemp.isNotEmpty ? '$curTemp$unitSuffix' : '--';
    final targetDisplay = ClimateCard.targetText(attrs, unitSuffix);

    final details = <_ClimateMetric>[];
    if (targetDisplay.isNotEmpty) {
      details.add(_ClimateMetric(Icons.track_changes, t('climate.target'), targetDisplay));
    }
    final hum = ClimateCard.formatTemp(attrs['current_humidity']);
    if (hum.isNotEmpty) {
      details.add(_ClimateMetric(Icons.water_drop_outlined, t('climate.humidity'), '$hum%'));
    }
    if (hvacMode.isNotEmpty) {
      details.add(_ClimateMetric(Icons.tune, t('climate.mode'), climateActionLabel('', hvacMode, currentEntity.labels)));
    }
    final preset = (attrs['preset_mode'] ?? '').toString().trim();
    if (preset.isNotEmpty && preset.toLowerCase() != 'none') {
      details.add(_ClimateMetric(Icons.auto_awesome, t('climate.preset'), preset));
    }
    final fan = (attrs['fan_mode'] ?? '').toString().trim();
    if (fan.isNotEmpty) {
      details.add(_ClimateMetric(Icons.air, t('climate.fan'), fan));
    }
    final swing = (attrs['swing_mode'] ?? '').toString().trim();
    if (swing.isNotEmpty) {
      details.add(_ClimateMetric(Icons.swap_vert, t('climate.swing'), swing));
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('climate_details_popup'),
        onClose: _close,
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
                  const SizedBox(height: 6),
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            statusColor.withValues(alpha: 0.18),
                            const Color(0xFF141418),
                          ],
                        ),
                        borderRadius: BorderRadius.circular(14.0),
                        border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                      ),
                      padding: const EdgeInsets.all(10),
                      // The header gives way to the details: the card is only about 215 px tall and the details sit two to a
                      // row, three rows at most, so neither can push the other off the bottom.
                      child: Column(
                        children: [
                          Expanded(
                            flex: 10,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ClimateStatusIcon(
                                    hvacAction: hvacAction,
                                    hvacMode: hvacMode,
                                    color: statusColor,
                                    size: 56,
                                    animate: true,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    curDisplay,
                                    key: const Key('climate_popup_current'),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 34,
                                      fontWeight: FontWeight.w700,
                                      height: 1.05,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  MarqueeText(
                                    text: climateActionLabel(hvacAction, hvacMode, currentEntity.labels),
                                    textAlign: TextAlign.center,
                                    maxShrinkFactor: 0.8,
                                    style: TextStyle(color: statusColor, fontSize: 15, fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (details.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Expanded(
                              flex: details.length > 4 ? 11 : 8,
                              child: Column(
                                key: const Key('climate_popup_details'),
                                children: [
                                  for (var r = 0; r < (math.min(details.length, 6) + 1) ~/ 2; r++) ...[
                                    if (r > 0) const SizedBox(height: 6),
                                    Expanded(
                                      child: Row(
                                        children: [
                                          Expanded(child: _detailPill(details[r * 2], statusColor)),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: r * 2 + 1 < math.min(details.length, 6)
                                                ? _detailPill(details[r * 2 + 1], statusColor)
                                                : const SizedBox.shrink(),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ],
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

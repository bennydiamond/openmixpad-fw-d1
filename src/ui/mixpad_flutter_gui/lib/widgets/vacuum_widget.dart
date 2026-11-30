import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import 'vacuum_control.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String vacuumStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('vacuum.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (state.trim().toLowerCase()) {
    default:
      return rawStateWord(state);
  }
}

Color vacuumStatusColor(String state) {
  switch (state.trim().toLowerCase()) {
    case 'cleaning':
      return const Color(0xFF34D399);
    case 'paused':
      return const Color(0xFFFF9500);
    case 'returning':
      return const Color(0xFF38BDF8);
    case 'error':
      return const Color(0xFFFB7185);
    case 'docked':
      return const Color(0xFF94A3B8);
    default:
      return const Color(0xFF64748B);
  }
}

IconData vacuumStatusIcon(String state) {
  switch (state.trim().toLowerCase()) {
    case 'cleaning':
      return Icons.cleaning_services;
    case 'docked':
      return Icons.dock;
    case 'paused':
      return Icons.pause_circle_outline;
    case 'returning':
      return Icons.home;
    case 'error':
      return Icons.error_outline;
    default:
      return Icons.smart_toy_outlined;
  }
}

/// Integration-specific attributes worth showing in the popup, as `attribute key -> label`.
/// Home Assistant's own vacuum entity sends none of these; only some integrations add them.
const Map<String, String> vacuumExtraAttributeLabels = {
  'cleaned_area': 'vacuum.cleaned_area',
  'cleaning_time': 'vacuum.cleaning_time',
  'current_room': 'vacuum.current_room',
  'filter_left': 'vacuum.filter_left',
};

/// The known extra attributes present in [attrs] as (label, value) pairs, in the order above.
/// Missing, empty and non-scalar values are skipped. No unit is added: HA does not send one.
List<MapEntry<String, String>> vacuumExtraAttributes(Map<String, dynamic> attrs) {
  final out = <MapEntry<String, String>>[];
  vacuumExtraAttributeLabels.forEach((key, label) {
    final v = attrs[key];
    String text;
    if (v is num) {
      text = v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    } else if (v is String) {
      text = v.trim();
    } else {
      return;
    }
    if (text.isNotEmpty) out.add(MapEntry(t(label), text));
  });
  return out;
}

/// 1u/2u/3u card for Home Assistant `vacuum.*` entities. A tap opens the popup: read-only, or with [controls] (remote
/// control allowed) the popup that starts, pauses and docks it. A tap never starts it: a vacuum that sets off when the
/// glass is brushed is a nuisance.
class VacuumCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final VacuumControls? controls;

  const VacuumCard({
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
    final rawState = entity?.state ?? '';
    final isAlert = isUnlisted || rawState.trim().toLowerCase() == 'error';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : vacuumStatusColor(rawState));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.vacuum'));

    final Color bgColor = isAlert ? statusColor.withValues(alpha: 0.14) : const Color(0xFF161616);
    final Color borderColor = isAlert ? statusColor.withValues(alpha: 0.72) : const Color(0xFF26262A);

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('vacuum_card'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(color: borderColor),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.smart_toy_outlined, color: statusColor, size: 24),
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

    final attrs = entity!.attributes;
    final fan = (attrs['fan_speed'] ?? '').toString().trim();
    final statusLabel = vacuumStatusLabel(rawState, wordsOf(entity));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('vacuum_card'),
        width: double.infinity,
        decoration: cardBackdrop(isAlert ? statusColor : null, strong: isAlert),
        padding: EdgeInsets.symmetric(
          horizontal: 10.0,
          vertical: slot.size == WidgetSize.small ? 6.0 : 10.0,
        ),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          icon: _interactive ? Icons.tune : Icons.info_outline,
          badgeKey: _interactive ? const Key('vacuum_card_more_icon') : null,
          child: _buildBody(
            title: title,
            icon: vacuumStatusIcon(rawState),
            iconSvg: entity!.iconSvg,
            statusColor: statusColor,
            statusLabel: statusLabel,
            fan: fan,
          ),
        ),
      ),
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    final title = slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name;
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, __, ___) => _interactive
            ? VacuumControlPopup(
                title: title,
                entity: ent,
                accentColor: accentColor,
                hasCustomAccent: hasCustomAccent,
                entityListenable: entityListenable,
                controls: controls!,
              )
            : VacuumDetailsPopup(
                title: title,
                entity: ent,
                accentColor: accentColor,
                hasCustomAccent: hasCustomAccent,
                entityListenable: entityListenable,
              ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Widget _buildBody({
    required String title,
    required IconData icon,
    required String iconSvg,
    required Color statusColor,
    required String statusLabel,
    required String fan,
  }) {
    if (slot.size == WidgetSize.small) {
      return Row(
        children: [
          LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: statusColor, size: 26),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                MarqueeText(
                  text: statusLabel,
                  style: TextStyle(color: statusColor, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final double iconSize = slot.size == WidgetSize.large ? 64 : 46;
    final double valueFont = slot.size == WidgetSize.large ? 22 : 18;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: statusColor, size: iconSize),
        const SizedBox(height: 6),
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        MarqueeText(
          text: statusLabel,
          textAlign: TextAlign.center,
          style: TextStyle(color: statusColor, fontSize: valueFont, fontWeight: FontWeight.w700),
        ),
        if (fan.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            t('vacuum.fan_value', {'fan': fan}),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w500),
          ),
        ],
      ],
    );
  }
}

/// Read-only detail popup for a vacuum. Closes on swipe up, the close button, or 12 s of inactivity.
class VacuumDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const VacuumDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<VacuumDetailsPopup> createState() => _VacuumDetailsPopupState();
}

class _VacuumDetailsPopupState extends State<VacuumDetailsPopup> {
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
    if (listenable == null) {
      return _buildWithEntity(widget.entity);
    }
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (context, map, _) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final attrs = ent.attributes;
    final rawState = ent.state;
    final statusColor = widget.hasCustomAccent ? widget.accentColor : vacuumStatusColor(rawState);
    final fan = (attrs['fan_speed'] ?? '').toString().trim();
    final fanList = attrs['fan_speed_list'] is List
        ? (attrs['fan_speed_list'] as List).map((e) => e.toString()).toList()
        : <String>[];
    final stateLabel = vacuumStatusLabel(rawState, ent.labels);
    final details = vacuumExtraAttributes(attrs);
    final extras = <String>[];
    for (final key in ['status', 'error']) {
      final v = (attrs[key] ?? '').toString().trim();
      if (v.isNotEmpty && v.toLowerCase() != rawState.trim().toLowerCase() && !extras.contains(v)) {
        extras.add(v);
      }
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('vacuum_details_popup'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) < -250) _close();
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
                          key: const Key('vacuum_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.vacuum'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('vacuum_popup_close'),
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
                          colors: [statusColor.withValues(alpha: 0.18), const Color(0xFF141418)],
                        ),
                        borderRadius: BorderRadius.circular(14.0),
                        border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                      ),
                      padding: const EdgeInsets.all(10),
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            LightIcon(
                              iconSvgPath: ent.iconSvg,
                              fallbackIcon: vacuumStatusIcon(rawState),
                              color: statusColor,
                              size: 56,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              stateLabel,
                              style: TextStyle(color: statusColor, fontSize: 20, fontWeight: FontWeight.w700),
                            ),
                            for (final e in extras) ...[
                              const SizedBox(height: 2),
                              MarqueeText(
                                text: e,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white70, fontSize: 12),
                              ),
                            ],
                            if (details.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              for (final d in details)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Row(
                                    children: [
                                      // What does not fit scrolls, so a long label or value can always be read in full.
                                      Flexible(
                                        flex: 3,
                                        child: MarqueeText(
                                          text: d.key,
                                          style: const TextStyle(color: Colors.white70, fontSize: 12),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        flex: 2,
                                        child: MarqueeText(
                                          key: Key('vacuum_popup_${d.key.toLowerCase().replaceAll(' ', '_')}'),
                                          text: d.value,
                                          textAlign: TextAlign.right,
                                          style: const TextStyle(
                                              color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                            if (fan.isNotEmpty || fanList.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  const Icon(Icons.air, color: Colors.white70, size: 16),
                                  const SizedBox(width: 4),
                                  Text(t('vacuum.fan_speed'), style: TextStyle(color: Colors.white70, fontSize: 12)),
                                  const Spacer(),
                                  if (fan.isNotEmpty)
                                    Text(
                                      fan,
                                      key: const Key('vacuum_popup_fan'),
                                      style: const TextStyle(
                                          color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                                    ),
                                ],
                              ),
                              if (fanList.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    for (final s in fanList)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: s == fan
                                              ? statusColor.withValues(alpha: 0.28)
                                              : Colors.white.withValues(alpha: 0.06),
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(
                                            color: s == fan ? statusColor : Colors.transparent,
                                          ),
                                        ),
                                        child: Text(
                                          s,
                                          style: TextStyle(
                                            color: s == fan ? Colors.white : Colors.white60,
                                            fontSize: 11,
                                            fontWeight: s == fan ? FontWeight.w700 : FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ],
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

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'tile_slot_view.dart' show TileSlotPage;

/// The colour the widget's colour rule gives [state] (the PM2.5 reading, which is an air quality entity's state), or null
/// when it has no rule or the state is not a number.
Color? _ruleColor(SlotColors? colors, HaEntityState? entity) {
  final key = entity == null ? null : colors?.bandColorFor(entity);
  return key == null ? null : TileSlotPage.resolveAccentColor(key, _kNeutral);
}

const Color _kNeutral = Color(0xFF38BDF8);
const Color _kOther = Color(0xFF94A3B8);

/// The readings an `air_quality` entity can carry, in the order they are listed, with the short name shown for each.
/// The attribute names are Home Assistant's own.
const List<(String key, String label)> airQualityReadings = [
  ('air_quality_index', 'AQI'),
  ('particulate_matter_2_5', 'PM2.5'),
  ('particulate_matter_10', 'PM10'),
  ('particulate_matter_0_1', 'PM0.1'),
  ('carbon_dioxide', 'CO2'),
  ('carbon_monoxide', 'CO'),
  ('ozone', 'O3'),
  ('nitrogen_dioxide', 'NO2'),
  ('nitrogen_monoxide', 'NO'),
  ('nitrogen_oxide', 'N2O'),
  ('sulphur_dioxide', 'SO2'),
];

/// The particle readings are the ones the entity's one unit (`unit_of_measurement`, usually µg/m³) describes.
const Set<String> _particleKeys = {'particulate_matter_2_5', 'particulate_matter_10', 'particulate_matter_0_1'};

/// The readings the card can lead with, in order: PM2.5 (what Home Assistant makes the state), then the index.
const List<(String key, String label)> _headlineReadings = [
  ('particulate_matter_2_5', 'PM2.5'),
  ('air_quality_index', 'AQI'),
];

/// 14 -> "14", 14.0 -> "14", 14.25 -> "14.25"; null for anything that is not a number.
String? airNumberText(Object? raw) {
  final n = raw is num ? raw : num.tryParse((raw ?? '').toString().trim());
  if (n == null) return null;
  return n == n.roundToDouble() ? n.round().toString() : n.toString();
}

/// What the card leads with: the entity's state when it is a number (Home Assistant makes it the PM2.5 reading), else
/// the air quality index, else PM2.5. [key] is the reading it is, [label] its short name, [value] the number as text; [status] is `Offline` or `No value` when there is
/// nothing to show.
({String key, String label, String value, String status}) airHeadline(String state, Map<String, dynamic> attrs) {
  final s = state.trim().toLowerCase();
  if (s == 'unavailable') return (key: '', label: '', value: '', status: 'Offline');
  // Home Assistant defines the state of an air quality entity as its PM2.5 reading.
  final fromState = airNumberText(state);
  if (fromState != null) return (key: 'particulate_matter_2_5', label: 'PM2.5', value: fromState, status: '');
  for (final (key, label) in _headlineReadings) {
    final v = airNumberText(attrs[key]);
    if (v != null) return (key: key, label: label, value: v, status: '');
  }
  return (key: '', label: '', value: '', status: s.isEmpty || s == 'unknown' ? 'No value' : state.trim());
}

/// The other readings the entity reports, as `(label, text)` in the usual order, leaving out the headline's own. The
/// particle readings carry the entity's unit.
List<(String label, String text)> airOtherReadings(Map<String, dynamic> attrs, String unit, String headlineKey) {
  final out = <(String, String)>[];
  for (final (key, label) in airQualityReadings) {
    if (key == headlineKey) continue;
    final v = airNumberText(attrs[key]);
    if (v == null) continue;
    out.add((label, _particleKeys.contains(key) && unit.isNotEmpty ? '$v $unit' : v));
  }
  return out;
}

/// The colour of a PM2.5 reading in µg/m³ by the US EPA bands (good green, moderate yellow, unhealthy for sensitive
/// groups orange, unhealthy red, very unhealthy purple, hazardous maroon). Any other reading, or another unit, is blue.
Color airColor(String key, String value, String unit) {
  final v = double.tryParse(value);
  if (v == null) return _kOther;
  if (key != 'particulate_matter_2_5' || !unit.contains('g/m')) return _kNeutral;
  if (v <= 9.0) return const Color(0xFF34D399);
  if (v <= 35.4) return const Color(0xFFFACC15);
  if (v <= 55.4) return const Color(0xFFFF9500);
  if (v <= 125.4) return const Color(0xFFFB7185);
  if (v <= 225.4) return const Color(0xFFA78BFA);
  return const Color(0xFFBE123C);
}

/// True when a graded PM2.5 reading is above the good band (more than 9 µg/m³): the card then tints its outline and
/// backdrop in the band's colour, as the Sensor card does for an alert. A good reading, or one that is not graded
/// (an index, another unit), keeps the plain card.
bool airIsDegraded(String key, String value, String unit) {
  final v = double.tryParse(value);
  return v != null && key == 'particulate_matter_2_5' && unit.contains('g/m') && v > 9.0;
}

/// Read-only 1u/2u/3u card for Home Assistant `air_quality.*` entities: the main reading (PM2.5, or the air quality
/// index) and, on the larger cards, the other readings the sensor reports.
class AirQualityCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const AirQualityCard({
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
    final state = entity?.state ?? '';
    final attrs = entity?.attributes ?? const <String, dynamic>{};
    final unit = entity?.unit ?? '';
    final head = airHeadline(state, attrs);
    // A colour rule replaces the EPA bands and the accent; it tints the card only when asked to.
    final rule = isUnlisted ? null : _ruleColor(slot.colors, entity);
    final tintOn = hasCustomAccent || (rule != null && slot.colors!.tint);
    final color = isUnlisted
        ? const Color(0xFFFB7185)
        : (rule ?? (hasCustomAccent ? accentColor : (head.status.isNotEmpty ? _kOther : airColor(head.key, head.value, unit))));
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : 'Air quality');

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('air_quality_card'),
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
            Icon(Icons.air, color: color, size: 24),
            const SizedBox(height: 4),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              isUnlisted ? 'Not in HA allowlist' : 'Waiting for HA...',
              style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    // The outline and backdrop take the colour when the air is worse than good (or a custom accent is set).
    final tinted = tintOn || (rule == null && head.status.isEmpty && airIsDegraded(head.key, head.value, unit));
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('air_quality_card'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: tinted ? color.withValues(alpha: tintOn ? 0.14 : 0.10) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(
            color: tinted ? color.withValues(alpha: tintOn ? 0.75 : 0.55) : const Color(0xFF26262A),
            width: tintOn ? 1.5 : 1.0,
          ),
        ),
        padding: slot.size == WidgetSize.small
            ? const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0)
            : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
        child: _buildBody(name: name, attrs: attrs, unit: unit, head: head, color: color),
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
        pageBuilder: (_, __, ___) => AirQualityDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          colors: slot.colors,
          entityListenable: entityListenable,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Widget _buildBody({
    required String name,
    required Map<String, dynamic> attrs,
    required String unit,
    required ({String key, String label, String value, String status}) head,
    required Color color,
  }) {
    final icon = LightIcon(
      key: const Key('air_quality_icon'),
      iconSvgPath: entity!.iconSvg,
      color: color,
      size: slot.size == WidgetSize.large ? 64 : (slot.size == WidgetSize.medium ? 44 : 26),
      fallbackIcon: Icons.air,
    );
    // What the number is: its name and the unit, e.g. `PM2.5 µg/m³`.
    final what = [head.label, if (head.value.isNotEmpty) unit].where((s) => s.isNotEmpty).join(' ');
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
                // The number first (its own piece, so it is always whole), then what it is.
                Row(
                  children: [
                    if (head.value.isNotEmpty) ...[
                      Text(
                        head.value,
                        key: const Key('air_quality_card_value'),
                        maxLines: 1,
                        style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: MarqueeText(
                        key: const Key('air_quality_card_line'),
                        text: head.status.isNotEmpty ? head.status : what,
                        style: TextStyle(
                          color: head.status.isNotEmpty ? color : Colors.white70,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    }

    final large = slot.size == WidgetSize.large;
    final others = airOtherReadings(attrs, unit, head.key).take(large ? 5 : 2).toList();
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
                  head.status.isNotEmpty ? head.status : head.value,
                  key: const Key('air_quality_headline'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: large ? 30 : 24, fontWeight: FontWeight.w700),
                ),
                // The number first, then what it is (`PM2.5 µg/m³`), the same order as the 1u card.
                if (what.isNotEmpty && head.status.isEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    what,
                    key: const Key('air_quality_what'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white70, fontSize: large ? 14 : 12, fontWeight: FontWeight.w600),
                  ),
                ],
                if (others.isNotEmpty && head.status.isEmpty) ...[
                  SizedBox(height: large ? 8 : 4),
                  for (var i = 0; i < others.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        key: Key('air_quality_reading_$i'),
                        children: [
                          Text(
                            others[i].$1,
                            maxLines: 1,
                            style: TextStyle(color: Colors.white70, fontSize: large ? 13 : 11, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(width: 6),
                          // The value gets the rest of the line, and scales down only if it is longer than that.
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Text(
                                others[i].$2,
                                maxLines: 1,
                                style: TextStyle(color: Colors.white, fontSize: large ? 13 : 11, fontWeight: FontWeight.w700),
                              ),
                            ),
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
    );
  }
}

/// Read-only popup for an air quality sensor: the main reading with its name, and every other reading the sensor
/// reports in two columns (a PM2.5 value is coloured by the same bands as the card). One page, no scrolling: it scales
/// down to fit. Swipe up, the close button, or 12 s without a touch closes it.
class AirQualityDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final SlotColors? colors;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const AirQualityDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.colors,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<AirQualityDetailsPopup> createState() => _AirQualityDetailsPopupState();
}

class _AirQualityDetailsPopupState extends State<AirQualityDetailsPopup> {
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

  Widget _cell(int i, String label, String text, Color valueColor) {
    return Column(
      key: Key('air_quality_popup_reading_$i'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, maxLines: 1, style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w600)),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(text, maxLines: 1, style: TextStyle(color: valueColor, fontSize: 15, fontWeight: FontWeight.w700)),
        ),
      ],
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final attrs = ent.attributes;
    final unit = ent.unit;
    final head = airHeadline(ent.state, attrs);
    final color = _ruleColor(widget.colors, ent) ??
        (widget.hasCustomAccent
            ? widget.accentColor
            : (head.status.isNotEmpty ? _kOther : airColor(head.key, head.value, unit)));
    final what = [head.label, if (head.value.isNotEmpty) unit].where((s) => s.isNotEmpty).join(' ');
    // Every other reading, with the PM2.5 one coloured by its band.
    final cells = <(String, String, Color)>[];
    for (final (key, label) in airQualityReadings) {
      if (key == head.key) continue;
      final v = airNumberText(attrs[key]);
      if (v == null) continue;
      final text = _particleKeys.contains(key) && unit.isNotEmpty ? '$v $unit' : v;
      cells.add((label, text, key == 'particulate_matter_2_5' ? airColor(key, v, unit) : Colors.white));
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('air_quality_details_popup'),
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
                          key: const Key('air_quality_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : 'Air quality',
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('air_quality_popup_close'),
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
                      // Up to ten readings in two columns; the safety net scales it to the page whatever it reports.
                      child: LayoutBuilder(
                        builder: (context, box) => FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topCenter,
                          child: SizedBox(
                            width: box.maxWidth,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    LightIcon(
                                      key: const Key('air_quality_popup_icon'),
                                      iconSvgPath: ent.iconSvg,
                                      color: color,
                                      size: 38,
                                      fallbackIcon: Icons.air,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          if (what.isNotEmpty && head.status.isEmpty)
                                            Text(
                                              what,
                                              key: const Key('air_quality_popup_what'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                                            ),
                                          Text(
                                            head.status.isNotEmpty ? head.status : head.value,
                                            key: const Key('air_quality_popup_headline'),
                                            maxLines: 1,
                                            style: TextStyle(color: color, fontSize: 30, fontWeight: FontWeight.w700),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                if (cells.isNotEmpty && head.status.isEmpty) ...[
                                  const SizedBox(height: 12),
                                  for (var r = 0; r < cells.length; r += 2)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Expanded(child: _cell(r, cells[r].$1, cells[r].$2, cells[r].$3)),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: r + 1 < cells.length
                                                ? _cell(r + 1, cells[r + 1].$1, cells[r + 1].$2, cells[r + 1].$3)
                                                : const SizedBox.shrink(),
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

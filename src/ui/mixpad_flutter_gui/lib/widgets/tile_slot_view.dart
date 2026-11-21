import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'weather_widget.dart';
import 'climate_widget.dart';
import 'lock_widget.dart';
import 'cover_widget.dart';
import 'alarm_widget.dart';
import 'vacuum_widget.dart';
import 'lawn_mower_widget.dart';
import 'person_widget.dart';
import 'media_player_widget.dart';
import 'calendar_widget.dart';
import 'todo_widget.dart';
import 'fan_widget.dart';
import 'humidifier_widget.dart';
import 'water_heater_widget.dart';

class TileSlotPage extends StatelessWidget {
  final PageConfig pageConfig;
  final Widget Function(SlotConfig slot)? mainSwitchBuilder;
  final Map<String, HaEntityState> haEntities;
  final bool haConnected;
  final ValueListenable<Map<String, HaEntityState>>? haEntitiesListenable;

  const TileSlotPage({
    Key? key,
    required this.pageConfig,
    this.mainSwitchBuilder,
    this.haEntities = const {},
    this.haConnected = false,
    this.haEntitiesListenable,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final title = pageConfig.title.trim();
    return Container(
      width: 170,
      height: 320,
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 6.0),
      child: Column(
        children: [
          if (title.isNotEmpty) ...[
            // Header / Page Title
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
              ),
            ),
            const SizedBox(height: 6),
          ],
          // Widgets stacked vertically using their 1..3 unit flex weights
          Expanded(child: _buildSlots()),
        ],
      ),
    );
  }

  Widget _buildSlots() {
    if (pageConfig.layout == SlotLayout.testSlider) {
      return const SizedBox.shrink();
    }
    if (pageConfig.slots.isEmpty) {
      return const Center(
        child: Text(
          'Empty Page\nAdd widgets in Web UI',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.white38, fontSize: 12),
        ),
      );
    }

    // Use 2x flex per unit (total 6) so odd remainders (e.g. 1u) split cleanly for center.
    const int totalUnits = 3;
    int usedUnits = 0;
    final items = <({SlotConfig slot, int weight})>[];

    for (final slot in pageConfig.slots) {
      if (usedUnits >= totalUnits) break;
      final w = slot.weight.clamp(1, totalUnits - usedUnits);
      usedUnits += w;
      items.add((slot: slot, weight: w));
    }

    final int remaining = totalUnits - usedUnits;
    final children = <Widget>[];

    Widget buildWidget(SlotConfig slot) {
      if (slot.widgetType == 'main_switch' && mainSwitchBuilder != null) {
        return mainSwitchBuilder!(slot);
      }
      return _buildCard(slot);
    }

    if (remaining > 0 && pageConfig.justify == PageJustify.split && items.length == 2) {
      children.add(Expanded(flex: items[0].weight * 2, child: buildWidget(items[0].slot)));
      children.add(Spacer(flex: remaining * 2));
      children.add(Expanded(flex: items[1].weight * 2, child: buildWidget(items[1].slot)));
      return Column(children: children);
    }

    final bool centerFallback = pageConfig.justify == PageJustify.center ||
        (pageConfig.justify == PageJustify.split && items.length != 2);

    if (remaining > 0 && pageConfig.justify == PageJustify.bottom) {
      children.add(Spacer(flex: remaining * 2));
    } else if (remaining > 0 && centerFallback) {
      children.add(Spacer(flex: remaining));
    }

    for (var i = 0; i < items.length; i++) {
      if (i > 0) children.add(const SizedBox(height: 6));
      children.add(Expanded(flex: items[i].weight * 2, child: buildWidget(items[i].slot)));
    }

    if (remaining > 0 && pageConfig.justify == PageJustify.top) {
      children.add(Spacer(flex: remaining * 2));
    } else if (remaining > 0 && centerFallback) {
      children.add(Spacer(flex: remaining));
    }

    return Column(children: children);
  }

  Widget _buildCard(SlotConfig slot) {
    final bool isControl = slot.isControl;
    final HaEntityState? entity = slot.entityId.isNotEmpty ? haEntities[slot.entityId] : null;
    final bool isUnlisted = slot.entityId.isNotEmpty && entity == null && haConnected;
    final bool hasCustomAccent = slot.accent.trim().isNotEmpty && slot.accent.trim().toLowerCase() != 'default';
    final Color defaultAccent = isUnlisted
        ? const Color(0xFFFB7185)
        : (isControl ? const Color(0xFFFF9500) : _semanticSensorColor(entity));
    final Color accentColor = resolveAccentColor(slot.accent, defaultAccent);

    if (slot.isWeather) {
      return WeatherCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isClimate) {
      return ClimateCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isLock) {
      return LockCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
      );
    }

    if (slot.isAlarm) {
      return AlarmCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
      );
    }

    if (slot.isVacuum) {
      return VacuumCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isLawnMower) {
      return LawnMowerCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isPerson) {
      return PersonCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isMediaPlayer) {
      return MediaPlayerCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isCalendar) {
      return CalendarCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isTodo) {
      return TodoCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isFan) {
      return FanCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isHumidifier) {
      return HumidifierCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isWaterHeater) {
      return WaterHeaterCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: haEntitiesListenable,
      );
    }

    if (slot.isCover) {
      return CoverCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
      );
    }

    if (!isControl) {
      return _buildSensorCard(slot, entity, accentColor, hasCustomAccent, isUnlisted: isUnlisted);
    }

    final IconData icon = isUnlisted ? Icons.lock_outline : Icons.toggle_on_outlined;
    final String badge = isUnlisted ? 'NOT IN ALLOWLIST' : 'CONTROL';
    final double iconSize = slot.size == WidgetSize.large ? 32 : (slot.size == WidgetSize.medium ? 26 : 20);
    final String title = slot.title.trim();

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: hasCustomAccent ? accentColor.withValues(alpha: 0.12) : const Color(0xFF161616),
        borderRadius: BorderRadius.circular(14.0),
        border: Border.all(
          color: hasCustomAccent ? accentColor.withValues(alpha: 0.72) : const Color(0xFF3A2C14),
          width: hasCustomAccent ? 1.5 : 1.0,
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: accentColor, size: iconSize),
          if (title.isNotEmpty) ...[
            const SizedBox(height: 3),
            MarqueeText(
              text: title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          const SizedBox(height: 2),
          Text(
            badge,
            style: TextStyle(
              color: accentColor.withValues(alpha: 0.8),
              fontSize: 9,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSensorCard(
    SlotConfig slot,
    HaEntityState? entity,
    Color accentColor,
    bool hasCustomAccent, {
    bool isUnlisted = false,
  }) {
    final String title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.trim().isNotEmpty == true
            ? entity!.name.trim()
            : (isUnlisted ? slot.entityId : 'Sensor'));
    final IconData fallbackIcon = isUnlisted ? Icons.lock_outline : _fallbackSensorIcon(entity, slot.icon);
    final String svgPath = isUnlisted ? '' : (entity?.iconSvg ?? '');

    final _SensorPresentation pres = _presentSensor(entity, isUnlisted: isUnlisted, size: slot.size);
    final Color bgColor = hasCustomAccent
        ? accentColor.withValues(alpha: 0.14)
        : ((pres.isActiveAlert || isUnlisted) ? accentColor.withValues(alpha: 0.10) : const Color(0xFF161616));
    final Color borderColor = hasCustomAccent
        ? accentColor.withValues(alpha: 0.75)
        : ((pres.isActiveAlert || isUnlisted) ? accentColor.withValues(alpha: 0.55) : const Color(0xFF262626));
    final double borderWidth = hasCustomAccent ? 1.5 : 1.0;

    if (slot.size == WidgetSize.small) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(color: borderColor, width: borderWidth),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                LightIcon(
                  iconSvgPath: svgPath,
                  color: accentColor,
                  size: 16,
                  fallbackIcon: fallbackIcon,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: MarqueeText(
                    text: title,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            MarqueeText(
              text: pres.unit.isNotEmpty ? '${pres.primaryValue} ${pres.unit}' : pres.primaryValue,
              style: TextStyle(
                color: hasCustomAccent || pres.isActiveAlert ? accentColor : Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (pres.chip != null) ...[
              const SizedBox(height: 2),
              Text(
                pres.chip!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: accentColor.withValues(alpha: 0.9),
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
              ),
            ],
          ],
        ),
      );
    }

    final bool isLarge = slot.size == WidgetSize.large;
    final double iconSize = isLarge ? 34 : 26;
    final double valueFont = isLarge ? 28 : 22;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14.0),
        border: Border.all(color: borderColor, width: borderWidth),
      ),
      padding: EdgeInsets.symmetric(horizontal: 12.0, vertical: isLarge ? 14.0 : 10.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          LightIcon(
            iconSvgPath: svgPath,
            color: accentColor,
            size: iconSize,
            fallbackIcon: fallbackIcon,
          ),
          SizedBox(height: isLarge ? 8 : 5),
          MarqueeText(
            text: title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white70,
              fontSize: isLarge ? 14 : 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          SizedBox(height: isLarge ? 8 : 4),
          MarqueeText(
            text: pres.unit.isNotEmpty ? '${pres.primaryValue} ${pres.unit}' : pres.primaryValue,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: hasCustomAccent || pres.isActiveAlert ? accentColor : Colors.white,
              fontSize: valueFont,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (pres.chip != null || pres.details.isNotEmpty) ...[
            SizedBox(height: isLarge ? 10 : 6),
            if (pres.chip != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  pres.chip!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: accentColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            for (final line in pres.details.take(isLarge ? 3 : 1)) ...[
              const SizedBox(height: 4),
              Text(
                line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white54, fontSize: 10),
              ),
            ],
          ],
        ],
      ),
    );
  }

  static Color resolveAccentColor(String accent, Color fallback) {
    final key = accent.trim().toLowerCase();
    switch (key) {
      case 'amber':
        return const Color(0xFFFF9500);
      case 'sky':
        return const Color(0xFF38BDF8);
      case 'emerald':
        return const Color(0xFF34D399);
      case 'rose':
        return const Color(0xFFFB7185);
      case 'violet':
        return const Color(0xFFA78BFA);
      case 'cyan':
        return const Color(0xFF22D3EE);
      case '':
      case 'default':
        return fallback;
    }
    if (key.length == 7 && key.startsWith('#')) {
      final parsed = int.tryParse(key.substring(1), radix: 16);
      if (parsed != null) {
        return Color(0xFF000000 | parsed);
      }
    }
    return fallback;
  }

  /// Returns black or white for legible foreground contrast against [bg].
  static Color contrastForegroundFor(Color bg) {
    return bg.computeLuminance() > 0.36 ? Colors.black : Colors.white;
  }

  static Color _semanticSensorColor(HaEntityState? entity) {
    if (entity == null) return Colors.greenAccent;
    final dc = entity.deviceClass.toLowerCase();
    final st = entity.state.toLowerCase();
    if (entity.entityId.startsWith('binary_sensor.')) {
      if (st == 'on') {
        if (dc == 'moisture') return const Color(0xFF38BDF8);
        return const Color(0xFFFF9500);
      }
      if (st == 'off') return const Color(0xFF34D399);
      return Colors.white54;
    }
    switch (dc) {
      case 'temperature':
        return const Color(0xFFFF9500);
      case 'humidity':
      case 'precipitation':
      case 'precipitation_intensity':
      case 'moisture':
      case 'water':
        return const Color(0xFF38BDF8);
      case 'carbon_dioxide':
      case 'aqi':
      case 'pm25':
      case 'pm10':
        final v = double.tryParse(entity.state);
        if (v != null && ((dc == 'carbon_dioxide' && v > 1200) || (dc == 'aqi' && v > 100) || (dc == 'pm25' && v > 35))) {
          return const Color(0xFFFB7185);
        }
        return const Color(0xFF34D399);
      case 'battery':
        final v = double.tryParse(entity.state);
        if (v != null && v <= 20) return const Color(0xFFFB7185);
        return const Color(0xFF34D399);
      default:
        return Colors.greenAccent;
    }
  }

  static IconData _fallbackSensorIcon(HaEntityState? entity, String slotIcon) {
    final dc = (entity?.deviceClass ?? '').toLowerCase();
    switch (dc) {
      case 'temperature':
        return Icons.thermostat;
      case 'humidity':
      case 'moisture':
        return Icons.water_drop_outlined;
      case 'precipitation':
      case 'precipitation_intensity':
        return Icons.umbrella_outlined;
      case 'carbon_dioxide':
      case 'pm25':
      case 'pm10':
      case 'aqi':
        return Icons.air;
      case 'garage_door':
        return (entity?.state.toLowerCase() == 'on') ? Icons.garage_outlined : Icons.garage;
      case 'door':
        return Icons.door_front_door_outlined;
      case 'window':
        return Icons.sensor_window_outlined;
      case 'motion':
      case 'occupancy':
      case 'presence':
        return Icons.directions_run;
      case 'battery':
        return Icons.battery_std;
      case 'power':
      case 'energy':
        return Icons.bolt;
      case 'illuminance':
        return Icons.wb_sunny_outlined;
      case 'pressure':
      case 'atmospheric_pressure':
        return Icons.speed;
      case 'wind_speed':
        return Icons.air;
    }
    switch (slotIcon.toLowerCase()) {
      case 'thermostat':
        return Icons.thermostat;
      case 'wb_sunny':
        return Icons.wb_sunny_outlined;
      case 'garage':
        return Icons.garage;
      default:
        return Icons.sensors;
    }
  }

  static _SensorPresentation _presentSensor(
    HaEntityState? entity, {
    bool isUnlisted = false,
    WidgetSize size = WidgetSize.small,
  }) {
    if (isUnlisted) {
      return _SensorPresentation(
        primaryValue: size == WidgetSize.small ? 'Unlisted' : 'Not in allowlist',
        unit: '',
        chip: size == WidgetSize.small ? 'ALLOWLIST' : 'REMOVED FROM HA',
        details: const ['Removed from Home Assistant allowlist'],
      );
    }
    if (entity == null) {
      return const _SensorPresentation(primaryValue: '—', unit: '', chip: 'SENSOR');
    }
    final raw = entity.state.trim();
    final lower = raw.toLowerCase();
    if (raw.isEmpty || lower == 'unavailable' || lower == 'unknown') {
      return const _SensorPresentation(primaryValue: '—', unit: '', chip: 'Offline');
    }
    final dc = entity.deviceClass.toLowerCase();
    final attrs = entity.attributes;
    final details = <String>[];

    if (entity.entityId.startsWith('binary_sensor.')) {
      final isOn = lower == 'on';
      final label = switch (dc) {
        'garage_door' || 'door' || 'window' || 'opening' => isOn ? 'Open' : 'Closed',
        'lock' => isOn ? 'Unlocked' : 'Locked',
        'motion' || 'occupancy' || 'presence' => isOn ? 'Detected' : 'Clear',
        'moisture' => isOn ? 'Wet' : 'Dry',
        'smoke' || 'gas' || 'carbon_monoxide' || 'problem' || 'safety' || 'tamper' => isOn ? 'Alert' : 'OK',
        'battery' => isOn ? 'Low' : 'Normal',
        'connectivity' => isOn ? 'Connected' : 'Offline',
        _ => isOn ? 'On' : 'Off',
      };
      if (attrs['battery_level'] != null) {
        details.add('Battery ${attrs['battery_level']}%');
      }
      return _SensorPresentation(
        primaryValue: label,
        unit: '',
        isActiveAlert: isOn,
        details: details,
      );
    }

    final numVal = double.tryParse(raw);
    String formatted = raw;
    if (numVal != null) {
      if (numVal == numVal.roundToDouble() && !raw.contains('.')) {
        formatted = numVal.toInt().toString();
      } else if (raw.contains('.')) {
        final dot = raw.indexOf('.');
        final fracLen = raw.length - dot - 1;
        formatted = fracLen > 4 ? numVal.toStringAsFixed(3) : raw;
      }
    }

    String? chip;
    if (numVal != null) {
      if (dc == 'carbon_dioxide') {
        chip = numVal < 800 ? 'Good' : (numVal <= 1200 ? 'Moderate' : 'High');
      } else if (dc == 'aqi') {
        chip = numVal <= 50 ? 'Good' : (numVal <= 100 ? 'Moderate' : 'Poor');
      } else if (dc == 'pm25') {
        chip = numVal <= 12 ? 'Good' : (numVal <= 35 ? 'Moderate' : 'High');
      } else if (dc == 'battery' && numVal <= 20) {
        chip = 'Low';
      }
    }

    if (attrs['min'] != null && attrs['max'] != null) {
      details.add('Min ${attrs['min']} · Max ${attrs['max']}');
    } else if (attrs['battery_level'] != null) {
      details.add('Battery ${attrs['battery_level']}%');
    }
    if (attrs['rain_rate'] != null) {
      details.add('Rate ${attrs['rain_rate']}');
    }

    return _SensorPresentation(
      primaryValue: formatted,
      unit: entity.unit,
      chip: chip,
      details: details,
    );
  }
}

class _SensorPresentation {
  final String primaryValue;
  final String unit;
  final String? chip;
  final bool isActiveAlert;
  final List<String> details;

  const _SensorPresentation({
    required this.primaryValue,
    required this.unit,
    this.chip,
    this.isActiveAlert = false,
    this.details = const [],
  });
}

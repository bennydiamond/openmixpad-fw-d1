import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/camera_overlay_bundle.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'marquee_text.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'weather_widget.dart';
import 'climate_widget.dart';
import 'climate_control.dart';
import 'lock_widget.dart';
import 'lock_control.dart';
import 'cover_widget.dart';
import 'alarm_widget.dart';
import 'alarm_control.dart';
import 'vacuum_widget.dart';
import 'vacuum_control.dart';
import 'lawn_mower_widget.dart';
import 'lawn_mower_control.dart';
import 'person_widget.dart';
import 'media_player_widget.dart';
import 'light_widget.dart';
import 'calendar_widget.dart';
import 'todo_control.dart';
import 'todo_widget.dart';
import 'timestamp_format.dart';
import 'fan_widget.dart';
import 'humidifier_widget.dart';
import 'humidifier_control.dart';
import 'air_quality_widget.dart';
import 'camera_widget.dart';
import 'valve_widget.dart';
import 'water_heater_widget.dart';
import 'water_heater_control.dart';
import 'switch_widget.dart';
import 'trigger_widget.dart';
import 'timer_control.dart';
import 'timer_widget.dart';
import 'counter_control.dart';
import 'siren_remote_update_popups.dart';
import 'value_control_popups.dart';
import 'minute_ticker.dart';
import 'card_backdrop.dart';
import '../l10n/strings.dart';
import '../services/ha_entity_store.dart';

class TileSlotPage extends StatelessWidget {
  final PageConfig pageConfig;
  final Widget Function(SlotConfig slot)? mainSwitchBuilder;
  final Widget Function(SlotConfig slot)? localMediaBuilder;
  final Map<String, HaEntityState> haEntities;
  final bool haConnected;
  final ValueListenable<Map<String, HaEntityState>>? haEntitiesListenable;
  final Map<String, CameraOverlayBundle> cameraBundles;

  /// When given, each card rebuilds on its own when its entity changes, and [haEntities] and [haEntitiesListenable]
  /// are not used.
  final HaEntityStore? store;

  const TileSlotPage({
    Key? key,
    required this.pageConfig,
    this.mainSwitchBuilder,
    this.localMediaBuilder,
    this.haEntities = const {},
    this.haConnected = false,
    this.haEntitiesListenable,
    this.cameraBundles = const {},
    this.store,
  }) : super(key: key);

  ValueListenable<Map<String, HaEntityState>>? get _entitiesListenable => store?.all ?? haEntitiesListenable;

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
            MarqueeText(
              text: title,
              textAlign: TextAlign.center,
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
      return Center(
        child: Text(
          t('page.empty'),
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white38, fontSize: 12),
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
      if (slot.isDeviceLight && mainSwitchBuilder != null) {
        return mainSwitchBuilder!(slot);
      }
      if (slot.isDeviceMediaPlayer && localMediaBuilder != null) {
        return localMediaBuilder!(slot);
      }
      final store = this.store;
      if (store == null || slot.entityId.isEmpty) return _buildCard(slot, store?.entities ?? haEntities);
      // A camera card also shows the state of its overlay bundle's entities.
      final ids = <String>{
        slot.entityId,
        if (slot.isCamera) ...?cameraBundles[slot.entityId]?.slots.map((s) => s.entityId),
      };
      return ListenableBuilder(
        listenable: store.watch(ids),
        builder: (context, _) => _buildCard(slot, store.entities),
      );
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

  Widget _buildCard(SlotConfig slot, Map<String, HaEntityState> haEntities) {
    final bool isControl = slot.isControl;
    final HaEntityState? entity = (haConnected && slot.entityId.isNotEmpty) ? haEntities[slot.entityId] : null;
    final bool isUnlisted = slot.entityId.isNotEmpty && entity == null && haConnected;
    bool hasCustomAccent = slot.accent.trim().isNotEmpty && slot.accent.trim().toLowerCase() != 'default';
    final Color defaultAccent = isUnlisted
        ? const Color(0xFFFB7185)
        : (isControl ? const Color(0xFFFF9500) : _semanticSensorColor(entity));
    Color accentColor = resolveAccentColor(slot.accent, defaultAccent);

    // A card of its own (lock, cover, vacuum and so on) takes the colour the person gave to the state the entity is in as
    // its accent: icon, status and outline, as it does for a chosen accent. A state with no colour, and unavailable or
    // unknown, are drawn as they always were.
    if (entity != null && !isUnlisted && (!isControl || slot.isSwitchToggle) && _hasOwnCard(slot)) {
      // Bands on a reading (a climate's temperature, a cover's position) win when the reading is a number; otherwise the
      // colour of the state the entity is in.
      final String? own = slot.colors?.bandColorFor(entity) ?? slot.colors?.stateColorFor(_colourStateKey(entity));
      if (own != null) {
        accentColor = resolveAccentColor(own, accentColor);
        hasCustomAccent = true;
      }
    }

    if (slot.isWeather) {
      return WeatherCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
      );
    }

    if (slot.isClimate) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : ClimateControls.forHaEntity(entity);
      return ClimateCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isLock) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : LockControls.forHaEntity(entity);
      return LockCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isAlarm) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : AlarmControls.forHaEntity(entity);
      return AlarmCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isVacuum) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : VacuumControls.forHaEntity(entity);
      return VacuumCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isLawnMower) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : LawnMowerControls.forHaEntity(entity);
      return LawnMowerCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isPerson) {
      return PersonCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
      );
    }

    if (slot.isMediaPlayer) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable)
          ? null
          : MediaPlayerControls.forHaEntity(entity);
      return MediaPlayerCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isRemoteLight) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable)
          ? null
          : RemoteLightControls.forHaEntity(entity);
      return RemoteLightCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isCalendar) {
      return CalendarCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
      );
    }

    if (slot.isTodo) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : TodoControls.forHaEntity(entity);
      return TodoCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isFan) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : FanControls.forHaEntity(entity);
      return FanCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isHumidifier) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : HumidifierControls.forHaEntity(entity);
      return HumidifierCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isCamera) {
      return CameraCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        haEntities: haEntities,
        haConnected: haConnected,
        overlayBundle: cameraBundles[slot.entityId],
      );
    }

    if (slot.isAirQuality) {
      return AirQualityCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
      );
    }

    if (slot.isValve) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : ValveControls.forHaEntity(entity);
      return ValveCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isWaterHeater) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : WaterHeaterControls.forHaEntity(entity);
      return WaterHeaterCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isCover) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : CoverControls.forHaEntity(entity);
      return CoverCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isSwitchToggle) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable)
          ? null
          : SwitchControls.forHaEntity(entity);
      return SwitchCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isTrigger && slot.isHaControl) {
      // The read-only card of the entity, as it is drawn without control, run by a tap and with a popup on a long press.
      final controls = (isUnlisted || entity == null || !entity.controllable) ? null : TriggerControls.forHaEntity(entity);
      return TriggerCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
        child: _buildSensorCard(slot, entity, accentColor, hasCustomAccent, isUnlisted: isUnlisted),
      );
    }

    if (slot.isTimer) {
      final controls = (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable || entity.capabilities.isEmpty)
          ? null
          : TimerControls.forHaEntity(entity);
      return TimerCard(
        slot: slot,
        entity: entity,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        isUnlisted: isUnlisted,
        entityListenable: _entitiesListenable,
        controls: controls,
      );
    }

    if (slot.isCounter && slot.isHaControl) {
      final HaEntityState? target = entity;
      final String? ruleKey = target == null ? null : slot.colors?.colorFor(target.state);
      final Widget sensorCard = ruleKey != null
          ? _buildSensorCard(
              slot,
              target,
              resolveAccentColor(ruleKey, accentColor),
              slot.colors!.tint,
              valueColored: true,
            )
          : _buildSensorCard(slot, target, accentColor, hasCustomAccent, isUnlisted: isUnlisted);
      final controls = (isUnlisted || target == null || !target.controllable || target.capabilities.isEmpty)
          ? null
          : CounterControls.forHaEntity(target);
      if (target == null || controls == null || !controls.capabilities.hasAnyInteractive) {
        return sensorCard;
      }
      final String popupTitle = slot.title.trim().isNotEmpty
          ? slot.title.trim()
          : (target.name.trim().isNotEmpty ? target.name.trim() : t('name.counter'));
      return Builder(
        builder: (context) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => PopupNavigation.pushHaPopup(
            context,
            entityId: slot.entityId,
            builder: (_) => CounterControlPopup(
              title: popupTitle,
              entity: target,
              accentColor: accentColor,
              entityListenable: _entitiesListenable,
              controls: controls,
            ),
          ),
          child: withPopupCornerBadge(
            show: true,
            isSmall: slot.size == WidgetSize.small,
            icon: Icons.tune,
            hasOuterPadding: false,
            badgeKey: const Key('counter_card_badge'),
            child: sensorCard,
          ),
        ),
      );
    }

    if ((slot.isSiren || slot.isRemote || slot.isUpdate) && slot.isHaControl) {
      final HaEntityState? target = entity;
      final Color effectiveAccent =
          (!hasCustomAccent && !isUnlisted && target != null) ? _semanticSensorColor(target) : accentColor;
      final String? stateKey = target == null ? null : slot.colors?.stateColorFor(_colourStateKey(target));
      final Widget sensorCard = stateKey != null
          ? _buildSensorCard(
              slot,
              target,
              resolveAccentColor(stateKey, effectiveAccent),
              slot.colors!.tint,
              valueColored: true,
            )
          : _buildSensorCard(slot, target, effectiveAccent, hasCustomAccent, isUnlisted: isUnlisted);

      if (isUnlisted || target == null || !target.controllable || target.capabilities.isEmpty) {
        return sensorCard;
      }

      final String fallbackTitle = slot.isSiren
          ? t('name.siren')
          : (slot.isRemote ? t('name.remote') : t('name.update'));
      final String popupTitle = slot.title.trim().isNotEmpty
          ? slot.title.trim()
          : (target.name.trim().isNotEmpty ? target.name.trim() : fallbackTitle);

      final RemoteControls? remoteCtrls = slot.isRemote ? RemoteControls.forHaEntity(target) : null;
      return Builder(
        builder: (context) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: remoteCtrls?.onToggle,
          onTap: () => PopupNavigation.pushHaPopup(
            context,
            entityId: slot.entityId,
            builder: (_) {
              if (slot.isSiren) {
                return SirenControlPopup(
                  title: popupTitle,
                  entity: target,
                  accentColor: effectiveAccent,
                  hasCustomAccent: hasCustomAccent,
                  entityListenable: _entitiesListenable,
                  controls: SirenControls.forHaEntity(target),
                );
              }
              if (slot.isRemote) {
                return RemoteControlPopup(
                  title: popupTitle,
                  entity: target,
                  accentColor: effectiveAccent,
                  hasCustomAccent: hasCustomAccent,
                  entityListenable: _entitiesListenable,
                  controls: remoteCtrls!,
                );
              }
              return UpdateControlPopup(
                title: popupTitle,
                entity: target,
                accentColor: effectiveAccent,
                hasCustomAccent: hasCustomAccent,
                entityListenable: _entitiesListenable,
                controls: UpdateControls.forHaEntity(target),
              );
            },
          ),
          child: withPopupCornerBadge(
            show: true,
            isSmall: slot.size == WidgetSize.small,
            icon: Icons.tune,
            hasOuterPadding: false,
            badgeKey: Key('${slot.isSiren ? 'siren' : (slot.isRemote ? 'remote' : 'update')}_card_badge'),
            child: sensorCard,
          ),
        ),
      );
    }

    if ((slot.isNumber || slot.isSelect || slot.isDateTimeHelper) && slot.isHaControl) {
      final HaEntityState? target = entity;
      final String? ruleKey = target == null ? null : slot.colors?.colorFor(target.state);
      final Widget sensorCard = ruleKey != null
          ? _buildSensorCard(
              slot,
              target,
              resolveAccentColor(ruleKey, accentColor),
              slot.colors!.tint,
              valueColored: true,
            )
          : _buildSensorCard(slot, target, accentColor, hasCustomAccent, isUnlisted: isUnlisted);

      if (isUnlisted || target == null || !target.controllable || target.capabilities.isEmpty) {
        return sensorCard;
      }

      final String fallbackTitle = slot.isNumber
          ? t('name.number')
          : (slot.isSelect ? t('name.select') : t('name.datetime'));
      final String popupTitle = slot.title.trim().isNotEmpty
          ? slot.title.trim()
          : (target.name.trim().isNotEmpty ? target.name.trim() : fallbackTitle);

      return Builder(
        builder: (context) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => PopupNavigation.pushHaPopup(
            context,
            entityId: slot.entityId,
            builder: (_) {
              if (slot.isNumber) {
                return NumberControlPopup(
                  title: popupTitle,
                  entity: target,
                  accentColor: accentColor,
                  entityListenable: _entitiesListenable,
                  controls: NumberControls.forHaEntity(target),
                );
              }
              if (slot.isSelect) {
                return SelectControlPopup(
                  title: popupTitle,
                  entity: target,
                  accentColor: accentColor,
                  entityListenable: _entitiesListenable,
                  controls: SelectControls.forHaEntity(target),
                );
              }
              return DateTimeControlPopup(
                title: popupTitle,
                entity: target,
                accentColor: accentColor,
                entityListenable: _entitiesListenable,
                controls: DateTimeControls.forHaEntity(target),
              );
            },
          ),
          child: withPopupCornerBadge(
            show: true,
            isSmall: slot.size == WidgetSize.small,
            icon: Icons.tune,
            hasOuterPadding: false,
            badgeKey: Key('${slot.isNumber ? 'number' : (slot.isSelect ? 'select' : 'datetime')}_card_badge'),
            child: sensorCard,
          ),
        ),
      );
    }

    if (!isControl) {
      // A colour rule (set per widget in the web console) colours the icon and value by the entity's number, and the card
      // too when it asks for a tint. It wins over the accent while the state is a number.
      // A state colour (binary sensor, switch-like entities, update, enum sensor) wins over bands, and colours the icon and
      // the value of the state the entity is in.
      final String? stateKey = entity == null ? null : slot.colors?.stateColorFor(_colourStateKey(entity));
      if (stateKey != null) {
        return _buildSensorCard(
          slot,
          entity,
          resolveAccentColor(stateKey, accentColor),
          slot.colors!.tint,
          valueColored: true,
        );
      }
      final String? ruleKey = entity == null ? null : slot.colors?.colorFor(entity.state);
      if (ruleKey != null) {
        return _buildSensorCard(
          slot,
          entity,
          resolveAccentColor(ruleKey, accentColor),
          slot.colors!.tint,
          valueColored: true,
        );
      }
      return _buildSensorCard(slot, entity, accentColor, hasCustomAccent, isUnlisted: isUnlisted);
    }

    final IconData icon = isUnlisted ? Icons.lock_outline : Icons.toggle_on_outlined;
    final String badge = isUnlisted ? t('sensor.badge_not_in_allowlist') : t('sensor.badge_control');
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
    bool wrapped = false,
    bool ticked = false,
    int revealLeft = 0,
    bool valueColored = false,
  }) {
    // A card that counts time ("5 minutes ago") is drawn again every minute, so the words do not go stale.
    if (!ticked && !isUnlisted && _showsRelativeTime(entity)) {
      return MinuteTicker(
        builder: (_) => _buildSensorCard(
          slot,
          entity,
          accentColor,
          hasCustomAccent,
          isUnlisted: isUnlisted,
          wrapped: wrapped,
          ticked: true,
          revealLeft: revealLeft,
          valueColored: valueColored,
        ),
      );
    }
    // A password-mode text is masked; a long press reveals it for a few seconds.
    if (!wrapped && !isUnlisted && _isSecretText(entity)) {
      return _RevealOnLongPress(
        seconds: _revealSecondsFor(entity!.state),
        builder: (left) => _buildSensorCard(
          slot,
          entity,
          accentColor,
          hasCustomAccent,
          isUnlisted: isUnlisted,
          wrapped: true,
          revealLeft: left,
          valueColored: valueColored,
        ),
      );
    }
    final String title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.trim().isNotEmpty == true
            ? entity!.name.trim()
            : (isUnlisted ? slot.entityId : t('name.sensor')));
    final IconData fallbackIcon = isUnlisted ? Icons.lock_outline : fallbackSensorIcon(entity, slot.icon, slot.entityId);
    final String svgPath = isUnlisted ? '' : (entity?.iconSvg ?? '');

    final _SensorPresentation pres = _presentSensor(entity, isUnlisted: isUnlisted, size: slot.size, revealLeft: revealLeft);
    // With a colour setting the card is tinted only when the setting says so (not by the built-in alert tint).
    final bool alertTint = (pres.isActiveAlert && !valueColored) || isUnlisted;
    final bool isSwitchCard = !isUnlisted && entity != null && entity.entityId.startsWith('switch.');
    final IconMotion? iconMotion = !isUnlisted && entity != null
        ? (entity.entityId.startsWith('siren.') && entity.state.trim().toLowerCase() == 'on'
            ? IconMotion.alert
            : (entity.entityId.startsWith('update.') && entity.attributes['in_progress'] == true
                ? IconMotion.spin
                : null))
        : null;
    final String valueText = pres.unit.isNotEmpty ? '${pres.primaryValue} ${pres.unit}' : pres.primaryValue;
    final Color valueColor = hasCustomAccent || pres.isActiveAlert || valueColored ? accentColor : Colors.white;

    if (slot.size == WidgetSize.small) {
      return Container(
        width: double.infinity,
        decoration: cardBackdrop(hasCustomAccent || alertTint ? accentColor : null, strong: hasCustomAccent),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: isSwitchCard && pres.chip == null
              ? [
                  MarqueeText(
                    text: title,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      StatusIconAnimator(
                        motion: iconMotion,
                        child: LightIcon(
                          iconSvgPath: svgPath,
                          color: accentColor,
                          size: 36,
                          fallbackIcon: fallbackIcon,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: MarqueeText(
                          text: valueText,
                          style: TextStyle(
                            color: valueColor,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ]
              : [
                  Row(
                    children: [
                      StatusIconAnimator(
                        motion: iconMotion,
                        child: LightIcon(
                          iconSvgPath: svgPath,
                          color: accentColor,
                          size: 16,
                          fallbackIcon: fallbackIcon,
                        ),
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
                    text: valueText,
                    style: TextStyle(
                      color: valueColor,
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
    final bool hasExtras = pres.chip != null || pres.details.isNotEmpty || pres.valueLines.length >= 2;
    final double iconSize = isSwitchCard
        ? (isLarge ? 104 : 72)
        : (hasExtras ? (isLarge ? 76 : 40) : (isLarge ? 96 : 64));
    final double valueFont = isLarge ? 28 : 22;

    return Container(
      width: double.infinity,
      decoration: cardBackdrop(hasCustomAccent || alertTint ? accentColor : null, strong: hasCustomAccent),
      padding: EdgeInsets.symmetric(horizontal: 12.0, vertical: isLarge ? 14.0 : 10.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          StatusIconAnimator(
            motion: iconMotion,
            child: LightIcon(
              iconSvgPath: svgPath,
              color: accentColor,
              size: iconSize,
              fallbackIcon: fallbackIcon,
            ),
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
          if (pres.valueLines.length >= 2) ...[
            // A moment on its own lines: the day's name small, the date a little larger, the time as the figure. Each
            // line scales down to fit the card and never scrolls (they are short, whole pieces).
            for (var i = 0; i < pres.valueLines.length; i++) ...[
              if (i > 0) SizedBox(height: isLarge ? 4 : 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  pres.valueLines[i],
                  key: Key('sensor_value_line_$i'),
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: hasCustomAccent || pres.isActiveAlert || valueColored
                        ? accentColor
                        : (i == pres.valueLines.length - 1 ? Colors.white : Colors.white70),
                    fontSize: i == pres.valueLines.length - 1
                        ? valueFont + (isLarge ? 8 : 4)
                        : (i == 0 && pres.valueLines.length == 3 ? (isLarge ? 15 : 13) : (isLarge ? 19 : 16)),
                    fontWeight: i == pres.valueLines.length - 1 ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
              ),
            ],
          ] else
            MarqueeText(
              text: pres.unit.isNotEmpty ? '${pres.primaryValue} ${pres.unit}' : pres.primaryValue,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: hasCustomAccent || pres.isActiveAlert || valueColored ? accentColor : Colors.white,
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
            for (final line in pres.details.take(isLarge ? 3 : pres.mediumDetails)) ...[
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
    if (entity.entityId.startsWith('remote.')) {
      final running = st == 'on' && (entity.attributes['current_activity'] ?? '').toString().trim().toLowerCase() != 'poweroff';
      return running ? const Color(0xFF38BDF8) : const Color(0xFF64748B);
    }
    if (entity.entityId.startsWith('siren.')) {
      return st == 'on' ? const Color(0xFFFB7185) : const Color(0xFF34D399);
    }
    if (entity.entityId.startsWith('update.')) {
      if (entity.attributes['in_progress'] == true) return const Color(0xFF38BDF8);
      return st == 'on' ? const Color(0xFFFF9500) : const Color(0xFF34D399);
    }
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
      case 'pm25':
        // The same US EPA bands as the air quality card (a PM2.5 sensor is always in µg/m³).
        if (double.tryParse(entity.state) == null) return Colors.white54;
        return airColor('particulate_matter_2_5', entity.state, 'µg/m³');
      case 'carbon_dioxide':
      case 'aqi':
      case 'pm10':
        final v = double.tryParse(entity.state);
        if (v != null && ((dc == 'carbon_dioxide' && v > 1200) || (dc == 'aqi' && v > 100))) {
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

  /// The key a state colour is looked up by: the state, except that an update being installed is `installing`.
  static String _colourStateKey(HaEntityState e) {
    if (e.entityId.startsWith('update.') && e.attributes['in_progress'] == true) return 'installing';
    final String s = e.state.trim().toLowerCase();
    if (s == 'unavailable' || s == 'unknown') return e.state;
    // A climate and a humidifier are coloured by what they are doing (the action) when they report it, else by the mode.
    if (e.entityId.startsWith('climate.') || e.entityId.startsWith('humidifier.')) {
      final Object? action = e.attributes[e.entityId.startsWith('climate.') ? 'hvac_action' : 'action'];
      if (action is String && action.isNotEmpty && action.toLowerCase() != 'unknown' && action.toLowerCase() != 'unavailable') {
        return action;
      }
      return e.state;
    }
    // A geo location is coloured by the alert level its feed reports (a word, kept as the feed writes it); with no level it
    // has no state colour and the bands on the distance apply.
    if (e.entityId.startsWith('geo_location.')) {
      final Object? level = e.attributes['alert_level'];
      return level is String && level.trim().isNotEmpty ? level.trim() : e.state;
    }
    // A to-do list has three derived states, not Home Assistant states: items left, overdue ones, or all done.
    if (e.entityId.startsWith('todo.')) {
      final List<TodoItem>? items = todoItems(e.attributes);
      if (todoOpenCount(e) <= 0) return 'done';
      final DateTime now = DateTime.now();
      final bool anyOverdue = (items ?? const <TodoItem>[]).any((i) => !i.done && todoDueStatus(i, now) == TodoDue.overdue);
      return anyOverdue ? 'overdue' : 'open';
    }
    // A person or a tracker is `home`, `not_home`, or in some other zone (whose name is its state): one colour for those.
    if (e.entityId.startsWith('person.') || e.entityId.startsWith('device_tracker.')) {
      if (s == 'home' || s == 'not_home' || s == 'unavailable' || s == 'unknown') return s;
      return 'other';
    }
    return e.state;
  }

  /// Whether the slot is drawn by a card of its own that takes a state colour as its accent (the generic Sensor card
  /// handles the others itself).
  static bool _hasOwnCard(SlotConfig slot) =>
      slot.isLock ||
      slot.isAlarm ||
      slot.isVacuum ||
      slot.isLawnMower ||
      slot.isPerson ||
      slot.isMediaPlayer ||
      slot.isRemoteLight ||
      slot.isCalendar ||
      slot.isCamera ||
      slot.isValve ||
      slot.isCover ||
      slot.isClimate ||
      slot.isFan ||
      slot.isHumidifier ||
      slot.isWaterHeater ||
      slot.isSwitchToggle ||
      slot.isTodo ||
      slot.isTimer;

  /// Whether the generic card writes this entity's state or last activity as a time that counts ("5 minutes ago").
  static bool _showsRelativeTime(HaEntityState? entity) {
    if (entity == null) return false;
    final id = entity.entityId;
    return id.startsWith('button.') ||
        id.startsWith('input_button.') ||
        id.startsWith('scene.') ||
        id.startsWith('event.') ||
        id.startsWith('script.') ||
        entity.deviceClass.toLowerCase() == 'timestamp';
  }

  /// The Material icon drawn while the card has no icon from Home Assistant: before the first push after a boot, or when
  /// the integration sent none. Home Assistant's own icon replaces it as soon as one arrives. The entity may not be known
  /// yet, so the domain comes from the slot's entity id.
  @visibleForTesting
  static IconData fallbackSensorIcon(HaEntityState? entity, String slotIcon, [String slotEntityId = '']) {
    final dc = (entity?.deviceClass ?? '').toLowerCase();
    final String id = entity?.entityId ?? slotEntityId;
    final String domain = id.contains('.') ? id.substring(0, id.indexOf('.')) : '';
    final bool isOn = entity?.state.toLowerCase() == 'on';
    if (domain == 'remote') return isOn ? Icons.settings_remote : Icons.settings_remote_outlined;
    if (domain == 'siren') return isOn ? Icons.campaign : Icons.campaign_outlined;
    if (domain == 'update') return isOn ? Icons.system_update_alt : Icons.inventory_2_outlined;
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
        return _domainFallbackIcon(domain);
    }
  }

  static IconData _domainFallbackIcon(String domain) {
    switch (domain) {
      case 'number':
      case 'input_number':
        return Icons.linear_scale;
      case 'select':
      case 'input_select':
        return Icons.format_list_bulleted;
      case 'text':
      case 'input_text':
        return Icons.text_fields;
      case 'date':
      case 'input_datetime':
      case 'datetime':
        return Icons.event;
      case 'time':
        return Icons.schedule;
      case 'button':
      case 'input_button':
        return Icons.touch_app_outlined;
      case 'scene':
        return Icons.palette_outlined;
      case 'event':
        return Icons.notifications_none;
      case 'image':
        return Icons.image_outlined;
      case 'geo_location':
      case 'zone':
        return Icons.place_outlined;
      case 'sun':
        return Icons.wb_sunny_outlined;
      case 'binary_sensor':
        return Icons.radio_button_unchecked;
      default:
        return Icons.sensors;
    }
  }

  static _SensorPresentation _presentSensor(
    HaEntityState? entity, {
    bool isUnlisted = false,
    WidgetSize size = WidgetSize.small,
    DateTime? now,
    int revealLeft = 0,
  }) {
    if (isUnlisted) {
      return _SensorPresentation(
        primaryValue: size == WidgetSize.small ? t('sensor.unlisted') : t('sensor.not_in_allowlist'),
        unit: '',
        chip: size == WidgetSize.small ? t('sensor.chip_allowlist') : t('sensor.chip_removed'),
        details: [t('sensor.removed_detail')],
      );
    }
    if (entity == null) {
      return _SensorPresentation(primaryValue: '—', unit: '', chip: t('sensor.chip_sensor'));
    }
    final raw = entity.state.trim();
    final lower = raw.toLowerCase();
    final dotAt = entity.entityId.indexOf('.');
    final domain = dotAt > 0 ? entity.entityId.substring(0, dotAt) : '';
    // A button or an event that has never fired is `unknown`: that is not "offline", it just has not happened.
    final at = now ?? DateTime.now();
    final isMoment = domain == 'button' || domain == 'input_button' || domain == 'scene' || domain == 'event';
    if (isMoment && lower == 'unknown') {
      return _SensorPresentation(primaryValue: t('sensor.never'), unit: '', chip: t('sensor.no_event_yet'));
    }
    // `unavailable` means Home Assistant cannot reach the thing (offline). `unknown` only means it has no value yet: a
    // backup that never ran, a sensor that has not reported, nothing scheduled. That is not offline.
    if (raw.isEmpty || lower == 'unavailable') {
      return _SensorPresentation(primaryValue: '—', unit: '', chip: t('state.offline'));
    }
    final dc = entity.deviceClass.toLowerCase();
    if (lower == 'unknown') {
      return _SensorPresentation(primaryValue: dc == 'timestamp' ? t('sensor.none') : '—', unit: '', chip: t('state.no_value'));
    }
    final attrs = entity.attributes;
    final details = <String>[];

    // A script is `on` while it runs; its last run is an attribute, drawn as a button's or a scene's moment is.
    if (domain == 'script') {
      if (lower == 'on') {
        return _SensorPresentation(primaryValue: t('script.running'), unit: '', isActiveAlert: true, details: details);
      }
      final ranAt = parseStateTimestamp((attrs['last_triggered'] ?? '').toString());
      if (ranAt == null) {
        return _SensorPresentation(primaryValue: t('sensor.never'), unit: '', chip: t('sensor.no_event_yet'));
      }
      final parts = relativeTimeParts(ranAt, at);
      return _SensorPresentation(
        primaryValue: momentOneLine(parts),
        unit: '',
        details: details,
        valueLines: _momentLines(parts),
      );
    }

    // The helper-like domains: what they hold, read as they should be (and a password never shown).
    if (domain == 'text' || domain == 'input_text') {
      final secret = (attrs['mode'] ?? '').toString() == 'password';
      if (!secret) return _SensorPresentation(primaryValue: raw, unit: '', details: const []);
      return _SensorPresentation(
        primaryValue: revealLeft > 0 ? raw : '••••••',
        unit: '',
        chip: revealLeft > 0 ? t('sensor.hides_in', {'n': revealLeft}) : t('sensor.hold_to_reveal'),
        isSecret: true,
      );
    }
    if (domain == 'input_boolean' || domain == 'switch') {
      return _SensorPresentation(primaryValue: entity.stateWord(lower == 'on' ? t('state.on') : (lower == 'off' ? t('state.off') : raw)), unit: '');
    }
    if (domain == 'remote') {
      // A hub with activities (Harmony) names what is running; its "off" activity is `PowerOff`. A remote with none
      // is just on or off.
      final activity = (attrs['current_activity'] ?? '').toString().trim();
      final running = lower == 'on' && activity.toLowerCase() != 'poweroff';
      return _SensorPresentation(
        primaryValue: running
            ? (activity.isNotEmpty ? activity : entity.stateWord(t('state.on')))
            : (lower == 'off' ? entity.stateWord(t('state.off')) : t('state.off')),
        unit: '',
        isActiveAlert: running,
      );
    }
    if (domain == 'siren') {
      // `on` means it is sounding: a state worth noticing, tinted like an alert.
      final sounding = lower == 'on';
      return _SensorPresentation(
        primaryValue: entity.stateWord(raw),
        unit: '',
        isActiveAlert: sounding,
      );
    }
    if (domain == 'update') {
      // `on` means an update is waiting, which says little as `On`: show it in words, with the versions.
      final installing = attrs['in_progress'] == true;
      final pct = attrs['update_percentage'];
      final available = lower == 'on';
      final installed = (attrs['installed_version'] ?? '').toString().trim();
      final latest = (attrs['latest_version'] ?? '').toString().trim();
      final title = (attrs['title'] ?? '').toString().trim();
      if (available && installed.isNotEmpty && latest.isNotEmpty) {
        details.add('$installed → $latest');
      } else if (installed.isNotEmpty) {
        details.add(t('sensor.version', {'v': installed}));
      }
      if (title.isNotEmpty) details.add(title);
      return _SensorPresentation(
        primaryValue: installing
            ? (pct is num ? t('sensor.installing_pct', {'pct': pct.round().clamp(0, 100)}) : t('sensor.installing'))
            : entity.stateWord(available ? t('sensor.update_available') : t('sensor.up_to_date')),
        unit: '',
        details: details,
        isActiveAlert: available || installing,
      );
    }
    if (isMoment || dc == 'timestamp') {
      final t = parseStateTimestamp(raw);
      if (t != null) {
        final eventType = (attrs['event_type'] ?? '').toString().trim();
        if (domain == 'event' && eventType.isNotEmpty) {
          details.add(eventType.replaceAll('_', ' '));
        }
        final parts = relativeTimeParts(t, at);
        return _SensorPresentation(
          primaryValue: momentOneLine(parts),
          unit: '',
          details: details,
          valueLines: _momentLines(parts),
        );
      }
    }
    if (domain == 'datetime' || domain == 'input_datetime' || domain == 'date' || domain == 'time') {
      final parts = absoluteStateParts(raw, at);
      return _SensorPresentation(primaryValue: momentOneLine(parts), unit: '', valueLines: _momentLines(parts));
    }

    if (entity.entityId.startsWith('binary_sensor.')) {
      final isOn = lower == 'on';
      // The word comes from Home Assistant (its wording for this device class, in its language, else the copy of its English).
      final label = isOn ? t('state.on') : t('state.off');  // the fallback of stateWord below
      if (attrs['battery_level'] != null) {
        details.add(t('sensor.battery', {'pct': attrs['battery_level']}));
      }
      return _SensorPresentation(
        primaryValue: entity.stateWord(label),
        unit: '',
        isActiveAlert: isOn,
        details: details,
      );
    }

    final numVal = double.tryParse(raw);
    // A state that is a word (an enum sensor's option) is shown as Home Assistant words it, when it has a word for it.
    String formatted = numVal == null ? entity.stateWord(raw) : raw;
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
        chip = numVal < 800 ? t('sensor.chip_good') : (numVal <= 1200 ? t('sensor.chip_moderate') : t('sensor.chip_high'));
      } else if (dc == 'aqi') {
        chip = numVal <= 50 ? t('sensor.chip_good') : (numVal <= 100 ? t('sensor.chip_moderate') : t('sensor.chip_poor'));
      } else if (dc == 'pm25') {
        chip = numVal <= 12 ? t('sensor.chip_good') : (numVal <= 35 ? t('sensor.chip_moderate') : t('sensor.chip_high'));
      } else if (dc == 'battery' && numVal <= 20) {
        chip = t('sensor.chip_low');
      }
    }

    if (attrs['min'] != null && attrs['max'] != null) {
      // A number's min and max are the range it can be set to, not readings: say so.
      details.add(domain == 'number' || domain == 'input_number'
          ? t('sensor.range', {'min': _trimNumber(attrs['min']), 'max': _trimNumber(attrs['max'])})
          : t('sensor.min_max', {'min': attrs['min'], 'max': attrs['max']}));
    } else if (attrs['battery_level'] != null) {
      details.add(t('sensor.battery', {'pct': attrs['battery_level']}));
    }
    if (attrs['rain_rate'] != null) {
      details.add(t('sensor.rate', {'rate': attrs['rain_rate']}));
    }
    if (domain == 'geo_location') {
      // The state is the distance from home (the unit says km or mi); the coordinates are never sent. Feeds differ in
      // what they add, so show what exists. How serious it is goes in the chip (the one line the 1u card has room for);
      // under it, what kind of event it is, its status and its magnitude. The feed's name is not shown, and neither is
      // a line that only repeats the entity's name (a feed often names an event by its category).
      final alert = _plainText(attrs['alert_level']);
      if (alert.isNotEmpty) chip = t('geo.level', {'level': alert});
      final name = entity.name.trim().toLowerCase();
      for (final key in const ['category', 'type', 'event_type', 'status']) {
        final v = _plainText(attrs[key]);
        if (v.isNotEmpty && v.toLowerCase() != name && !details.contains(v)) details.add(v);
      }
      final magnitude = attrs['magnitude'];
      if (magnitude is num) details.add(t('sensor.magnitude', {'m': _trimNumber(magnitude)}));
    }

    return _SensorPresentation(
      primaryValue: formatted,
      unit: entity.unit,
      chip: chip,
      details: details,
      // A geo location has room for as many lines in the 2u card as in the 3u.
      mediumDetails: domain == 'geo_location' ? 3 : 1,
    );
  }
}

/// The lines a moment is shown on in the larger cards (the day's name, the date, the time: those that exist), or none
/// when there is only one of them and nothing to split.
List<String> _momentLines(MomentParts p) {
  final lines = [p.day, p.date, p.time].where((s) => s.isNotEmpty).toList();
  return lines.length >= 2 ? lines : const [];
}

/// An attribute as text a person can read: trimmed, with underscores as spaces ("nsw_rural_fire_service" ->
/// "nsw rural fire service"); empty when it is missing or not a plain value.
String _plainText(Object? v) {
  if (v is! String && v is! num) return '';
  return v.toString().trim().replaceAll('_', ' ');
}

/// 100.0 -> "100", 0.5 -> "0.5".
String _trimNumber(Object? v) {
  if (v is num) return v == v.roundToDouble() ? v.round().toString() : v.toString();
  return v.toString();
}

class _SensorPresentation {
  final String primaryValue;
  final String unit;
  final String? chip;
  final bool isActiveAlert;
  final List<String> details;

  /// How many of [details] the 2u card shows (the 3u card shows three, the 1u card none).
  final int mediumDetails;

  /// A value that is hidden until a long press (a password-mode text).
  final bool isSecret;

  /// The value as two or three lines (the day's name, the date, the time) for the larger cards, when it is a moment
  /// with at least two of them; empty otherwise. [primaryValue] is the same thing on one line, for the 1u card.
  final List<String> valueLines;

  const _SensorPresentation({
    required this.primaryValue,
    required this.unit,
    this.chip,
    this.isActiveAlert = false,
    this.details = const [],
    this.mediumDetails = 1,
    this.isSecret = false,
    this.valueLines = const [],
  });
}

/// How long a revealed password stays on screen: 10 seconds, and a second more for every 8 characters (a long one
/// scrolls and takes longer to read), up to 30.
int _revealSecondsFor(String secret) => (10 + secret.length ~/ 8).clamp(10, 30);

/// True for a text entity in password mode.
bool _isSecretText(HaEntityState? e) {
  if (e == null) return false;
  final id = e.entityId;
  return (id.startsWith('text.') || id.startsWith('input_text.')) &&
      (e.attributes['mode'] ?? '').toString() == 'password';
}

/// Shows what [builder] makes (given the seconds of reveal left, 0 when hidden), and while a finger is held on it
/// reveals the secret for [seconds] seconds, counting down once a second, then hides it again. Leaving the
/// page hides it at once.
class _RevealOnLongPress extends StatefulWidget {
  final int seconds;
  final Widget Function(int secondsLeft) builder;
  const _RevealOnLongPress({required this.seconds, required this.builder});

  @override
  State<_RevealOnLongPress> createState() => _RevealOnLongPressState();
}

class _RevealOnLongPressState extends State<_RevealOnLongPress> {
  int _left = 0;
  Timer? _timer;

  void _reveal() {
    _timer?.cancel();
    setState(() => _left = widget.seconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _left--);
      if (_left <= 0) t.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('sensor_secret_card'),
      behavior: HitTestBehavior.opaque,
      onLongPress: _reveal,
      child: widget.builder(_left),
    );
  }
}

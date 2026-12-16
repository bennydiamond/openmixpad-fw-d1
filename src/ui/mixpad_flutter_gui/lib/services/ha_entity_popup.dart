import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/layout_config.dart';
import '../widgets/alarm_control.dart';
import '../widgets/calendar_widget.dart';
import '../widgets/camera_widget.dart';
import '../widgets/climate_control.dart';
import '../widgets/climate_widget.dart';
import '../widgets/cover_widget.dart';
import '../widgets/fan_widget.dart';
import '../widgets/humidifier_control.dart';
import '../widgets/humidifier_widget.dart';
import '../widgets/lawn_mower_control.dart';
import '../widgets/lawn_mower_widget.dart';
import '../widgets/light_widget.dart';
import '../widgets/lock_control.dart';
import '../widgets/media_player_widget.dart';
import '../widgets/person_widget.dart';
import '../widgets/todo_control.dart';
import '../widgets/todo_widget.dart';
import '../widgets/vacuum_control.dart';
import '../widgets/vacuum_widget.dart';
import '../widgets/valve_widget.dart';
import '../widgets/water_heater_control.dart';
import '../widgets/water_heater_widget.dart';
import '../widgets/weather_widget.dart';
import 'popup_navigation.dart';

const Color _defaultDeepLinkAccent = Color(0xFF38BDF8);

/// Opens the appropriate Home Assistant entity popup for [entity] when deep-linked
/// from a notification action. Returns `true` if a popup was opened.
bool openHaEntityPopup(
  BuildContext context, {
  required HaEntityState entity,
  required ValueListenable<Map<String, HaEntityState>> entityListenable,
}) {
  final dot = entity.entityId.indexOf('.');
  if (dot <= 0) return false;
  final domain = entity.entityId.substring(0, dot);
  final title = entity.name.trim().isNotEmpty ? entity.name.trim() : entity.entityId;

  switch (domain) {
    case 'camera':
    case 'image':
      if (cameraIsOffline(entity)) return false;
      final wantsVideo = domain == 'camera';
      if (wantsVideo) cameraStreamRequester(entity.entityId);
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => CameraDetailsPopup(
          title: title,
          startingVideo: wantsVideo,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
        ),
      );
      return true;
    case 'media_player':
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => MediaPlayerDetailsPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
          controls: entity.controllable ? MediaPlayerControls.forHaEntity(entity) : null,
        ),
      );
      return true;
    case 'light':
      if (!entity.controllable) return false;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => RemoteLightDetailsPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
          controls: RemoteLightControls.forHaEntity(entity),
        ),
      );
      return true;
    case 'climate':
      final interactive = entity.controllable && entity.capabilities.isNotEmpty;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => interactive
            ? ClimateControlPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
                controls: ClimateControls.forHaEntity(entity),
              )
            : ClimateDetailsPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
              ),
      );
      return true;
    case 'lock':
      if (!entity.controllable) return false;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => LockControlPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
          controls: LockControls.forHaEntity(entity),
        ),
      );
      return true;
    case 'cover':
      if (!entity.controllable) return false;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => CoverDetailsPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
          controls: CoverControls.forHaEntity(entity),
        ),
      );
      return true;
    case 'fan':
      if (!entity.controllable || entity.capabilities.isEmpty) return false;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => FanDetailsPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
          controls: FanControls.forHaEntity(entity),
        ),
      );
      return true;
    case 'alarm_control_panel':
      if (!entity.controllable) return false;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => AlarmControlPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
          controls: AlarmControls.forHaEntity(entity),
        ),
      );
      return true;
    case 'vacuum':
      final interactive = entity.controllable && entity.capabilities.isNotEmpty;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => interactive
            ? VacuumControlPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
                controls: VacuumControls.forHaEntity(entity),
              )
            : VacuumDetailsPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
              ),
      );
      return true;
    case 'lawn_mower':
      final interactive = entity.controllable && entity.capabilities.isNotEmpty;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => interactive
            ? LawnMowerControlPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
                controls: LawnMowerControls.forHaEntity(entity),
              )
            : LawnMowerDetailsPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
              ),
      );
      return true;
    case 'humidifier':
      final interactive = entity.controllable && entity.capabilities.isNotEmpty;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => interactive
            ? HumidifierControlPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
                controls: HumidifierControls.forHaEntity(entity),
              )
            : HumidifierDetailsPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
              ),
      );
      return true;
    case 'water_heater':
      final interactive = entity.controllable && entity.capabilities.isNotEmpty;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => interactive
            ? WaterHeaterControlPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
                controls: WaterHeaterControls.forHaEntity(entity),
              )
            : WaterHeaterDetailsPopup(
                title: title,
                entity: entity,
                accentColor: _defaultDeepLinkAccent,
                hasCustomAccent: false,
                entityListenable: entityListenable,
              ),
      );
      return true;
    case 'valve':
      if (!entity.controllable || entity.capabilities.isEmpty) return false;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => ValveDetailsPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
          controls: ValveControls.forHaEntity(entity),
        ),
      );
      return true;
    case 'weather':
      final rawForecast = entity.attributes['forecast'];
      final forecast = rawForecast is List
          ? rawForecast.whereType<Map<String, dynamic>>().toList()
          : const <Map<String, dynamic>>[];
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => WeatherForecastPopup(
          entity: entity,
          forecast: forecast,
          initialPage: 0,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
        ),
      );
      return true;
    case 'person':
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => PersonDetailsPopup(
          title: title,
          entity: entity,
          accentColor: _defaultDeepLinkAccent,
          hasCustomAccent: false,
          entityListenable: entityListenable,
        ),
      );
      return true;
    case 'calendar':
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => CalendarDetailsPopup(
          title: title,
          entity: entity,
          entityListenable: entityListenable,
        ),
      );
      return true;
    case 'todo':
      final interactive = entity.controllable && entity.capabilities.isNotEmpty;
      PopupNavigation.pushHaPopup(
        context,
        entityId: entity.entityId,
        builder: (_) => interactive
            ? TodoControlPopup(
                title: title,
                entity: entity,
                entityListenable: entityListenable,
                controls: TodoControls.forHaEntity(entity),
              )
            : TodoDetailsPopup(
                title: title,
                entity: entity,
                entityListenable: entityListenable,
              ),
      );
      return true;
    default:
      return false;
  }
}

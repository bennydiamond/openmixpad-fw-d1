import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/air_quality_widget.dart';
import 'package:mixpad_flutter_gui/widgets/calendar_widget.dart';
import 'package:mixpad_flutter_gui/widgets/camera_widget.dart';
import 'package:mixpad_flutter_gui/widgets/climate_control.dart';
import 'package:mixpad_flutter_gui/widgets/climate_widget.dart';
import 'package:mixpad_flutter_gui/widgets/cover_widget.dart';
import 'package:mixpad_flutter_gui/widgets/fan_widget.dart';
import 'package:mixpad_flutter_gui/widgets/humidifier_control.dart';
import 'package:mixpad_flutter_gui/widgets/humidifier_widget.dart';
import 'package:mixpad_flutter_gui/widgets/lawn_mower_control.dart';
import 'package:mixpad_flutter_gui/widgets/lawn_mower_widget.dart';
import 'package:mixpad_flutter_gui/widgets/light_widget.dart';
import 'package:mixpad_flutter_gui/widgets/media_player_widget.dart';
import 'package:mixpad_flutter_gui/widgets/person_widget.dart';
import 'package:mixpad_flutter_gui/widgets/switch_widget.dart';
import 'package:mixpad_flutter_gui/widgets/todo_widget.dart';
import 'package:mixpad_flutter_gui/widgets/trigger_widget.dart';
import 'package:mixpad_flutter_gui/widgets/vacuum_control.dart';
import 'package:mixpad_flutter_gui/widgets/vacuum_widget.dart';
import 'package:mixpad_flutter_gui/widgets/valve_widget.dart';
import 'package:mixpad_flutter_gui/widgets/water_heater_control.dart';
import 'package:mixpad_flutter_gui/widgets/water_heater_widget.dart';
import 'package:mixpad_flutter_gui/widgets/weather_widget.dart';

/// The swipes a multi-page popup answers from anywhere on the screen: sideways between its pages (from the edge, from the
/// backdrop, from the title), up to close, down to bring the notification area on top without closing the popup.
void main() {
  final fan = HaEntityState(
    entityId: 'fan.f',
    name: 'Fan',
    state: 'on',
    controllable: true,
    capabilities: const {'turn_on', 'turn_off', 'toggle', 'set_speed', 'oscillate', 'direction'},
    attributes: const {'percentage': 67, 'percentage_step': 33.333333333333336, 'oscillating': false, 'direction': 'forward'},
  );
  final climate = HaEntityState(
    entityId: 'climate.c',
    name: 'Thermostat',
    state: 'cool',
    unit: '°C',
    controllable: true,
    capabilities: const {'hvac_mode', 'target_temperature', 'fan_mode'},
    attributes: const {
      'hvac_modes': ['off', 'cool', 'heat'],
      'fan_modes': ['auto', 'low'],
      'min_temp': 7,
      'max_temp': 35,
      'current_temperature': 22,
      'temperature': 21,
    },
  );

  final humidifier = HaEntityState(
    entityId: 'humidifier.h',
    name: 'Humidifier',
    state: 'on',
    controllable: true,
    capabilities: const {'turn_on', 'turn_off', 'toggle', 'set_humidity', 'mode'},
    attributes: const {
      'min_humidity': 30,
      'max_humidity': 80,
      'current_humidity': 45,
      'humidity': 55,
      'available_modes': ['home', 'eco', 'sleep'],
      'mode': 'home',
    },
  );
  final waterHeater = HaEntityState(
    entityId: 'water_heater.w',
    name: 'Tank',
    state: 'eco',
    unit: '°C',
    controllable: true,
    capabilities: const {'target_temperature', 'operation_mode', 'away_mode'},
    attributes: const {
      'operation_list': ['eco', 'electric', 'heat_pump', 'off'],
      'min_temp': 40.0,
      'max_temp': 60.0,
      'temperature': 50.0,
      'current_temperature': 48.0,
      'operation_mode': 'eco',
      'away_mode': 'off',
    },
  );

  final vacuum = HaEntityState(
    entityId: 'vacuum.v',
    name: 'Robot',
    state: 'cleaning',
    controllable: true,
    capabilities: const {'start', 'pause', 'stop', 'return_home', 'fan_speed', 'locate'},
    attributes: const {
      'fan_speed_list': ['min', 'medium', 'high', 'max'],
      'fan_speed': 'medium',
    },
  );
  final mower = HaEntityState(
    entityId: 'lawn_mower.m',
    name: 'Mower',
    state: 'mowing',
    controllable: true,
    capabilities: const {'start_mowing', 'pause', 'dock'},
    attributes: const {'current_zone': 'Front lawn', 'mowed_area': 42.5},
  );

  final popups = <String, (Widget Function(HaEntityState), HaEntityState, String, String, String, String)>{
    'fan': (
      (e) => FanDetailsPopup(
            title: 'Fan',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: FanControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      fan,
      'fan_details_popup',
      'fan_popup_pages',
      'fan_popup_speed_1',
      'fan_popup_oscillate_btn',
    ),
    'humidifier': (
      (e) => HumidifierControlPopup(
            title: 'Humidifier',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: HumidifierControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      humidifier,
      'humidifier_details_popup',
      'humidifier_popup_pages',
      'humidifier_popup_target_plus',
      'humidifier_popup_mode_0',
    ),
    'water heater': (
      (e) => WaterHeaterControlPopup(
            title: 'Tank',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: WaterHeaterControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      waterHeater,
      'water_heater_details_popup',
      'water_heater_popup_pages',
      'water_heater_popup_target_plus',
      'water_heater_popup_mode_0',
    ),
    'vacuum': (
      (e) => VacuumControlPopup(
            title: 'Robot',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: VacuumControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      vacuum,
      'vacuum_details_popup',
      'vacuum_popup_pages',
      'vacuum_popup_primary',
      'vacuum_popup_locate',
    ),
    'lawn mower': (
      (e) => LawnMowerControlPopup(
            title: 'Mower',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: LawnMowerControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      mower,
      'lawn_mower_details_popup',
      'lawn_mower_popup_pages',
      'lawn_mower_popup_primary',
      'lawn_mower_popup_current_zone',
    ),
    'climate': (
      (e) => ClimateControlPopup(
            title: 'Thermostat',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: ClimateControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      climate,
      'climate_details_popup',
      'climate_popup_pages',
      'climate_popup_target_plus',
      'climate_popup_fan_0',
    ),
    'remote_light': (
      (e) => RemoteLightDetailsPopup(
            title: 'Lamp',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: RemoteLightControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      const HaEntityState(
        entityId: 'light.l',
        name: 'Lamp',
        state: 'on',
        controllable: true,
        capabilities: {'turn_on', 'turn_off', 'brightness', 'color_temp'},
        attributes: {'brightness': 128, 'color_temp_kelvin': 3500, 'min_color_temp_kelvin': 2000, 'max_color_temp_kelvin': 6500},
      ),
      'remote_light_details_popup',
      'light_popup_pageview',
      'light_popup_brightness_page',
      'light_popup_color_temp_page',
    ),
    'cover': (
      (e) => CoverDetailsPopup(
            title: 'Blind',
            entity: e,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: CoverControls.forHaEntity(e, dispatch: (_, __) {}),
          ),
      const HaEntityState(
        entityId: 'cover.c',
        name: 'Blind',
        state: 'open',
        controllable: true,
        capabilities: {'open', 'close', 'set_position', 'set_tilt_position'},
        attributes: {'current_position': 50, 'current_tilt_position': 50},
      ),
      'cover_details_popup',
      'cover_popup_pageview',
      'cover_popup_main_page',
      'cover_popup_tilt_page',
    ),
    'todo': (
      (e) => TodoDetailsPopup(
            title: 'Tasks',
            entity: e,
          ),
      const HaEntityState(
        entityId: 'todo.t',
        name: 'Tasks',
        state: '1',
        attributes: {
          'items': [
            {'uid': '1', 'summary': 'Buy milk', 'done': false},
            {'uid': '2', 'summary': 'Walk dog', 'done': true},
          ],
        },
      ),
      'todo_details_popup',
      'todo_popup_pages',
      'todo_page_open',
      'todo_page_done',
    ),
  };

  // The popup is pushed as a route, as a card pushes it, over a page that is not it.
  Future<Rect> open(WidgetTester tester, Widget popup) async {
    tester.view.physicalSize = const Size(170, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(home: const Scaffold(body: SizedBox.expand())));
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => popup));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    return tester.getRect(find.byType(Navigator).last);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  for (final entry in popups.entries) {
    final (build, entity, popupKey, pagesKey, firstPageKey, lastPageKey) = entry.value;

    testWidgets('${entry.key}: the pages reach from edge to edge of the popup', (tester) async {
      final screen = await open(tester, build(entity));
      final pages = tester.getRect(find.byKey(Key(pagesKey)));
      expect(pages.left, screen.left);
      expect(pages.right, screen.right);
      expect(find.byKey(Key(firstPageKey)), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('${entry.key}: a swipe from the very edge of the screen changes page, and so does one from the title',
        (tester) async {
      final screen = await open(tester, build(entity));
      // Right edge to the left: the next page.
      await tester.flingFrom(Offset(screen.right - 2, screen.center.dy), const Offset(-120, 0), 1200);
      await settle(tester);
      expect(find.byKey(Key(firstPageKey)), findsNothing, reason: 'moved on from the first page');
      // Left edge to the right: back.
      await tester.flingFrom(Offset(screen.left + 2, screen.center.dy), const Offset(120, 0), 1200);
      await settle(tester);
      expect(find.byKey(Key(firstPageKey)), findsOneWidget, reason: 'back on the first page');
      // From the title row, which is not on a page.
      await tester.flingFrom(Offset(screen.center.dx, screen.top + 24), const Offset(-120, 0), 1200);
      await settle(tester);
      expect(find.byKey(Key(firstPageKey)), findsNothing, reason: 'a swipe from the title row steps too');
      expect(tester.takeException(), isNull);
    });

    testWidgets('${entry.key}: the backdrop follows the finger with its page', (tester) async {
      final screen = await open(tester, build(entity));
      final before = tester.getRect(find.byKey(Key(firstPageKey))).left;
      final gesture = await tester.startGesture(Offset(screen.center.dx, screen.center.dy));
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      expect(tester.getRect(find.byKey(Key(firstPageKey))).left, lessThan(before - 30),
          reason: 'the page, with its backdrop, moves while the finger is down');
      await gesture.up();
      await settle(tester);
    });

    testWidgets('${entry.key}: swipe up closes it; swipe down brings the notification area without closing it', (tester) async {
      var notifications = 0;
      PopupNavigation.openNotifications = () => notifications++;
      addTearDown(() => PopupNavigation.openNotifications = null);

      var screen = await open(tester, build(entity));
      await tester.flingFrom(Offset(screen.center.dx, screen.bottom - 30), const Offset(0, -150), 1200);
      await settle(tester);
      expect(find.byKey(Key(popupKey)), findsNothing, reason: 'swipe up closed it');
      expect(notifications, 0);

      screen = await open(tester, build(entity));
      await tester.flingFrom(Offset(screen.right - 2, screen.top + 40), const Offset(0, 150), 1200);
      await settle(tester);
      expect(find.byKey(Key(popupKey)), findsOneWidget, reason: 'swipe down keeps the popup open');
      expect(notifications, 1, reason: 'and asked for the notification area');
      expect(tester.takeException(), isNull);
    });

    testWidgets('${entry.key}: the pages have no end: right from the first goes to the last, and on from the last to the first',
        (tester) async {
      final screen = await open(tester, build(entity));
      final swipeRight = Offset(screen.left + 20, screen.center.dy);
      // Back from the first page: the last one, not a stop.
      await tester.flingFrom(swipeRight, const Offset(120, 0), 1200);
      await settle(tester);
      expect(find.byKey(Key(firstPageKey)), findsNothing, reason: 'left the first page');
      expect(find.byKey(Key(lastPageKey)), findsOneWidget, reason: 'and is on the last');
      // On from the last page: the first again.
      await tester.flingFrom(Offset(screen.right - 20, screen.center.dy), const Offset(-120, 0), 1200);
      await settle(tester);
      expect(find.byKey(Key(firstPageKey)), findsOneWidget, reason: 'round to the first');
      // prev and next from the web console go round as well.
      expect(PopupNavigation.handleStep(-1), isTrue);
      await settle(tester);
      expect(find.byKey(Key(lastPageKey)), findsOneWidget, reason: 'prev from the first');
      expect(PopupNavigation.handleStep(1), isTrue);
      await settle(tester);
      expect(find.byKey(Key(firstPageKey)), findsOneWidget, reason: 'next from the last');
      expect(tester.takeException(), isNull);
    });
  }

  // A read-only popup has one page, and still answers up and down.
  testWidgets('a read-only popup: swipe up closes it; swipe down brings the notification area without closing it', (tester) async {
    var notifications = 0;
    PopupNavigation.openNotifications = () => notifications++;
    addTearDown(() => PopupNavigation.openNotifications = null);
    final readOnly = HaEntityState(
      entityId: 'climate.c',
      name: 'Thermostat',
      state: 'cool',
      unit: '°C',
      attributes: const {'current_temperature': 22, 'temperature': 21},
    );
    Widget popup() => ClimateDetailsPopup(title: 'Thermostat', entity: readOnly, accentColor: Colors.white, hasCustomAccent: false);

    var screen = await open(tester, popup());
    await tester.flingFrom(Offset(screen.center.dx, screen.bottom - 30), const Offset(0, -150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('climate_details_popup')), findsNothing);
    expect(notifications, 0);

    screen = await open(tester, popup());
    await tester.flingFrom(Offset(screen.right - 2, screen.top + 40), const Offset(0, 150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('climate_details_popup')), findsOneWidget);
    expect(notifications, 1);
    expect(tester.takeException(), isNull);
  });

  final singlePagePopups = <String, (Widget Function(), String)>{
    'camera': (
      () => CameraDetailsPopup(
            title: 'Camera',
            entity: const HaEntityState(entityId: 'camera.c', name: 'Camera', state: 'idle'),
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'camera_details_popup',
    ),
    'person': (
      () => PersonDetailsPopup(
            title: 'Alice',
            entity: const HaEntityState(entityId: 'person.a', name: 'Alice', state: 'home'),
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'person_details_popup',
    ),
    'air_quality': (
      () => AirQualityDetailsPopup(
            title: 'Air',
            entity: const HaEntityState(entityId: 'air_quality.a', name: 'Air', state: '12', unit: 'µg/m³'),
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'air_quality_details_popup',
    ),
    'switch': (
      () => SwitchDetailsPopup(
            title: 'Switch',
            entity: const HaEntityState(entityId: 'switch.s', name: 'Switch', state: 'on', controllable: true),
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: const SwitchControls(capabilities: SwitchCapabilities({'toggle'})),
          ),
      'switch_details_popup',
    ),
    'trigger': (
      () => TriggerDetailsPopup(
            title: 'Scene',
            entity: const HaEntityState(entityId: 'scene.s', name: 'Scene', state: 'scening', controllable: true),
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: const TriggerControls(),
          ),
      'trigger_details_popup',
    ),
    'media_player': (
      () => MediaPlayerDetailsPopup(
            title: 'Speaker',
            entity: const HaEntityState(entityId: 'media_player.m', name: 'Speaker', state: 'playing', controllable: true),
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'media_player_details_popup',
    ),
    'vacuum': (
      () => VacuumDetailsPopup(
            title: 'Vacuum',
            entity: vacuum,
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'vacuum_details_popup',
    ),
    'lawn_mower': (
      () => LawnMowerDetailsPopup(
            title: 'Mower',
            entity: mower,
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'lawn_mower_details_popup',
    ),
    'humidifier': (
      () => HumidifierDetailsPopup(
            title: 'Humidifier',
            entity: humidifier,
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'humidifier_details_popup',
    ),
    'water_heater': (
      () => WaterHeaterDetailsPopup(
            title: 'Tank',
            entity: waterHeater,
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
      'water_heater_details_popup',
    ),
    'valve': (
      () => ValveDetailsPopup(
            title: 'Valve',
            entity: const HaEntityState(entityId: 'valve.v', name: 'Valve', state: 'open', controllable: true),
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: ValveControls.forHaEntity(
              const HaEntityState(entityId: 'valve.v', name: 'Valve', state: 'open', controllable: true),
              dispatch: (_, __) {},
            ),
          ),
      'valve_details_popup',
    ),
  };

  for (final entry in singlePagePopups.entries) {
    final (build, popupKey) = entry.value;
    testWidgets('${entry.key} (single-page): swipe up closes it; swipe down brings notifications without closing it', (tester) async {
      var notifications = 0;
      PopupNavigation.openNotifications = () => notifications++;
      addTearDown(() => PopupNavigation.openNotifications = null);

      var screen = await open(tester, build());
      expect(find.byKey(Key(popupKey)), findsOneWidget);
      await tester.flingFrom(Offset(screen.center.dx, screen.bottom - 30), const Offset(0, -150), 1200);
      await settle(tester);
      expect(find.byKey(Key(popupKey)), findsNothing, reason: 'swipe up closed it');
      expect(notifications, 0);

      screen = await open(tester, build());
      expect(find.byKey(Key(popupKey)), findsOneWidget);
      await tester.flingFrom(Offset(screen.right - 2, screen.top + 40), const Offset(0, 150), 1200);
      await settle(tester);
      expect(find.byKey(Key(popupKey)), findsOneWidget, reason: 'swipe down keeps the popup open');
      expect(notifications, 1, reason: 'and asked for the notification area');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('calendar: edge-to-edge looping pages, swipe up closes, swipe down brings notifications', (tester) async {
    var notifications = 0;
    PopupNavigation.openNotifications = () => notifications++;
    addTearDown(() => PopupNavigation.openNotifications = null);

    final cal = HaEntityState(
      entityId: 'calendar.c',
      name: 'Cal',
      state: 'on',
      attributes: const {
        'events': [
          {'summary': 'Standup', 'start': '2026-12-09T09:00:00', 'end': '2026-12-09T09:30:00'},
          {'summary': 'Lunch', 'start': '2026-12-09T12:00:00', 'end': '2026-12-09T13:00:00'},
        ],
      },
    );
    Widget build() => CalendarDetailsPopup(title: 'Cal', entity: cal, clock: () => DateTime(2026, 12, 9, 8));

    final screen = await open(tester, build());
    final pages = tester.getRect(find.byKey(const Key('calendar_popup_pages')));
    expect(pages.left, screen.left);
    expect(pages.right, screen.right);
    expect(find.text('Standup'), findsOneWidget);

    await tester.flingFrom(Offset(screen.left + 2, screen.center.dy), const Offset(120, 0), 1200);
    await settle(tester);
    expect(find.text('Lunch'), findsOneWidget, reason: 'looped back to last event');

    await tester.flingFrom(Offset(screen.right - 2, screen.top + 40), const Offset(0, 150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('calendar_details_popup')), findsOneWidget);
    expect(notifications, 1);

    await tester.flingFrom(Offset(screen.center.dx, screen.bottom - 30), const Offset(0, -150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('calendar_details_popup')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('weather: edge-to-edge looping pages, swipe up closes, swipe down brings notifications', (tester) async {
    var notifications = 0;
    PopupNavigation.openNotifications = () => notifications++;
    addTearDown(() => PopupNavigation.openNotifications = null);

    const w = HaEntityState(entityId: 'weather.w', name: 'Home', state: 'sunny', unit: '°C', attributes: {'temperature': 21});
    final fc = [
      {'datetime': '2026-12-10T12:00:00', 'condition': 'rainy', 'temperature': 15},
    ];
    Widget build() => WeatherForecastPopup(entity: w, forecast: fc, initialPage: 0, accentColor: Colors.white, hasCustomAccent: false);

    final screen = await open(tester, build());
    final pages = tester.getRect(find.byKey(const Key('weather_popup_pages')));
    expect(pages.left, screen.left);
    expect(pages.right, screen.right);
    expect(find.text('1/2'), findsOneWidget);

    await tester.flingFrom(Offset(screen.left + 2, screen.center.dy), const Offset(120, 0), 1200);
    await settle(tester);
    expect(find.text('2/2'), findsOneWidget, reason: 'looped back from first to last');

    await tester.flingFrom(Offset(screen.right - 2, screen.top + 40), const Offset(0, 150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('weather_forecast_popup')), findsOneWidget);
    expect(notifications, 1);

    await tester.flingFrom(Offset(screen.center.dx, screen.bottom - 30), const Offset(0, -150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('weather_forecast_popup')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('media_player: edge-to-edge looping pages, swipe up closes, swipe down brings notifications', (tester) async {
    var notifications = 0;
    PopupNavigation.openNotifications = () => notifications++;
    addTearDown(() => PopupNavigation.openNotifications = null);

    const mp = HaEntityState(
      entityId: 'media_player.m',
      name: 'Speaker',
      state: 'playing',
      controllable: true,
      capabilities: {'play', 'pause', 'stop', 'volume_set'},
      attributes: {'volume_level': 0.5, 'media_title': 'Song'},
    );
    Widget build() => MediaPlayerDetailsPopup(
          title: 'Speaker',
          entity: mp,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: MediaPlayerControls.forHaEntity(mp, dispatch: (_, __) {}),
        );

    final screen = await open(tester, build());
    final pages = tester.getRect(find.byKey(const Key('media_popup_pageview')));
    expect(pages.left, screen.left);
    expect(pages.right, screen.right);
    expect(find.byKey(const Key('media_popup_playback_page')), findsOneWidget);

    // Next -> other -> volume -> playback (full loop).
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('media_popup_other_page')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('media_popup_volume_page')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('media_popup_playback_page')), findsOneWidget);

    await tester.flingFrom(Offset(screen.right - 2, screen.top + 40), const Offset(0, 150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('media_player_details_popup')), findsOneWidget);
    expect(notifications, 1);

    await tester.flingFrom(Offset(screen.center.dx, screen.bottom - 30), const Offset(0, -150), 1200);
    await settle(tester);
    expect(find.byKey(const Key('media_player_details_popup')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

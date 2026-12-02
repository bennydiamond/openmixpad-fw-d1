import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/air_quality_widget.dart';
import 'package:mixpad_flutter_gui/widgets/calendar_widget.dart';
import 'package:mixpad_flutter_gui/widgets/light_widget.dart';
import 'package:mixpad_flutter_gui/widgets/media_player_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/todo_widget.dart';
import 'package:mixpad_flutter_gui/widgets/weather_widget.dart';

void main() {
  testWidgets('PopupNavigation cycles RemoteLightDetailsPopup pages with wrap-around', (tester) async {
    final fullLight = HaEntityState(
      entityId: 'light.rgb',
      state: 'on',
      name: 'RGB',
      controllable: true,
      capabilities: const {'on_off', 'brightness', 'color_temp', 'color', 'effect'},
      attributes: const {
        'brightness': 200,
        'color_temp_kelvin': 4000,
        'effect_list': ['Rainbow', 'Pulse'],
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 320,
          child: RemoteLightDetailsPopup(
            title: 'RGB',
            entity: fullLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            controls: RemoteLightControls.forHaEntity(fullLight, dispatch: (_, __) {}),
          ),
        ),
      ),
    ));

    expect(find.byKey(const Key('light_popup_brightness_page')), findsOneWidget);

    // Step forward: Brightness -> Color Temp -> Color -> Effects -> wrap to Brightness
    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_color_temp_page')), findsOneWidget);

    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_color_page')), findsOneWidget);

    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_effects_page')), findsOneWidget);

    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_brightness_page')), findsOneWidget);

    // Step backward from first page wraps to Effects
    expect(PopupNavigation.handleStep(-1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_effects_page')), findsOneWidget);

    // Unmounting unregisters the popup handler.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    expect(PopupNavigation.handleStep(1), isFalse);
  });

  testWidgets('PopupNavigation cycles MediaPlayerDetailsPopup pages with wrap-around', (tester) async {
    final avr = HaEntityState(
      entityId: 'media_player.avr',
      state: 'playing',
      name: 'AVR',
      controllable: true,
      capabilities: const {'play', 'pause', 'volume_set', 'shuffle_set', 'select_source'},
      attributes: const {
        'volume_level': 0.5,
        'source': 'HDMI 1',
        'source_list': ['HDMI 1', 'HDMI 2'],
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 320,
          child: MediaPlayerDetailsPopup(
            title: 'AVR',
            entity: avr,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: false,
            controls: MediaPlayerControls.forHaEntity(avr, dispatch: (_, __) {}),
          ),
        ),
      ),
    ));

    // Opens on Playback page (index 1 when Volume is index 0)
    expect(find.byKey(const Key('media_popup_playback_page')), findsOneWidget);

    expect(PopupNavigation.handleStep(-1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media_popup_volume_page')), findsOneWidget);

    // Wrapping backward from Volume goes to last page (Source)
    expect(PopupNavigation.handleStep(-1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media_popup_source_page')), findsOneWidget);

    // Wrapping forward from Source goes back to Volume
    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media_popup_volume_page')), findsOneWidget);
  });

  testWidgets('PopupNavigation cycles Todo, Calendar, and Weather popups', (tester) async {
    // 1. TodoDetailsPopup (To do <-> Done)
    final todoEnt = HaEntityState(
      entityId: 'todo.list',
      state: '1',
      name: 'Tasks',
      attributes: const {
        'items': [
          {'summary': 'Buy milk', 'done': false},
          {'summary': 'Walk dog', 'done': true},
        ],
      },
    );
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 170,
        height: 320,
        child: TodoDetailsPopup(
          title: 'Tasks',
          entity: todoEnt,
        ),
      ),
    ));
    expect(find.byKey(const Key('todo_page_open')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('todo_page_done')), findsOneWidget);

    // 2. CalendarDetailsPopup (2 events)
    final calEnt = HaEntityState(
      entityId: 'calendar.home',
      state: 'off',
      name: 'Home',
      attributes: const {
        'events': [
          {'summary': 'Dentist', 'start': '2026-11-28 10:00', 'end': '2026-11-28 11:00', 'all_day': false},
          {'summary': 'Dinner', 'start': '2026-11-28 19:00', 'end': '2026-11-28 20:00', 'all_day': false},
        ],
      },
    );
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 170,
        height: 320,
        child: CalendarDetailsPopup(
          title: 'Home',
          entity: calEnt,
          clock: () => DateTime(2026, 11, 28, 9, 0),
        ),
      ),
    ));
    expect(find.text('Dentist'), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Dinner'), findsOneWidget);

    // 3. WeatherForecastPopup (Now <-> Day 1)
    final weatherEnt = HaEntityState(
      entityId: 'weather.home',
      state: 'sunny',
      name: 'Home',
      unit: '°C',
      attributes: const {
        'temperature': 20,
        'forecast': [
          {'datetime': '2026-11-29T12:00:00', 'condition': 'rainy', 'temperature': 12, 'templow': 6},
        ],
      },
    );
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 170,
        height: 320,
        child: WeatherForecastPopup(
          entity: weatherEnt,
          forecast: const [
            {'datetime': '2026-11-29T12:00:00', 'condition': 'rainy', 'temperature': 12, 'templow': 6},
          ],
          initialPage: 0,
          accentColor: const Color(0xFF38BDF8),
          hasCustomAccent: false,
        ),
      ),
    ));
    expect(find.text('Now'), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Now'), findsNothing);
    expect(PopupNavigation.handleStep(-1), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Now'), findsOneWidget);
  });

  testWidgets('TileSlotPage hides stale HA entities and shows Waiting for HA when disconnected', (tester) async {
    final page = PageConfig(
      id: 'p_disc',
      title: '',
      layout: SlotLayout.widgets,
      slots: [
        SlotConfig(entityId: 'lock.front_door', widgetType: 'ha_control', size: WidgetSize.small),
        SlotConfig(entityId: 'air_quality.office', widgetType: 'ha_sensor', size: WidgetSize.small),
      ],
    );
    final stale = {
      'lock.front_door': HaEntityState(
        entityId: 'lock.front_door',
        name: 'Front Door',
        state: 'locked',
        controllable: true,
        capabilities: const {'lock', 'unlock'},
      ),
      'air_quality.office': HaEntityState(
        entityId: 'air_quality.office',
        name: 'Office Air',
        state: '22',
        attributes: const {'air_quality_index': 22},
      ),
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, haEntities: stale, haConnected: false),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text(t('card.waiting_for_ha')), findsNWidgets(2));
    expect(find.byKey(const Key('lock_card_more_icon')), findsNothing);
  });

  testWidgets('HA disconnect closes both HA control and sensor popups while keeping local popups', (tester) async {
    final aq = HaEntityState(
      entityId: 'air_quality.office',
      name: 'Office Air',
      state: '22',
      attributes: const {'air_quality_index': 22, 'particulate_matter_2_5': 12},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 170,
            height: 320,
            child: AirQualityCard(
              slot: SlotConfig(entityId: 'air_quality.office', widgetType: 'ha_sensor', size: WidgetSize.medium),
              entity: aq,
              accentColor: const Color(0xFF34D399),
              hasCustomAccent: false,
              isUnlisted: false,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('air_quality_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('air_quality_details_popup')), findsOneWidget);

    // Popping HA popup routes closes the sensor popup.
    final ctx = tester.element(find.byKey(const Key('air_quality_details_popup')));
    Navigator.of(ctx).popUntil((route) => route.settings.name != PopupNavigation.haPopupRouteName);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('air_quality_details_popup')), findsNothing);

    // Local openmixpad.* popups are NOT tagged with haPopupRouteName.
    final localCtx = tester.element(find.byType(AirQualityCard));
    PopupNavigation.pushHaPopup(
      localCtx,
      entityId: 'openmixpad.media_player',
      builder: (_) => const SizedBox(key: Key('local_popup')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('local_popup')), findsOneWidget);

    Navigator.of(localCtx).popUntil((route) => route.settings.name != PopupNavigation.haPopupRouteName);
    await tester.pump();
    expect(find.byKey(const Key('local_popup')), findsOneWidget);
  });
}

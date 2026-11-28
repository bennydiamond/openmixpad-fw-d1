import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/calendar_widget.dart';
import 'package:mixpad_flutter_gui/widgets/light_widget.dart';
import 'package:mixpad_flutter_gui/widgets/media_player_widget.dart';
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
}

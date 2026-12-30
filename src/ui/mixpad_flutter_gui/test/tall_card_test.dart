import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/tall_card.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  const longName = 'A name that is long enough for two whole lines and more';

  Widget page(HaEntityState e, {WidgetSize size = WidgetSize.medium, String title = '', bool connected = true}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: TileSlotPage(
                pageConfig: PageConfig(
                  id: 'p',
                  title: title,
                  layout: SlotLayout.widgets,
                  slots: [
                    SlotConfig(
                      entityId: e.entityId,
                      title: longName,
                      // On 3u a light that can be dimmed is a slider, not this layout.
                      widgetType: e.entityId.startsWith('sensor.') || (e.entityId.startsWith('light.') && size == WidgetSize.large)
                          ? 'ha_sensor'
                          : 'ha_control',
                      size: size,
                    ),
                  ],
                ),
                haEntities: {e.entityId: e},
                haConnected: connected,
              ),
            ),
          ),
        ),
      );

  HaEntityState ent(String id, String state, {Map<String, dynamic> attrs = const {}, List<String> caps = const ['toggle']}) =>
      HaEntityState(
        entityId: id,
        name: longName,
        state: state,
        attributes: attrs,
        controllable: true,
        capabilities: caps.toSet(),
        lastChanged: DateTime.now().subtract(const Duration(hours: 3)).toIso8601String(),
      );

  // Each with everything it can show, under a name of two lines: the fullest a card gets.
  final cards = [
    ent('cover.a', 'open', attrs: const {'current_position': 50, 'current_tilt_position': 40}, caps: const ['open', 'close']),
    ent('light.a', 'on', attrs: const {'brightness': 128, 'effect': 'Fireplace'}, caps: const ['on_off', 'brightness', 'effect']),
    ent('lock.a', 'locked', attrs: const {'changed_by': 'Keypad', 'battery_level': 80, 'door_state': 'closed'}, caps: const ['lock', 'unlock']),
    ent('vacuum.a', 'cleaning', attrs: const {'fan_speed': 'turbo'}, caps: const ['start']),
    ent('switch.a', 'on'),
    ent('sensor.a', 'Partly cloudy with a chance of rain'),
    ent('fan.a', 'on', attrs: const {'percentage': 66, 'preset_mode': 'auto', 'direction': 'reverse', 'oscillating': true}),
    ent('humidifier.a', 'on', attrs: const {'current_humidity': 40, 'humidity': 50, 'action': 'humidifying', 'mode': 'eco'}),
    ent('water_heater.a', 'eco', attrs: const {'current_temperature': 48.5, 'temperature': 55}),
    ent('valve.a', 'open', attrs: const {'current_position': 30, 'reports_position': true}, caps: const ['open', 'close', 'set_position']),
    ent('person.a', 'home', attrs: const {'battery_level': 42}),
    ent('media_player.a', 'playing', attrs: const {'media_title': 'Blue in Green', 'media_artist': 'Miles Davis'}),
    ent('timer.a', 'active', attrs: const {'duration': '0:10:00', 'remaining': '0:05:00'}),
    ent('calendar.a', 'off'),
    ent('alarm_control_panel.a', 'disarmed', attrs: const {'changed_by': 'Alice'}),
  ];

  testWidgets('every 2u and 3u card fits, with and without a page title and Home Assistant', (tester) async {
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      for (final e in cards) {
        for (final title in ['', 'Living room']) {
          for (final connected in [true, false]) {
            await tester.pumpWidget(page(e, size: size, title: title, connected: connected));
            await tester.pump();
            expect(tester.takeException(), isNull, reason: '$size ${e.entityId} "$title" $connected');
            expect(find.byType(TallCardBody), findsOneWidget, reason: '$size ${e.entityId} "$title" $connected');
            expect(find.text(longName), findsOneWidget, reason: '$size ${e.entityId} "$title" $connected');
            expect(tester.getSize(find.text(longName)).width, greaterThan(120), reason: '$size ${e.entityId}');
          }
        }
      }
    }
  });

  group('a value', () {
    Future<void> show(WidgetTester tester, String text) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(child: SizedBox(width: 144, child: TallCardValue(text, color: Colors.white))),
            ),
          ),
        );

    // The test font draws every glyph as wide as its size, so 144 px holds five characters at 26 px and seven at 18.
    testWidgets('stays on one line when it fits, shrunk by up to 20 %', (tester) async {
      await show(tester, '21 °C');
      expect(find.byType(MarqueeText), findsOneWidget);
      expect(tester.getSize(find.text('21 °C')).height, lessThan(31));
    });

    testWidgets('goes on two lines, broken between words, when it does not', (tester) async {
      await show(tester, 'Partly cloudy');
      expect(find.byType(MarqueeText), findsNothing);
      expect(tester.widget<Text>(find.text('Partly cloudy')).style!.fontSize, inInclusiveRange(18, 26));
      expect(tester.getSize(find.text('Partly cloudy')).height, greaterThan(36));
    });

    testWidgets('scrolls when a word is wider than the card', (tester) async {
      await show(tester, 'In communication');
      expect(find.byType(MarqueeText), findsOneWidget);
    });
  });

  test('a line changes colour once the level is behind it; the upper line of a long name later', () {
    const ink = Colors.black;
    expect(tallCardLevelInk(WidgetSize.medium, 0.2, ink), (top: null, title: null, wrappedTitle: null, figure: null, value: ink, detail: ink));
    expect(tallCardLevelInk(WidgetSize.medium, 0.5, ink), (top: null, title: ink, wrappedTitle: null, figure: ink, value: ink, detail: ink));
    expect(tallCardLevelInk(WidgetSize.medium, 0.5, ink, hasDetail: true).title, isNull);
    expect(tallCardLevelInk(WidgetSize.medium, 1, ink), (top: ink, title: ink, wrappedTitle: ink, figure: ink, value: ink, detail: ink));
    // The same line sits lower in the taller card.
    expect(tallCardLevelInk(WidgetSize.large, 0.4, ink).title, ink);
    expect(tallCardLevelInk(WidgetSize.medium, 0.4, ink).title, isNull);
  });
}

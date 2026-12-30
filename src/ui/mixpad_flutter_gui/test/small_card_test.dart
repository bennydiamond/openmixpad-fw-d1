import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/small_card.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  Widget page(List<HaEntityState> entities, {String title = '', bool connected = true}) => MaterialApp(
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
                    for (final e in entities) SlotConfig(entityId: e.entityId, widgetType: e.entityId.startsWith('sensor.') ? 'ha_sensor' : 'ha_control', size: WidgetSize.small),
                  ],
                ),
                haEntities: {for (final e in entities) e.entityId: e},
                haConnected: connected,
              ),
            ),
          ),
        ),
      );

  HaEntityState ent(String id, String state, {Map<String, dynamic> attrs = const {}, List<String> caps = const ['toggle']}) =>
      HaEntityState(
        entityId: id,
        name: 'Name',
        state: state,
        attributes: attrs,
        controllable: true,
        capabilities: caps.toSet(),
      );

  final cards = [
    ent('cover.a', 'open', attrs: const {'current_position': 50}, caps: const ['open', 'close']),
    ent('light.a', 'on', attrs: const {'brightness': 128}, caps: const ['on_off', 'brightness']),
    ent('lock.a', 'locked', caps: const ['lock', 'unlock']),
    ent('vacuum.a', 'cleaning', caps: const ['start']),
    ent('switch.a', 'on'),
    ent('sensor.a', 'Partly cloudy'),
    ent('fan.a', 'on', attrs: const {'percentage': 66}),
    ent('humidifier.a', 'on', attrs: const {'humidity': 50}),
    ent('person.a', 'home'),
    ent('media_player.a', 'playing'),
    ent('camera.a', 'idle'),
    ent('timer.a', 'active', attrs: const {'duration': '0:10:00', 'remaining': '0:05:00'}),
    ent('todo.a', '3'),
    ent('calendar.a', 'off'),
    ent('alarm_control_panel.a', 'disarmed'),
  ];

  testWidgets('every 1u card gives its name the whole width, under the icon', (tester) async {
    for (final e in cards) {
      await tester.pumpWidget(page([e]));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: e.entityId);
      final name = find.descendant(of: find.byType(SmallCardBody), matching: find.byType(MarqueeText)).first;
      // 170 wide, less the page's margin (4), the card's border and its padding (8) on both sides.
      expect(tester.getSize(name).width, greaterThanOrEqualTo(143), reason: e.entityId);
    }
  });

  testWidgets('three 1u cards fit a page with a title, and without Home Assistant', (tester) async {
    for (var i = 0; i + 3 <= cards.length; i += 3) {
      for (final connected in [true, false]) {
        await tester.pumpWidget(page(cards.sublist(i, i + 3), title: 'Living room', connected: connected));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: '$i $connected');
        expect(find.byType(SmallCardBody), findsNWidgets(3), reason: '$i $connected');
      }
    }
  });

  test('a line changes colour once the level is behind it, from the bottom line up', () {
    const ink = Colors.black;
    expect(smallCardLevelInk(0, ink), (top: null, title: null, value: null));
    expect(smallCardLevelInk(0.25, ink), (top: null, title: null, value: ink));
    expect(smallCardLevelInk(0.5, ink), (top: null, title: ink, value: ink));
    expect(smallCardLevelInk(1, ink), (top: ink, title: ink, value: ink));
  });
}

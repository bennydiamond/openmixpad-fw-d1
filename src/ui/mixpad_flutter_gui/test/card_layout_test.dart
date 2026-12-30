import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/card_layout.dart';
import 'package:mixpad_flutter_gui/widgets/small_card.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/tall_card.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  const longName = 'A name that is long enough for two whole lines and more';

  // One transparent pixel.
  final picture = File('${Directory.systemTemp.createTempSync('card_layout').path}/p.png')
    ..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='));
  tearDownAll(() => picture.parent.deleteSync(recursive: true));

  Widget page(HaEntityState e, WidgetSize size, CardLayout layout, {String title = '', String name = longName, bool connected = true}) => MaterialApp(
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
                      title: name,
                      layout: layout,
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

  HaEntityState ent(String id, String state,
          {Map<String, dynamic> attrs = const {}, List<String> caps = const ['toggle'], String unit = '', String? picturePath}) =>
      HaEntityState(
        entityId: id,
        name: longName,
        state: state,
        unit: unit,
        attributes: attrs,
        controllable: true,
        capabilities: caps.toSet(),
        picturePath: picturePath,
        lastChanged: DateTime.now().subtract(const Duration(hours: 3)).toIso8601String(),
      );

  final cover = ent('cover.a', 'open', attrs: const {'current_position': 50, 'current_tilt_position': 40}, caps: const ['open', 'close']);
  final lock = ent('lock.a', 'locked',
      attrs: const {'changed_by': 'Keypad', 'battery_level': 80, 'door_state': 'closed'}, caps: const ['lock', 'unlock']);
  final temperature = ent('sensor.t', '21.5', unit: '°C', attrs: const {'device_class': 'temperature'});
  final cards = [
    cover,
    lock,
    temperature,
    ent('light.a', 'on', attrs: const {'brightness': 128, 'effect': 'Fireplace'}, caps: const ['on_off', 'brightness', 'effect']),
    ent('vacuum.a', 'cleaning', attrs: const {'fan_speed': 'turbo'}, caps: const ['start']),
    ent('switch.a', 'on'),
    ent('sensor.a', 'Partly cloudy with a chance of rain'),
    ent('sensor.d', '2026-12-30T18:00:00+00:00', attrs: const {'device_class': 'timestamp'}),
    ent('fan.a', 'on', attrs: const {'percentage': 66, 'preset_mode': 'auto', 'direction': 'reverse', 'oscillating': true}),
    ent('humidifier.a', 'on', attrs: const {'current_humidity': 40, 'humidity': 50, 'action': 'humidifying', 'mode': 'eco'}),
    ent('water_heater.a', 'eco', attrs: const {'current_temperature': 48.5, 'temperature': 55}),
    ent('valve.a', 'open', attrs: const {'current_position': 30, 'reports_position': true}, caps: const ['open', 'close', 'set_position']),
    ent('air_quality.a', '12', attrs: const {'particulate_matter_2_5': 12, 'particulate_matter_10': 20, 'carbon_dioxide': 800, 'ozone': 30, 'nitrogen_dioxide': 5, 'sulphur_dioxide': 2}),
    ent('person.a', 'home', attrs: const {'battery_level': 42}),
    ent('person.b', 'home', attrs: const {'battery_level': 42}, picturePath: picture.path),
    ent('media_player.a', 'playing', attrs: const {'media_title': 'Blue in Green', 'media_artist': 'Miles Davis'}),
    ent('media_player.b', 'playing',
        attrs: const {'media_title': 'Blue in Green', 'media_artist': 'Miles Davis', 'media_duration': 300, 'media_position': 100},
        picturePath: picture.path),
    ent('timer.a', 'active', attrs: const {'duration': '0:10:00', 'remaining': '0:05:00'}),
    ent('calendar.a', 'on', attrs: {
      'events': [
        for (var i = 1; i < 3; i++)
          {
            'summary': 'Dentist appointment downtown',
            'location': 'Main street',
            'start': DateTime.now().add(Duration(days: i)).toIso8601String(),
            'end': DateTime.now().add(Duration(days: i, hours: 1)).toIso8601String(),
          },
      ],
    }),
    ent('alarm_control_panel.a', 'disarmed', attrs: const {'changed_by': 'Alice'}),
  ];

  for (final size in WidgetSize.values) {
    testWidgets('every ${size.name} card fits in every layout, with and without a page title', (tester) async {
      for (final layout in CardLayout.ofSize[size]!) {
        for (final e in cards) {
          for (final title in ['', 'Living room']) {
            for (final connected in [true, false]) {
              await tester.pumpWidget(page(e, size, layout, title: title, connected: connected));
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$layout ${e.entityId} "$title" $connected');
              expect(find.byType(size == WidgetSize.small ? SmallCardBody : TallCardBody), findsOneWidget);
            }
          }
        }
      }
    });
  }

  test('a layout is read and written by name, and only for a size that has it', () {
    SlotConfig slot(String size, String? layout) => SlotConfig.fromJson({'entity_id': 'sensor.a', 'size': size, 'layout': layout});
    expect(slot('small', 'row').layout, CardLayout.row);
    expect(slot('small', 'row').toJson()['layout'], 'row');
    expect(slot('large', 'row').layout, CardLayout.automatic);
    expect(slot('small', null).layout, CardLayout.automatic);
    expect(slot('small', '').toJson().containsKey('layout'), isFalse);
  });

  group('1u', () {
    testWidgets('only a big number card has the level beside the icon', (tester) async {
      for (final layout in [CardLayout.row, CardLayout.centered, CardLayout.left, CardLayout.behind]) {
        await tester.pumpWidget(page(cover, WidgetSize.small, layout));
        expect(find.textContaining(' • 50%'), findsOneWidget, reason: '$layout');
      }
      await tester.pumpWidget(page(cover, WidgetSize.small, CardLayout.bigNumber));
      expect(find.text('50%'), findsOneWidget);
    });

    testWidgets('a number that fits is a big number, a longer value or a word is not', (tester) async {
      double sizeOf(String text) => tester.widget<Text>(find.text(text)).style!.fontSize!;
      // The test font draws every glyph as wide as its size: 102 px hold four at 25 px.
      await tester.pumpWidget(page(ent('sensor.a', '21', unit: '°'), WidgetSize.small, CardLayout.bigNumber));
      expect(sizeOf('21 °'), 30);
      await tester.pumpWidget(page(ent('sensor.a', '1013.2', unit: 'hPa'), WidgetSize.small, CardLayout.bigNumber));
      expect(sizeOf('1013.2 hPa'), 18);
      await tester.pumpWidget(page(ent('sensor.a', 'Dry'), WidgetSize.small, CardLayout.bigNumber));
      expect(sizeOf('Dry'), 18);
    });

    testWidgets('in a row the text is beside the icon, else it has the whole width', (tester) async {
      await tester.pumpWidget(page(lock, WidgetSize.small, CardLayout.row));
      final row = tester.getRect(find.byType(LightIcon));
      expect(tester.getRect(find.text(longName)).left, greaterThan(row.right));
      await tester.pumpWidget(page(lock, WidgetSize.small, CardLayout.centered, name: 'Door'));
      final card = tester.getRect(find.byType(SmallCardBody));
      expect(tester.getCenter(find.byType(LightIcon)).dx, closeTo(card.center.dx, 0.5));
    });
  });

  group('behind the text', () {
    testWidgets('the icon is faint and overlaps nothing of the layout', (tester) async {
      for (final size in WidgetSize.values) {
        await tester.pumpWidget(page(lock, size, CardLayout.behind, name: 'Door'));
        final body = tester.getRect(find.byType(size == WidgetSize.small ? SmallCardBody : TallCardBody));
        final icon = find.byType(LightIcon);
        expect(IconTheme.of(tester.element(icon)).opacity, kBehindIconOpacity);
        expect(tester.getSize(icon).height, greaterThan(body.width * 0.45));
        expect(tester.getRect(find.text('Door')).left, body.left);
      }
    });

    testWidgets('a picture fills the card up to its outline', (tester) async {
      for (final size in WidgetSize.values) {
        await tester.pumpWidget(page(cards.firstWhere((e) => e.entityId == 'media_player.b'), size, CardLayout.behind));
        final card = tester.getRect(find.byKey(const Key('media_player_card')));
        expect(tester.getRect(find.byKey(const Key('media_art'))), card.deflate(1), reason: '$size');
        expect(find.byKey(const Key('media_card_progress')), findsOneWidget, reason: '$size');
      }
    });
  });

  testWidgets('the details table names each detail', (tester) async {
    await tester.pumpWidget(page(lock, WidgetSize.large, CardLayout.table));
    for (final text in ['By', 'Keypad', 'Battery', '80%', 'Door']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    await tester.pumpWidget(page(cover, WidgetSize.large, CardLayout.table));
    expect(find.text('Tilt'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
  });

  testWidgets('a layout without room beside the icon keeps those facts, as lines', (tester) async {
    for (final layout in [CardLayout.centered, CardLayout.centeredTall, CardLayout.giant, CardLayout.behind]) {
      await tester.pumpWidget(page(lock, WidgetSize.medium, layout));
      expect(find.widgetWithText(TallCardDetail, 'Keypad'), findsOneWidget, reason: '$layout');
    }
  });

  test('the text in the middle of a card changes colour later than the text at its bottom', () {
    const ink = Colors.black;
    expect(smallCardLevelInk(0.4, ink).title, ink);
    expect(smallCardLevelInk(0.4, ink, layout: CardLayout.behind).title, isNull);
    expect(tallCardLevelInk(WidgetSize.medium, 0.12, ink).value, ink);
    expect(tallCardLevelInk(WidgetSize.medium, 0.12, ink, layout: CardLayout.centered).value, isNull);
    for (final layout in CardLayout.ofSize[WidgetSize.medium]!) {
      expect(tallCardLevelInk(WidgetSize.medium, 1, ink, layout: layout).wrappedTitle, ink, reason: '$layout');
      expect(tallCardLevelInk(WidgetSize.medium, 0, ink, layout: layout).value, isNull, reason: '$layout');
    }
  });
}

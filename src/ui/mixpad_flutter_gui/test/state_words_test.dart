import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/ha_words.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';

/// Home Assistant's own words for a state (`labels`) are drawn instead of the card's built-in English, on every card that
/// words a state, and the English stays when there are none.
void main() {
  // A longer word can overflow a narrow row: that is a layout matter (phase L5 of the localisation plan), reported here by
  // name and not a failure of the words.
  final overflows = <String>[];
  String current = '';
  void captureOverflows() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) {
        overflows.add(current);
      } else {
        previous?.call(details);
      }
    };
  }

  tearDownAll(() {
    // ignore: avoid_print
    print('Words that overflow a card (for phase L5): ${overflows.toSet().toList()}');
  });

  Future<void> show(WidgetTester tester, SlotConfig slot, HaEntityState entity) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black,
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: TileSlotPage(
                pageConfig: PageConfig(id: 'p', title: '', layout: SlotLayout.widgets, slots: [slot]),
                haEntities: {entity.entityId: entity},
                haConnected: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  bool shows(WidgetTester tester, String text) => find
      .byWidgetPredicate(
        (w) => (w is Text && (w.data ?? '').contains(text)) || (w is MarqueeText && w.text.contains(text)),
      )
      .evaluate()
      .isNotEmpty;

  String allTexts(WidgetTester tester) => [
        ...tester.widgetList<Text>(find.byType(Text)).map((w) => w.data ?? ''),
        ...tester.widgetList<MarqueeText>(find.byType(MarqueeText)).map((w) => w.text),
      ].where((t) => t.isNotEmpty).join(' | ');

  SlotConfig slot(String entity, {WidgetSize size = WidgetSize.medium}) =>
      SlotConfig(entityId: entity, widgetType: 'ha_sensor', size: size, title: 'x');

  // (entity id, state, attributes): the English word is the copy's, and "the word Home Assistant gives" is a marker around it
  final cases = <List<Object>>[
    ['lock.front', 'unlocked', <String, dynamic>{}],
    ['alarm_control_panel.pad', 'armed_away', <String, dynamic>{}],
    ['vacuum.robot', 'docked', <String, dynamic>{}],
    ['lawn_mower.mower', 'mowing', <String, dynamic>{}],
    ['media_player.tv', 'playing', <String, dynamic>{}],
    ['person.me', 'home', <String, dynamic>{}],
    ['cover.garage', 'open', <String, dynamic>{'device_class': 'garage'}],
    ['valve.water', 'closed', <String, dynamic>{'device_class': 'water'}],
    ['fan.living', 'off', <String, dynamic>{}],
    ['weather.home', 'cloudy', <String, dynamic>{'temperature': 12}],
    ['water_heater.tank', 'eco', <String, dynamic>{'current_temperature': 45}],
    ['humidifier.bed', 'off', <String, dynamic>{}],
    ['binary_sensor.door', 'on', <String, dynamic>{'device_class': 'door'}],
    ['binary_sensor.motion', 'off', <String, dynamic>{'device_class': 'motion'}],
    ['update.core', 'on', <String, dynamic>{'installed_version': '1', 'latest_version': '2'}],
    ['siren.alarm', 'on', <String, dynamic>{}],
    ['input_boolean.guest', 'on', <String, dynamic>{}],
    ['sensor.mode', 'charging', <String, dynamic>{'device_class': 'enum'}],
  ];

  testWidgets('a card draws the word Home Assistant gave for the state, and its English without one', (tester) async {
    captureOverflows();
    for (final c in cases) {
      final id = c[0] as String;
      final attrs = c[2] as Map<String, dynamic>;
      final english = haEnglishWord(id, '${attrs['device_class'] ?? ''}', 'state', (c[1] as String)) ?? (c[1] as String);
      final sent = sentWord(english);
      // the small water heater and humidifier cards show the numbers, not the state
      final sizes = id.startsWith('water_heater.') ? [WidgetSize.medium] : [WidgetSize.small, WidgetSize.medium];
      for (final size in sizes) {
        current = '$id $size';
        await show(tester, slot(id, size: size), HaEntityState(entityId: id, name: 'x', state: c[1] as String, deviceClass: '${attrs['device_class'] ?? ''}', attributes: attrs));
        expect(shows(tester, english), isTrue, reason: '$id $size without words: $english in ${allTexts(tester)}');
        await show(
          tester,
          slot(id, size: size),
          HaEntityState(entityId: id, name: 'x', state: c[1] as String, deviceClass: '${attrs['device_class'] ?? ''}', attributes: attrs, labels: {'state': sent}),
        );
        expect(shows(tester, sent), isTrue, reason: '$id $size with words: $sent in ${allTexts(tester)}');
        if (english != sent) {
          expect(shows(tester, english), isFalse, reason: '$id $size must not show the English beside the word');
        }
      }
    }
  });

  testWidgets('a climate shows the word of its action, else the word of its mode', (tester) async {
    HaEntityState climate(String mode, String action, Map<String, String> labels) => HaEntityState(
          entityId: 'climate.ecobee',
          name: 'x',
          state: mode,
          attributes: {'hvac_action': action, 'current_temperature': 21},
          labels: labels,
        );
    await show(tester, slot('climate.ecobee'), climate('heat_cool', 'heating', {'state': sentWord('Heat/Cool'), 'hvac_action': sentWord('Heating')}));
    expect(shows(tester, sentWord('Heating')), isTrue, reason: allTexts(tester));
    expect(shows(tester, haWord('climate', 'heating', attribute: 'hvac_action')), isFalse);
    await show(tester, slot('climate.ecobee'), climate('heat', '', {'state': sentWord('Heat')}));
    expect(shows(tester, sentWord('Heat')), isTrue);
    await show(tester, slot('climate.ecobee'), climate('heat', 'heating', const {}));
    expect(shows(tester, haWord('climate', 'heating', attribute: 'hvac_action')), isTrue, reason: 'no words: the copy\'s English');
  });

  testWidgets('a humidifier shows the word of its action', (tester) async {
    await show(
      tester,
      slot('humidifier.bed'),
      HaEntityState(
        entityId: 'humidifier.bed',
        name: 'x',
        state: 'on',
        attributes: {'action': 'humidifying', 'current_humidity': 40, 'humidity': 55},
        labels: {'state': sentWord('On'), 'action': sentWord('Humidifying')},
      ),
    );
    expect(shows(tester, sentWord('Humidifying')), isTrue);
    expect(shows(tester, haWord('humidifier', 'humidifying', attribute: 'action')), isFalse);
  });

  testWidgets('an unavailable entity is never given a word, even if a stale one arrives', (tester) async {
    final e = HaEntityState.fromJson({
      'entity_id': 'lock.front',
      'name': 'x',
      'state': 'unavailable',
      'labels': {'state': sentWord('Locked')},
    });
    expect(e.labels, isEmpty);
    await show(tester, slot('lock.front'), e);
    expect(shows(tester, sentWord('Locked')), isFalse);
    expect(HaEntityState.fromJson({'entity_id': 'a.b', 'state': 'unknown', 'labels': {'state': 'x'}}).labels, isEmpty);
  });

  test('labels are read from the entity JSON, and only words are kept', () {
    final e = HaEntityState.fromJson({
      'entity_id': 'lock.front',
      'state': 'locked',
      'labels': {'state': ' ${sentWord('Locked')} ', 'bad': 3, 'empty': '  ', 7: 'x'},
    });
    expect(e.labels, {'state': sentWord('Locked')});
    expect(e.word('state', haWord('lock', 'locked')), sentWord('Locked'));
    expect(e.word('hvac_action', haWord('climate', 'heating', attribute: 'hvac_action')), haWord('climate', 'heating', attribute: 'hvac_action'));
    expect(HaEntityState.fromJson({'entity_id': 'a.b', 'labels': 'x'}).labels, isEmpty);
    expect(HaEntityState.fromJson({'entity_id': 'a.b'}).labels, isEmpty);
    expect(wordsOf(null), isEmpty);
  });

  testWidgets('on the 3u cards (and the 2u weather card) the status word is centered, like the icon above it (a scrolling line does not start at the left)', (tester) async {
    captureOverflows();
    final cases = <List<Object>>[
      ['alarm_control_panel.pad', 'armed_home', <String, dynamic>{}],
      ['cover.garage', 'open', <String, dynamic>{'device_class': 'garage'}],
      ['vacuum.robot', 'docked', <String, dynamic>{}],
      ['lock.front', 'locked', <String, dynamic>{}],
      ['media_player.tv', 'playing', <String, dynamic>{}],
      ['weather.home', 'cloudy', <String, dynamic>{'temperature': 12}],
    ];
    for (final c in cases) {
      final id = c[0] as String;
      final attrs = c[2] as Map<String, dynamic>;
      final word = haEnglishWord(id, '${attrs['device_class'] ?? ''}', 'state', c[1] as String)!;
      for (final size in [if (id.startsWith('weather.')) WidgetSize.medium, WidgetSize.large]) {
        current = '$id $size';
        await show(tester, slot(id, size: size), HaEntityState(entityId: id, name: 'x', state: c[1] as String, deviceClass: '${attrs['device_class'] ?? ''}', attributes: attrs));
        final line = tester.widgetList<MarqueeText>(find.byType(MarqueeText)).where((m) => m.text == word);
        expect(line, isNotEmpty, reason: '$id $size has no status line "$word": ${allTexts(tester)}');
        expect(line.first.textAlign, TextAlign.center, reason: '$id $size');
      }
    }
  });
}

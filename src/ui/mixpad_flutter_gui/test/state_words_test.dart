import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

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
      SlotConfig(entityId: entity, widgetType: 'sensor', size: size, title: 'x');

  // (entity id, state, attributes, built-in English, the word Home Assistant gives)
  final cases = <List<Object>>[
    ['lock.front', 'unlocked', <String, dynamic>{}, 'Unlocked', 'Déverrouillé'],
    ['alarm_control_panel.pad', 'armed_away', <String, dynamic>{}, 'Armed Away', 'Armé absent'],
    ['vacuum.robot', 'docked', <String, dynamic>{}, 'Docked', 'À la base'],
    ['lawn_mower.mower', 'mowing', <String, dynamic>{}, 'Mowing', 'Tonte'],
    ['media_player.tv', 'playing', <String, dynamic>{}, 'Playing', 'Lecture'],
    ['person.me', 'home', <String, dynamic>{}, 'Home', 'Maison'],
    ['cover.garage', 'open', <String, dynamic>{'device_class': 'garage'}, 'Open', 'Ouvert'],
    ['valve.water', 'closed', <String, dynamic>{'device_class': 'water'}, 'Closed', 'Fermée'],
    ['fan.living', 'off', <String, dynamic>{}, 'Off', 'Éteint'],
    ['weather.home', 'cloudy', <String, dynamic>{'temperature': 12}, 'Cloudy', 'Nuageux'],
    ['water_heater.tank', 'eco', <String, dynamic>{'current_temperature': 45}, 'Eco', 'Économie'],
    ['humidifier.bed', 'off', <String, dynamic>{}, 'Off', 'Éteint'],
    ['binary_sensor.door', 'on', <String, dynamic>{'device_class': 'door'}, 'Open', 'Ouvert'],
    ['binary_sensor.motion', 'off', <String, dynamic>{'device_class': 'motion'}, 'Clear', 'Non détecté'],
    ['update.core', 'on', <String, dynamic>{'installed_version': '1', 'latest_version': '2'}, 'Update available', 'Mise à jour disponible'],
    ['siren.alarm', 'on', <String, dynamic>{}, 'Sounding', 'Activé'],
    ['input_boolean.guest', 'on', <String, dynamic>{}, 'On', 'Activé'],
    ['sensor.mode', 'charging', <String, dynamic>{'device_class': 'enum'}, 'charging', 'En charge'],
  ];

  testWidgets('a card draws the word Home Assistant gave for the state, and its English without one', (tester) async {
    captureOverflows();
    for (final c in cases) {
      final id = c[0] as String;
      final attrs = c[2] as Map<String, dynamic>;
      // the small water heater and humidifier cards show the numbers, not the state
      final sizes = id.startsWith('water_heater.') ? [WidgetSize.medium] : [WidgetSize.small, WidgetSize.medium];
      for (final size in sizes) {
        current = '$id $size';
        await show(tester, slot(id, size: size), HaEntityState(entityId: id, name: 'x', state: c[1] as String, deviceClass: '${attrs['device_class'] ?? ''}', attributes: attrs));
        expect(shows(tester, c[3] as String), isTrue, reason: '$id $size without words: ${c[3]} in ${allTexts(tester)}');
        await show(
          tester,
          slot(id, size: size),
          HaEntityState(entityId: id, name: 'x', state: c[1] as String, deviceClass: '${attrs['device_class'] ?? ''}', attributes: attrs, labels: {'state': c[4] as String}),
        );
        expect(shows(tester, c[4] as String), isTrue, reason: '$id $size with words: ${c[4]} in ${allTexts(tester)}');
        if (c[3] != c[4]) {
          expect(shows(tester, c[3] as String), isFalse, reason: '$id $size must not show the English beside the word');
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
    await show(tester, slot('climate.ecobee'), climate('heat_cool', 'heating', {'state': 'Chauffage/Climatisation', 'hvac_action': 'Chauffe'}));
    expect(shows(tester, 'Chauffe'), isTrue, reason: allTexts(tester));
    expect(shows(tester, 'Heating'), isFalse);
    await show(tester, slot('climate.ecobee'), climate('heat', '', {'state': 'Chauffage'}));
    expect(shows(tester, 'Chauffage'), isTrue);
    await show(tester, slot('climate.ecobee'), climate('heat', 'heating', const {}));
    expect(shows(tester, 'Heating'), isTrue, reason: 'no words: the built-in English');
  });

  testWidgets('a humidifier shows the word of its action', (tester) async {
    await show(
      tester,
      slot('humidifier.bed'),
      const HaEntityState(
        entityId: 'humidifier.bed',
        name: 'x',
        state: 'on',
        attributes: {'action': 'humidifying', 'current_humidity': 40, 'humidity': 55},
        labels: {'state': 'Activé', 'action': 'Humidifie'},
      ),
    );
    expect(shows(tester, 'Humidifie'), isTrue);
    expect(shows(tester, 'Humidifying'), isFalse);
  });

  testWidgets('an unavailable entity is never given a word, even if a stale one arrives', (tester) async {
    final e = HaEntityState.fromJson({
      'entity_id': 'lock.front',
      'name': 'x',
      'state': 'unavailable',
      'labels': {'state': 'Verrouillé'},
    });
    expect(e.labels, isEmpty);
    await show(tester, slot('lock.front'), e);
    expect(shows(tester, 'Verrouillé'), isFalse);
    expect(HaEntityState.fromJson({'entity_id': 'a.b', 'state': 'unknown', 'labels': {'state': 'x'}}).labels, isEmpty);
  });

  test('labels are read from the entity JSON, and only words are kept', () {
    final e = HaEntityState.fromJson({
      'entity_id': 'lock.front',
      'state': 'locked',
      'labels': {'state': ' Verrouillé ', 'bad': 3, 'empty': '  ', 7: 'x'},
    });
    expect(e.labels, {'state': 'Verrouillé'});
    expect(e.word('state', 'Locked'), 'Verrouillé');
    expect(e.word('hvac_action', 'Heating'), 'Heating');
    expect(HaEntityState.fromJson({'entity_id': 'a.b', 'labels': 'x'}).labels, isEmpty);
    expect(HaEntityState.fromJson({'entity_id': 'a.b'}).labels, isEmpty);
    expect(wordsOf(null), isEmpty);
  });
}

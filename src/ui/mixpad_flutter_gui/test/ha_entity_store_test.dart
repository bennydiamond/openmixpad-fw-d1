import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/ha_entity_store.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

Map<String, dynamic> raw(String id, String state, {Map<String, dynamic> attrs = const {}}) => {
      'entity_id': id,
      'name': id,
      'state': state,
      'attributes': {...attrs},
    };

void main() {
  test('only the entities that changed are replaced and notified', () {
    final store = HaEntityStore();
    addTearDown(store.dispose);
    expect(store.apply({'sensor.a': raw('sensor.a', '1'), 'sensor.b': raw('sensor.b', '2')}), {'sensor.a', 'sensor.b'});
    final a = store.entities['sensor.a'];
    final b = store.entities['sensor.b'];

    var allCount = 0, aCount = 0, bCount = 0;
    store.all.addListener(() => allCount++);
    store.entity('sensor.a').addListener(() => aCount++);
    store.entity('sensor.b').addListener(() => bCount++);

    // The same set again (as mixpad_uid sends to a client that connects): nothing changes, nothing is notified.
    expect(store.apply({'sensor.a': raw('sensor.a', '1'), 'sensor.b': raw('sensor.b', '2')}), isEmpty);
    expect((allCount, aCount, bCount), (0, 0, 0));
    expect(identical(store.entities['sensor.a'], a), isTrue);

    // A change in a nested attribute of one entity.
    expect(
      store.apply({
        'sensor.a': raw('sensor.a', '1', attrs: {
          'forecast': [
            {'t': 3}
          ]
        }),
        'sensor.b': raw('sensor.b', '2'),
      }),
      {'sensor.a'},
    );
    expect((allCount, aCount, bCount), (1, 1, 0));
    expect(identical(store.entities['sensor.b'], b), isTrue);
    expect(store.entity('sensor.a').value!.attributes['forecast'], isNotEmpty);

    // An entity that goes away, then everything (Home Assistant disconnected).
    expect(store.apply({'sensor.a': raw('sensor.a', '1')}), {'sensor.a', 'sensor.b'});
    expect(store.entity('sensor.b').value, isNull);
    store.clear();
    expect(store.entities, isEmpty);
    expect(store.entity('sensor.a').value, isNull);
  });

  test('a partial update changes only the entities it names and keeps the others', () {
    final store = HaEntityStore();
    addTearDown(store.dispose);
    store.apply({'sensor.a': raw('sensor.a', '1'), 'sensor.b': raw('sensor.b', '2'), 'sensor.c': raw('sensor.c', '3')});
    final b = store.entities['sensor.b'];
    var bCount = 0;
    store.entity('sensor.b').addListener(() => bCount++);

    expect(store.merge({'sensor.a': raw('sensor.a', '5')}, const ['sensor.c']), {'sensor.a', 'sensor.c'});
    expect(store.entities.keys, unorderedEquals(['sensor.a', 'sensor.b']));
    expect(store.entities['sensor.a']!.state, '5');
    expect(identical(store.entities['sensor.b'], b), isTrue);
    expect(bCount, 0);
    // An unchanged entity, or an id the store does not have, changes nothing.
    expect(store.merge({'sensor.a': raw('sensor.a', '5')}, const ['sensor.z']), isEmpty);
  });

  test('jsonEquals compares nested maps and lists by value', () {
    expect(jsonEquals({'a': [1, {'b': null}]}, {'a': [1, {'b': null}]}), isTrue);
    expect(jsonEquals({'a': [1, 2]}, {'a': [2, 1]}), isFalse);
    expect(jsonEquals({'a': 1}, {'a': 1, 'b': 2}), isFalse);
    expect(jsonEquals({'a': 1}, {'b': 1}), isFalse);
  });

  testWidgets('on a page, a change rebuilds only the card of the entity that changed', (tester) async {
    final store = HaEntityStore();
    addTearDown(store.dispose);
    store.apply({'sensor.a': raw('sensor.a', '11'), 'sensor.b': raw('sensor.b', '22')});
    final page = PageConfig(
      id: 'p',
      title: '',
      layout: SlotLayout.widgets,
      slots: [
        SlotConfig(entityId: 'sensor.a', widgetType: 'ha_sensor', size: WidgetSize.small),
        SlotConfig(entityId: 'sensor.b', widgetType: 'ha_sensor', size: WidgetSize.small),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, haConnected: true, store: store),
          ),
        ),
      ),
    ));
    await tester.pump();
    Widget textOf(String s) => tester.widget(find.textContaining(s));
    final bBefore = textOf('22');

    store.apply({'sensor.a': raw('sensor.a', '33'), 'sensor.b': raw('sensor.b', '22')});
    await tester.pump();
    expect(find.textContaining('33'), findsOneWidget);
    expect(find.textContaining('11'), findsNothing);
    expect(identical(textOf('22'), bBefore), isTrue, reason: "the other card was not rebuilt");

    store.apply({'sensor.a': raw('sensor.a', '33'), 'sensor.b': raw('sensor.b', '44')});
    await tester.pump();
    expect(find.textContaining('44'), findsOneWidget);
  });
}

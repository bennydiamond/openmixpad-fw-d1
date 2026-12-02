import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/counter_control.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  HaEntityState makeCounter({
    String state = '4',
    int? min = 0,
    int? max = 10,
    Set<String> caps = const {'increment', 'decrement', 'reset', 'set_value'},
    bool controllable = true,
  }) {
    return HaEntityState(
      entityId: 'counter.cycles',
      name: 'Cycles',
      state: state,
      controllable: controllable,
      capabilities: caps,
      attributes: {
        if (min != null) 'minimum': min,
        if (max != null) 'maximum': max,
        'step': 1,
      },
    );
  }

  testWidgets('CounterControlPopup dispatches increment, decrement, and reset', (tester) async {
    final dispatched = <Map<String, dynamic>>[];
    final ent = makeCounter(state: '4', min: 0, max: 10);

    await tester.pumpWidget(
      MaterialApp(
        home: CounterControlPopup(
          title: 'Cycles',
          entity: ent,
          accentColor: const Color(0xFF38BDF8),
          controls: CounterControls.forHaEntity(ent, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('counter_popup_value')), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(find.byKey(const Key('counter_popup_bounds')), findsOneWidget);

    await tester.tap(find.byKey(const Key('counter_btn_decrement')));
    await tester.tap(find.byKey(const Key('counter_btn_increment')));
    await tester.tap(find.byKey(const Key('counter_btn_reset')));

    expect(dispatched, [
      {'service': 'decrement', 'data': <String, dynamic>{}},
      {'service': 'increment', 'data': <String, dynamic>{}},
      {'service': 'reset', 'data': <String, dynamic>{}},
    ]);
  });

  testWidgets('CounterControlPopup disables decrement at minimum and increment at maximum', (tester) async {
    final dispatched = <Map<String, dynamic>>[];

    final atMin = makeCounter(state: '0', min: 0, max: 10);
    await tester.pumpWidget(
      MaterialApp(
        home: CounterControlPopup(
          title: 'Cycles',
          entity: atMin,
          accentColor: const Color(0xFF38BDF8),
          controls: CounterControls.forHaEntity(atMin, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('counter_btn_decrement')));
    await tester.tap(find.byKey(const Key('counter_btn_increment')));
    expect(dispatched, [
      {'service': 'increment', 'data': <String, dynamic>{}},
    ]);

    dispatched.clear();
    final atMax = makeCounter(state: '10', min: 0, max: 10);
    await tester.pumpWidget(
      MaterialApp(
        home: CounterControlPopup(
          title: 'Cycles',
          entity: atMax,
          accentColor: const Color(0xFF38BDF8),
          controls: CounterControls.forHaEntity(atMax, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('counter_btn_increment')));
    await tester.tap(find.byKey(const Key('counter_btn_decrement')));
    expect(dispatched, [
      {'service': 'decrement', 'data': <String, dynamic>{}},
    ]);
  });

  testWidgets('TileSlotPage shows tune badge on ha_control counter and opens popup on tap', (tester) async {
    final ent = makeCounter(state: '7');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p',
              title: 'Counters',
              layout: SlotLayout.widgets,
              slots: [SlotConfig(widgetType: 'ha_control', entityId: 'counter.cycles', size: WidgetSize.medium)],
            ),
            haConnected: true,
            haEntities: {'counter.cycles': ent},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('counter_card_badge')), findsOneWidget);
    expect(find.text('7'), findsOneWidget);

    await tester.tap(find.text('7'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('counter_details_popup')), findsOneWidget);
  });

  testWidgets('TileSlotPage renders ha_sensor counter without tune badge', (tester) async {
    final ent = makeCounter(state: '7', controllable: false, caps: const {});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p',
              title: 'Counters',
              layout: SlotLayout.widgets,
              slots: [SlotConfig(widgetType: 'ha_sensor', entityId: 'counter.cycles', size: WidgetSize.medium)],
            ),
            haConnected: true,
            haEntities: {'counter.cycles': ent},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('counter_card_badge')), findsNothing);
    expect(find.text('7'), findsOneWidget);
  });
}

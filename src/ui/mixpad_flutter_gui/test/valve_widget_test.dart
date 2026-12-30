import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/valve_widget.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  HaEntityState makeValve({String state = 'open', Map<String, dynamic> attrs = const {}, String deviceClass = 'water'}) {
    return HaEntityState(
      entityId: 'valve.garden',
      name: 'Garden',
      state: state,
      deviceClass: deviceClass,
      attributes: attrs,
    );
  }

  Widget cardHost(WidgetSize size, HaEntityState ent, {bool unlisted = false}) {
    final page = PageConfig(
      id: 'p_valve',
      title: size == WidgetSize.large ? '' : 'Water',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'valve', size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(
              pageConfig: page,
              haEntities: unlisted ? const {} : {ent.entityId: ent},
              haConnected: true,
            ),
          ),
        ),
      ),
    );
  }

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  test('what a valve reports, and what is made of it', () {
    expect(valveStatusLabel('open'), haWord('valve', 'open'));
    expect(valveStatusLabel('closed'), haWord('valve', 'closed'));
    expect(valveStatusLabel('opening'), haWord('valve', 'opening'));
    expect(valveStatusLabel('closing'), haWord('valve', 'closing'));
    expect(valveStatusLabel('unavailable'), t('state.offline'));
    expect(valveStatusLabel('unknown'), t('state.no_value'));
    expect(valvePosition('open', {'current_position': 70}), 70);
    expect(valvePosition('open', {'current_position': 69.6}), 70);
    expect(valvePosition('open', {'current_position': 140}), 100);
    expect(valvePosition('open', {}), isNull, reason: 'an on/off valve has no percentage');
    expect(valvePosition('closed', {}), isNull);
    expect(valvePosition('opening', {'current_position': 40}), 40);
    expect(valvePosition('unavailable', {'current_position': 70}), isNull);
    expect(valveColor('closed', 'water'), const Color(0xFF34D399));
    expect(valveColor('open', 'water'), const Color(0xFF38BDF8));
    expect(valveColor('open', 'gas'), const Color(0xFFFF9500));
    expect(valveColor('opening', 'water'), const Color(0xFF2DD4BF));
    expect(valveColor('unavailable', 'water'), const Color(0xFF94A3B8));
  });

  testWidgets('1u shows the name and the state, and the position beside them when the valve has one', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.small, makeValve(attrs: const {'current_position': 70})));
    await settle(tester);
    expect(find.byKey(const Key('valve_card')), findsOneWidget);
    expect(find.byKey(const Key('valve_backdrop_paint')), findsOneWidget);
    expect(find.text(haWord('valve', 'open')), findsOneWidget);
    expect(find.text('70%'), findsOneWidget);
    // The percentage is the big figure beside the icon, over the name, and the state is under it.
    final line = tester.getCenter(find.byKey(const Key('valve_card_line'))).dy;
    final name = tester.getCenter(find.text('Garden')).dy;
    expect(tester.getCenter(find.byKey(const Key('valve_card_percent'))).dy, lessThan(name));
    expect(name, lessThan(line));
    // An on/off valve has no percentage and no position backdrop.
    await tester.pumpWidget(cardHost(WidgetSize.small, makeValve(state: 'closed')));
    await settle(tester);
    expect(find.text(haWord('valve', 'closed')), findsOneWidget);
    expect(find.byKey(const Key('valve_card_percent')), findsNothing);
    expect(find.byKey(const Key('valve_backdrop_paint')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2u and 3u: the position is the big number with the state under it; an on/off valve shows the state',
      (tester) async {
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeValve(attrs: const {'current_position': 30})));
      await settle(tester);
      expect(find.byKey(const Key('valve_backdrop_paint')), findsOneWidget, reason: '$size');
      expect(find.text('30%'), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('valve_card_status')), findsOneWidget, reason: '$size');
      expect(find.text(haWord('valve', 'open')), findsOneWidget, reason: '$size');

      await tester.pumpWidget(cardHost(size, makeValve(state: 'closed')));
      await settle(tester);
      expect(find.text(haWord('valve', 'closed')), findsOneWidget, reason: '$size');
      expect(find.textContaining('%'), findsNothing, reason: 'no percentage for an on/off valve at $size');
      expect(find.byKey(const Key('valve_card_status')), findsNothing, reason: '$size');

      await tester.pumpWidget(cardHost(size, makeValve(state: 'unavailable', attrs: const {'current_position': 30})));
      await settle(tester);
      expect(find.text(t('state.offline')), findsOneWidget, reason: '$size');
      expect(find.text('30%'), findsNothing, reason: '$size');
      expect(tester.takeException(), isNull, reason: 'no overflow at $size');
    }
  });

  testWidgets('a valve that is not in the allowlist says so', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeValve(), unlisted: true));
    await settle(tester);
    expect(find.byKey(const Key('valve_card')), findsOneWidget);
    expect(find.text(t('card.not_in_allowlist')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('controllable valve opens popup, supports on/off + position fader, and guards gas open', (tester) async {
    final dispatched = <(String, Map<String, dynamic>)>[];
    final varValve = HaEntityState(
      entityId: 'valve.irrigation',
      name: 'Irrigation',
      state: 'open',
      deviceClass: 'water',
      controllable: true,
      capabilities: const {'open', 'close', 'stop', 'set_position'},
      attributes: const {'current_position': 40},
    );
    final notifier = ValueNotifier<Map<String, HaEntityState>>({'valve.irrigation': varValve});

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 212,
          height: 200,
          child: ValveCard(
            slot: SlotConfig(entityId: 'valve.irrigation', widgetType: 'ha_control', size: WidgetSize.medium),
            entity: varValve,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: false,
            isUnlisted: false,
            entityListenable: notifier,
            controls: ValveControls.forHaEntity(varValve, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));

    expect(find.byKey(const Key('valve_card_more_icon')), findsOneWidget);
    await tester.longPress(find.byKey(const Key('valve_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('valve_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('valve_popup_position_slider')), findsOneWidget);

    await tester.drag(find.byKey(const Key('valve_popup_position_slider')), const Offset(0, -60));
    await tester.pump();
    expect(dispatched.last.$1, 'set_valve_position');
    expect(dispatched.last.$2['position'], isA<int>());

    await tester.tap(find.byKey(const Key('valve_popup_stop_btn')));
    expect(dispatched.last.$1, 'stop_valve');

    await tester.tap(find.byKey(const Key('valve_popup_close_btn')));
    expect(dispatched.last.$1, 'close_valve');

    // Losing remote controllability closes the popup.
    notifier.value = {
      'valve.irrigation': HaEntityState(
        entityId: 'valve.irrigation',
        name: 'Irrigation',
        state: 'closed',
        controllable: false,
        capabilities: const {'open', 'close'},
      ),
    };
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('valve_details_popup')), findsNothing);

    // Gas valve when closed requires long-press to open, while close stays single-tap.
    dispatched.clear();
    final gasValve = HaEntityState(
      entityId: 'valve.gas_main',
      name: 'Gas Main',
      state: 'closed',
      deviceClass: 'gas',
      controllable: true,
      capabilities: const {'open', 'close'},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ValveDetailsPopup(
          title: 'Gas Main',
          entity: gasValve,
          accentColor: const Color(0xFFFF9500),
          hasCustomAccent: false,
          controls: ValveControls.forHaEntity(gasValve, dispatch: (s, d) => dispatched.add((s, d))),
        ),
      ),
    ));
    expect(find.byKey(const Key('valve_popup_position_slider')), findsNothing);
    await tester.tap(find.byKey(const Key('valve_popup_open_btn')));
    expect(dispatched, isEmpty, reason: 'tap must not open a closed gas valve');
    await tester.longPress(find.byKey(const Key('valve_popup_open_btn')));
    expect(dispatched.last.$1, 'open_valve');
    await tester.tap(find.byKey(const Key('valve_popup_close_btn')));
    expect(dispatched.last.$1, 'close_valve');

    // ha_sensor slot stays read-only even when entity.controllable == true.
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 480,
          height: 480,
          child: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p1',
              title: 'P1',
              layout: SlotLayout.widgets,
              slots: [SlotConfig(entityId: 'valve.irrigation', widgetType: 'ha_sensor', size: WidgetSize.medium)],
            ),
            haEntities: {'valve.irrigation': varValve},
            haConnected: true,
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('valve_card_more_icon')), findsNothing);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('single press toggles valve state and long press opens popup', (tester) async {
    final dispatched = <(String, Map<String, dynamic>)>[];
    final openVar = HaEntityState(
      entityId: 'valve.trees',
      name: 'Trees',
      state: 'open',
      controllable: true,
      capabilities: const {'open', 'close', 'set_position'},
      attributes: const {'current_position': 45},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 152,
          height: 100,
          child: ValveCard(
            slot: SlotConfig(entityId: 'valve.trees', widgetType: 'ha_control', size: WidgetSize.small),
            entity: openVar,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: ValveControls.forHaEntity(openVar, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('valve_card')));
    expect(dispatched.last.$1, 'close_valve');

    final closedVar = HaEntityState(
      entityId: 'valve.trees',
      name: 'Trees',
      state: 'closed',
      controllable: true,
      capabilities: const {'open', 'close', 'set_position'},
      attributes: const {'current_position': 0},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 152,
          height: 100,
          child: ValveCard(
            slot: SlotConfig(entityId: 'valve.trees', widgetType: 'ha_control', size: WidgetSize.small),
            entity: closedVar,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: ValveControls.forHaEntity(closedVar, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('valve_card')));
    expect(dispatched.last.$1, 'open_valve');

    await tester.longPress(find.byKey(const Key('valve_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('valve_details_popup')), findsOneWidget);
    await tester.pump(const Duration(seconds: 13));
  });
}

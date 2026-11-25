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
    expect(find.text(haWord('valve', 'open')), findsOneWidget);
    expect(find.text('70%'), findsOneWidget);
    // The state and the percentage share one line, under the name.
    final line = tester.getCenter(find.byKey(const Key('valve_card_line'))).dy;
    expect(tester.getCenter(find.byKey(const Key('valve_card_percent'))).dy, closeTo(line, 1.5));
    expect(tester.getCenter(find.text('Garden')).dy, lessThan(line));
    // An on/off valve has no percentage.
    await tester.pumpWidget(cardHost(WidgetSize.small, makeValve(state: 'closed')));
    await settle(tester);
    expect(find.text(haWord('valve', 'closed')), findsOneWidget);
    expect(find.byKey(const Key('valve_card_percent')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2u and 3u: the position is the big number with the state under it; an on/off valve shows the state',
      (tester) async {
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeValve(attrs: const {'current_position': 30})));
      await settle(tester);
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
}

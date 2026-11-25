import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/water_heater_widget.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  HaEntityState makeHeater({String state = 'eco', Map<String, dynamic> attrs = const {}, String unit = '°C'}) {
    return HaEntityState(entityId: 'water_heater.tank', name: 'Tank', state: state, unit: unit, attributes: attrs);
  }

  const withNow = {'operation_mode': 'eco', 'current_temperature': 48.5, 'temperature': 55, 'away_mode': 'on'};
  const targetOnly = {'operation_mode': 'high_demand', 'temperature': 48.3, 'away_mode': 'off'};

  Widget cardHost(WidgetSize size, HaEntityState ent) {
    final page = PageConfig(
      id: 'p_wh',
      title: size == WidgetSize.large ? '' : 'Home',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'water_heater', size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, haEntities: {ent.entityId: ent}, haConnected: true),
          ),
        ),
      ),
    );
  }

  Widget popupHost(HaEntityState ent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: WaterHeaterDetailsPopup(
              title: 'Tank',
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
            ),
          ),
        ),
      );

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  test('what a water heater reports, and what is made of it', () {
    expect(waterHeaterModeLabel('eco', {'operation_mode': 'eco'}), 'Eco');
    expect(waterHeaterModeLabel('high_demand', {'operation_mode': 'high_demand'}), haWord('water_heater', 'high_demand'));
    expect(waterHeaterModeLabel('heat_pump', {}), haWord('water_heater', 'heat_pump'), reason: 'the state is the mode when the attribute is missing');
    expect(waterHeaterModeLabel('off', {'operation_mode': 'eco'}), 'Off', reason: 'off wins over a stale mode');
    expect(waterHeaterModeLabel('unavailable', {}), t('state.unavailable'));

    expect(waterHeaterColor('eco', {}), const Color(0xFF34D399));
    expect(waterHeaterColor('heat_pump', {}), const Color(0xFF2DD4BF));
    expect(waterHeaterColor('electric', {}), const Color(0xFFFF9500));
    expect(waterHeaterColor('performance', {}), const Color(0xFFFF9500));
    expect(waterHeaterColor('off', {}), const Color(0xFF64748B));

    expect(waterHeaterAway({'away_mode': 'on'}), isTrue, reason: 'Home Assistant sends the text on');
    expect(waterHeaterAway({'away_mode': 'off'}), isFalse);
    expect(waterHeaterAway({'away_mode': true}), isTrue);
    expect(waterHeaterAway({}), isFalse);

    expect(waterHeaterUnit(makeHeater()), '°C');
    expect(waterHeaterUnit(makeHeater(unit: '')), '°');
    expect(waterHeaterUnit(makeHeater(unit: '', attrs: {'temperature_unit': '°F'})), '°F');

    expect(waterHeaterNow(withNow, '°C'), '48.5°C');
    expect(waterHeaterNow(targetOnly, '°C'), '');
    expect(waterHeaterTarget(withNow, '°C'), '55°C');
    expect(waterHeaterTarget({'target_temp_low': 45, 'target_temp_high': 55}, '°C'), '45–55°C');
    expect(waterHeaterTarget({}, '°C'), '');

    expect(waterHeaterHeadline(withNow, '°C'), '48.5°C');
    expect(waterHeaterHeadline(targetOnly, '°C'), '48.3°C', reason: 'no temperature now: the target is the big number');
    expect(waterHeaterTargetLine(withNow, '°C'), 'Target 55°C');
    expect(waterHeaterTargetLine(targetOnly, '°C'), t('water_heater.target'));
    expect(waterHeaterTargetLine({}, '°C'), '');

    expect(waterHeaterShortLine('eco', withNow, '°C'), '48.5°C → 55°C');
    expect(waterHeaterShortLine('eco', targetOnly, '°C'), 'Target 48.3°C');
    expect(waterHeaterShortLine('eco', {'current_temperature': 40}, '°C'), '40°C');
    expect(waterHeaterShortLine('eco', {'operation_mode': 'eco'}, '°C'), 'Eco');
    expect(waterHeaterShortLine('off', withNow, '°C'), 'Off');

    expect(waterHeaterStatusLine('eco', withNow), 'Eco · Away');
    expect(waterHeaterStatusLine('high_demand', targetOnly), haWord('water_heater', 'high_demand'));
    expect(waterHeaterStatusLine('off', withNow), 'Off', reason: 'away mode means nothing for a heater that is off');
  });

  testWidgets('1u, 2u and 3u render a water heater without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeHeater(attrs: withNow)));
      await tester.pump();
      expect(find.byKey(const Key('water_heater_card')), findsOneWidget);
      expect(find.text('Tank'), findsOneWidget);
      if (size == WidgetSize.small) {
        expect(find.text('48.5°C → 55°C'), findsOneWidget);
      } else {
        expect(find.text('48.5°C'), findsOneWidget, reason: 'the temperature now is the big number');
        expect(find.text('Target 55°C'), findsOneWidget);
        expect(find.text('Eco · Away'), findsOneWidget);
      }
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });

  testWidgets('a heater with only a target, and one that is off', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeHeater(state: 'high_demand', attrs: targetOnly)));
    await tester.pump();
    expect(find.text('48.3°C'), findsOneWidget);
    expect(find.text(t('water_heater.target')), findsOneWidget);
    expect(find.text(haWord('water_heater', 'high_demand')), findsOneWidget);

    await tester.pumpWidget(cardHost(WidgetSize.small, makeHeater(state: 'high_demand', attrs: targetOnly)));
    await tester.pump();
    expect(find.text('Target 48.3°C'), findsOneWidget);

    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeHeater(state: 'off', attrs: withNow)));
      await tester.pump();
      expect(find.text('Off'), findsOneWidget);
      expect(find.text('Target 55°C'), findsNothing, reason: 'nothing but off for a heater that is off');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the popup shows the mode, the temperature now, the target and away mode', (tester) async {
    await tester.pumpWidget(popupHost(makeHeater(attrs: withNow)));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_mode')), findsOneWidget);
    expect(find.text('Eco'), findsOneWidget);
    expect(find.text('48.5°C'), findsOneWidget);
    expect(find.text('55°C'), findsOneWidget);
    expect(find.byKey(const Key('water_heater_popup_away')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));

    // Only a target: it is the big number and there is no "now".
    await tester.pumpWidget(popupHost(makeHeater(state: 'high_demand', attrs: targetOnly)));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_now')), findsNothing);
    expect(find.text('48.3°C'), findsOneWidget);
    expect(find.byKey(const Key('water_heater_popup_away')), findsNothing, reason: 'away mode is off');
    await tester.pump(const Duration(seconds: 13));

    // Off: just the state.
    await tester.pumpWidget(popupHost(makeHeater(state: 'off', attrs: withNow)));
    await settle(tester);
    expect(find.text('Off'), findsOneWidget);
    expect(find.byKey(const Key('water_heater_popup_now')), findsNothing);
    expect(find.byKey(const Key('water_heater_popup_target')), findsNothing);
    expect(find.byKey(const Key('water_heater_popup_away')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('tapping a card opens the popup; swipe up and the close button close it', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeHeater(attrs: withNow)));
    await tester.pump();
    for (final byButton in [false, true]) {
      await tester.tap(find.byKey(const Key('water_heater_card')));
      await settle(tester);
      expect(find.byKey(const Key('water_heater_details_popup')), findsOneWidget);
      if (byButton) {
        await tester.tap(find.byKey(const Key('water_heater_popup_close')));
      } else {
        await tester.fling(find.byKey(const Key('water_heater_details_popup')), const Offset(0, -300), 1500);
      }
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('water_heater_details_popup')), findsNothing, reason: byButton ? 'button' : 'swipe up');
    }
  });
}

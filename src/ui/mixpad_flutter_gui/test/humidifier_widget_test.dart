import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/humidifier_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  HaEntityState makeHum({String state = 'on', Map<String, dynamic> attrs = const {}}) {
    return HaEntityState(entityId: 'humidifier.bedroom', name: 'Bedroom', state: state, attributes: attrs);
  }

  const humidifying = {'action': 'humidifying', 'current_humidity': 45, 'humidity': 65, 'mode': 'eco'};
  const drying = {'action': 'drying', 'current_humidity': 59.4, 'humidity': 54.2};
  const hygrostat = {'humidity': 50, 'mode': 'home'};

  Widget cardHost(WidgetSize size, HaEntityState ent) {
    final page = PageConfig(
      id: 'p_hum',
      title: size == WidgetSize.large ? '' : 'Air',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'humidifier', size: size)],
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
            child: HumidifierDetailsPopup(
              title: 'Bedroom',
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

  test('what a humidifier reports, and what is made of it', () {
    expect(humidityPercent(45), 45);
    expect(humidityPercent(59.4), 59);
    expect(humidityPercent('54.6'), 55);
    expect(humidityPercent(140), 100);
    expect(humidityPercent(null), isNull);
    expect(humidityPercent('n/a'), isNull);

    expect(humidifierActionLabel('on', {'action': 'humidifying'}), haWord('humidifier', 'humidifying', attribute: 'action'));
    expect(humidifierActionLabel('on', {'action': 'drying'}), haWord('humidifier', 'drying', attribute: 'action'));
    expect(humidifierActionLabel('on', {'action': 'idle'}), haWord('humidifier', 'idle', attribute: 'action'));
    expect(humidifierActionLabel('on', {}), 'On', reason: 'on, and it does not say what it is doing');
    expect(humidifierActionLabel('off', {'action': 'humidifying'}), 'Off', reason: 'off wins over a stale action');
    expect(humidifierActionLabel('unavailable', {}), t('state.unavailable'));

    expect(humidifierColor('on', {'action': 'humidifying'}), const Color(0xFF38BDF8));
    expect(humidifierColor('on', {'action': 'drying'}), const Color(0xFF2DD4BF));
    expect(humidifierColor('on', {'action': 'idle'}), const Color(0xFF94A3B8));
    expect(humidifierColor('off', {}), const Color(0xFF64748B));
    expect(humidifierColor('on', {}), const Color(0xFF38BDF8));

    expect(humidifierMode({'mode': 'eco'}), 'Eco');
    expect(humidifierMode({'mode': 'none'}), '');
    expect(humidifierMode({}), '');

    expect(humidifierHeadline(humidifying), 45);
    expect(humidifierHeadline(hygrostat), 50, reason: 'no humidity now: the target is the big number');
    expect(humidifierHeadline({}), isNull);
    expect(humidifierTargetLine(humidifying), 'Target 65%');
    expect(humidifierTargetLine(hygrostat), t('humidifier.target'));
    expect(humidifierTargetLine({}), '');

    expect(humidifierShortLine('on', humidifying), '45% → 65%');
    expect(humidifierShortLine('on', drying), '59% → 54%');
    expect(humidifierShortLine('on', hygrostat), 'Target 50%');
    expect(humidifierShortLine('on', {'current_humidity': 40}), '40%');
    expect(humidifierShortLine('on', {}), 'On');
    expect(humidifierShortLine('off', humidifying), 'Off');

    expect(humidifierStatusLine('on', humidifying), 'Humidifying · Eco');
    expect(humidifierStatusLine('on', hygrostat), 'On · Home');
    expect(humidifierStatusLine('on', drying), haWord('humidifier', 'drying', attribute: 'action'));
    expect(humidifierStatusLine('off', humidifying), 'Off', reason: 'a device that is off has no mode to show');
  });

  testWidgets('1u, 2u and 3u render a humidifier without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeHum(attrs: humidifying)));
      await tester.pump();
      expect(find.byKey(const Key('humidifier_card')), findsOneWidget);
      expect(find.text('Bedroom'), findsOneWidget);
      if (size == WidgetSize.small) {
        expect(find.text('45% → 65%'), findsOneWidget);
      } else {
        expect(find.text('45%'), findsOneWidget, reason: 'the humidity now is the big number');
        expect(find.text('Target 65%'), findsOneWidget);
        expect(find.text('Humidifying · Eco'), findsOneWidget);
      }
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });

  testWidgets('a hygrostat with only a target and a mode, a dehumidifier, and a device that is off', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeHum(attrs: hygrostat)));
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);
    expect(find.text(t('humidifier.target')), findsOneWidget);
    expect(find.text('On · Home'), findsOneWidget);

    await tester.pumpWidget(cardHost(WidgetSize.large, makeHum(attrs: drying)));
    await tester.pump();
    expect(find.text('59%'), findsOneWidget);
    expect(find.text('Target 54%'), findsOneWidget);
    expect(find.text(haWord('humidifier', 'drying', attribute: 'action')), findsOneWidget);

    for (final size in [WidgetSize.small, WidgetSize.medium]) {
      await tester.pumpWidget(cardHost(size, makeHum(state: 'off', attrs: humidifying)));
      await tester.pump();
      expect(find.text('Off'), findsOneWidget);
      expect(find.text('Target 65%'), findsNothing, reason: 'nothing but off for a device that is off');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the popup shows the action, the humidity now, the target and the mode', (tester) async {
    await tester.pumpWidget(popupHost(makeHum(attrs: humidifying)));
    await settle(tester);
    expect(find.byKey(const Key('humidifier_popup_action')), findsOneWidget);
    expect(find.text(haWord('humidifier', 'humidifying', attribute: 'action')), findsOneWidget);
    expect(find.text('45%'), findsOneWidget);
    expect(find.text('65%'), findsOneWidget);
    expect(find.byKey(const Key('humidifier_popup_mode')), findsOneWidget);
    expect(find.text('Eco'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));

    // Only a target and a mode: the target is the big number and there is no "now".
    await tester.pumpWidget(popupHost(makeHum(attrs: hygrostat)));
    await settle(tester);
    expect(find.byKey(const Key('humidifier_popup_current')), findsNothing);
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    await tester.pump(const Duration(seconds: 13));

    // Off: just the state.
    await tester.pumpWidget(popupHost(makeHum(state: 'off', attrs: humidifying)));
    await settle(tester);
    expect(find.text('Off'), findsOneWidget);
    expect(find.byKey(const Key('humidifier_popup_current')), findsNothing);
    expect(find.byKey(const Key('humidifier_popup_target')), findsNothing);
    expect(find.byKey(const Key('humidifier_popup_mode')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('tapping a card opens the popup; swipe up and the close button close it', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeHum(attrs: humidifying)));
    await tester.pump();
    for (final byButton in [false, true]) {
      await tester.tap(find.byKey(const Key('humidifier_card')));
      await settle(tester);
      expect(find.byKey(const Key('humidifier_details_popup')), findsOneWidget);
      if (byButton) {
        await tester.tap(find.byKey(const Key('humidifier_popup_close')));
      } else {
        await tester.fling(find.byKey(const Key('humidifier_details_popup')), const Offset(0, -300), 1500);
      }
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('humidifier_details_popup')), findsNothing, reason: byButton ? 'button' : 'swipe up');
    }
  });
}

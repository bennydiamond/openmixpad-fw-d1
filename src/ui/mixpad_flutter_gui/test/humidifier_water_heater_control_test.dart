import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/humidifier_control.dart';
import 'package:mixpad_flutter_gui/widgets/humidifier_widget.dart';
import 'package:mixpad_flutter_gui/widgets/water_heater_control.dart';
import 'package:mixpad_flutter_gui/widgets/water_heater_widget.dart';

typedef _Sent = (String, Map<String, dynamic>);

// Records compare their maps by identity, so compare the service and its data as plain lists.
List<List<Object>> _flat(List<_Sent> sent) => [for (final e in sent) [e.$1, e.$2]];

void main() {
  // ---- humidifier ----------------------------------------------------------------------------------------------
  const humCaps = {'turn_on', 'turn_off', 'toggle', 'set_humidity'};
  const humAttrs = {
    'min_humidity': 30,
    'max_humidity': 80,
    'current_humidity': 45,
    'humidity': 55,
    'action': 'humidifying',
  };

  HaEntityState makeHum({
    String state = 'on',
    Set<String> caps = humCaps,
    Map<String, dynamic> attrs = humAttrs,
    bool controllable = true,
  }) =>
      HaEntityState(
        entityId: 'humidifier.bedroom',
        name: 'Bedroom',
        state: state,
        controllable: controllable,
        capabilities: caps,
        attributes: attrs,
      );

  Widget humPopup(HaEntityState ent, List<_Sent> sent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: HumidifierControlPopup(
              title: 'Bedroom',
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
              controls: HumidifierControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
            ),
          ),
        ),
      );

  Widget humCard(HaEntityState ent, List<_Sent>? sent, {WidgetSize size = WidgetSize.medium}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: HumidifierCard(
                slot: SlotConfig(entityId: ent.entityId, widgetType: sent == null ? 'ha_sensor' : 'ha_control', size: size),
                entity: ent,
                accentColor: Colors.white,
                hasCustomAccent: false,
                isUnlisted: false,
                controls: sent == null ? null : HumidifierControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
              ),
            ),
          ),
        ),
      );

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  test('what a humidifier lists, and how it is worded', () {
    expect(humidifierModes({'available_modes': ['home', '', 3, 'low_noise']}), ['home', 'low_noise']);
    expect(humidifierModes({}), isEmpty);
    expect(humidifierModeLabel('sleep'), 'Sleep');
    expect(humidifierModeLabel('low_noise'), 'Low noise');
    expect(humidifierModeLabel('AutoPlus'), 'AutoPlus');
    final sent = <_Sent>[];
    final c = HumidifierControls.forHaEntity(makeHum(caps: {...humCaps, 'mode'}), dispatch: (s, d) => sent.add((s, d)));
    c.onToggle!();
    c.onTurnOn!();
    c.onTurnOff!();
    c.onSetHumidity!(60);
    c.onSetMode!('eco');
    expect(_flat(sent), [
      ['toggle', <String, dynamic>{}],
      ['turn_on', <String, dynamic>{}],
      ['turn_off', <String, dynamic>{}],
      ['set_humidity', {'humidity': 60}],
      ['set_mode', {'mode': 'eco'}],
    ]);
    expect(HumidifierControls.forHaEntity(makeHum()).onSetMode, isNull);
  });

  testWidgets('humidifier card: a tap switches it, a long press opens the popup, offline does nothing', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(humCard(makeHum(), sent));
    await tester.pump();
    expect(find.byKey(const Key('humidifier_card_more_icon')), findsOneWidget);
    await tester.tap(find.byKey(const Key('humidifier_card')));
    await tester.pump();
    expect(_flat(sent), [
      ['toggle', <String, dynamic>{}],
    ]);
    expect(find.byKey(const Key('humidifier_details_popup')), findsNothing);
    await tester.longPress(find.byKey(const Key('humidifier_card')));
    await settle(tester);
    expect(find.byKey(const Key('humidifier_details_popup')), findsOneWidget);
    expect(sent, hasLength(1), reason: 'a long press does not switch it');

    for (final state in ['unavailable', 'unknown']) {
      final none = <_Sent>[];
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(humCard(makeHum(state: state), none));
      await tester.pump();
      await tester.tap(find.byKey(const Key('humidifier_card')));
      await tester.pump();
      expect(none, isEmpty, reason: state);
    }

    // Read-only: a tap opens the old popup.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(humCard(makeHum(controllable: false), null));
    await tester.pump();
    expect(find.byKey(const Key('humidifier_card_more_icon')), findsNothing);
    await tester.tap(find.byKey(const Key('humidifier_card')));
    await settle(tester);
    expect(find.byKey(const Key('humidifier_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('humidifier_popup_pages')), findsNothing);
  });

  testWidgets('humidifier popup: the target steps with one call after the last tap, within its limits; power turns it off', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(humPopup(makeHum(), sent));
    await settle(tester);
    expect(find.text('45%'), findsOneWidget, reason: 'the humidity now');
    expect(find.text('55%'), findsOneWidget, reason: 'the target');
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const Key('humidifier_popup_target_plus')));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('58%'), findsOneWidget);
    expect(sent, isEmpty);
    await tester.pump(const Duration(milliseconds: 700));
    expect(_flat(sent), [
      ['set_humidity', {'humidity': 58}],
    ]);
    await tester.tap(find.byKey(const Key('humidifier_popup_power')));
    expect(sent.last.$1, 'turn_off');

    // The limits: 30 to 80.
    sent.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(humPopup(makeHum(attrs: {...humAttrs, 'humidity': 80}), sent));
    await settle(tester);
    await tester.tap(find.byKey(const Key('humidifier_popup_target_plus')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(sent, isEmpty, reason: 'already at the maximum');
    expect(tester.takeException(), isNull);
  });

  testWidgets('humidifier popup: off is one big Turn on button', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(humPopup(makeHum(state: 'off'), sent));
    await settle(tester);
    expect(find.byKey(const Key('humidifier_popup_target_plus')), findsNothing);
    await tester.tap(find.byKey(const Key('humidifier_popup_turn_on')));
    expect(_flat(sent), [
      ['turn_on', <String, dynamic>{}],
    ]);
  });

  testWidgets('humidifier popup: one or two modes sit beside the power button; more are a page of their own', (tester) async {
    final sent = <_Sent>[];
    const caps = {...humCaps, 'mode'};
    await tester.pumpWidget(humPopup(makeHum(caps: caps, attrs: {...humAttrs, 'available_modes': ['home', 'eco'], 'mode': 'eco'}), sent));
    await settle(tester);
    // One page; the power button and both modes in one row under the setpoint.
    final target = tester.getRect(find.byKey(const Key('humidifier_popup_target_plus')));
    final power = tester.getRect(find.byKey(const Key('humidifier_popup_power')));
    final home = tester.getRect(find.byKey(const Key('humidifier_popup_mode_0')));
    final eco = tester.getRect(find.byKey(const Key('humidifier_popup_mode_1')));
    expect(power.top, greaterThanOrEqualTo(target.bottom));
    expect([power.top, home.top, eco.top].toSet(), hasLength(1), reason: 'side by side');
    expect(power.height, greaterThanOrEqualTo(44));
    await tester.tap(find.byKey(const Key('humidifier_popup_mode_0')));
    expect(_flat(sent), [
      ['set_mode', {'mode': 'home'}],
    ]);

    // Three modes: the grid is page 2.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(humPopup(
        makeHum(caps: caps, attrs: {...humAttrs, 'available_modes': ['home', 'eco', 'sleep'], 'mode': 'sleep'}), <_Sent>[]));
    await settle(tester);
    expect(find.byKey(const Key('humidifier_popup_mode_list')), findsNothing);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('humidifier_popup_mode_list')), findsOneWidget);
    expect(find.text('Sleep'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ---- water heater --------------------------------------------------------------------------------------------
  const whCaps = {'target_temperature', 'operation_mode', 'away_mode', 'turn_on', 'turn_off'};
  const whAttrs = {
    'operation_list': ['eco', 'electric', 'performance', 'high_demand', 'heat_pump', 'gas', 'off'],
    'min_temp': 43.3,
    'max_temp': 60.0,
    'target_temp_step': 1,
    'current_temperature': 51.0,
    'temperature': 48.3,
    'operation_mode': 'eco',
    'away_mode': 'off',
  };

  HaEntityState makeWh({
    String state = 'eco',
    Set<String> caps = whCaps,
    Map<String, dynamic> attrs = whAttrs,
    bool controllable = true,
  }) =>
      HaEntityState(
        entityId: 'water_heater.tank',
        name: 'Tank',
        state: state,
        unit: '°C',
        controllable: controllable,
        capabilities: caps,
        attributes: attrs,
      );

  Widget whPopup(HaEntityState ent, List<_Sent> sent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: WaterHeaterControlPopup(
              title: 'Tank',
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
              controls: WaterHeaterControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
            ),
          ),
        ),
      );

  Widget whCard(HaEntityState ent, List<_Sent>? sent) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: WaterHeaterCard(
                slot: SlotConfig(
                    entityId: ent.entityId, widgetType: sent == null ? 'ha_sensor' : 'ha_control', size: WidgetSize.medium),
                entity: ent,
                accentColor: Colors.white,
                hasCustomAccent: false,
                isUnlisted: false,
                controls: sent == null ? null : WaterHeaterControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
              ),
            ),
          ),
        ),
      );

  test('what a water heater lists, and what the controls send', () {
    expect(waterHeaterOperations({'operation_list': ['eco', '', 2, 'heat_pump']}), ['eco', 'heat_pump']);
    expect(waterHeaterOperationLabel('heat_pump'), 'Heat pump');
    expect(waterHeaterOperationLabel('High demand'), 'High demand');
    final sent = <_Sent>[];
    final c = WaterHeaterControls.forHaEntity(makeWh(), dispatch: (s, d) => sent.add((s, d)));
    c.onSetTemperature!(52.5);
    c.onSetOperation!('heat_pump');
    c.onSetAway!(true);
    c.onTurnOn!();
    c.onTurnOff!();
    expect(_flat(sent), [
      ['set_temperature', {'temperature': 52.5}],
      ['set_operation_mode', {'operation_mode': 'heat_pump'}],
      ['set_away_mode', {'away_mode': true}],
      ['turn_on', <String, dynamic>{}],
      ['turn_off', <String, dynamic>{}],
    ]);
    expect(WaterHeaterControls.forHaEntity(makeWh(caps: const {'target_temperature'})).onSetAway, isNull);
  });

  testWidgets('water heater card: a tap opens the popup and sends nothing', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(whCard(makeWh(), sent));
    await tester.pump();
    expect(find.byKey(const Key('water_heater_card_more_icon')), findsOneWidget);
    await tester.tap(find.byKey(const Key('water_heater_card')));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_pages')), findsOneWidget);
    expect(sent, isEmpty, reason: 'cutting the hot water by brushing the glass is too easy');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(whCard(makeWh(controllable: false), null));
    await tester.pump();
    expect(find.byKey(const Key('water_heater_card_more_icon')), findsNothing);
    await tester.tap(find.byKey(const Key('water_heater_card')));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('water_heater_popup_pages')), findsNothing);
  });

  testWidgets('water heater popup: page 1 is the setpoint alone when the modes have a page; one call after the last tap', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(whPopup(makeWh(), sent));
    await settle(tester);
    expect(find.text('51°C'), findsOneWidget, reason: 'now');
    expect(find.text('48.3°C'), findsOneWidget, reason: 'the target');
    await tester.tap(find.byKey(const Key('water_heater_popup_target_plus')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('water_heater_popup_target_plus')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(_flat(sent), [
      ['set_temperature', {'temperature': 50.3}],
    ]);
    // The away switch is not split off from the modes: it is on their page.
    expect(find.byKey(const Key('water_heater_popup_away')), findsNothing);
    expect(find.byKey(const Key('water_heater_popup_power')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('water heater popup: the modes are a vertical list, with the away switch and the power button pinned under it', (tester) async {
    final sent = <_Sent>[];
    // Two modes without `off`, away and a power button.
    final switchHeater = makeWh(attrs: {...whAttrs, 'operation_list': ['eco', 'electric']});
    await tester.pumpWidget(whPopup(switchHeater, sent));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_target_plus')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    final eco = tester.getRect(find.byKey(const Key('water_heater_popup_mode_0')));
    final electric = tester.getRect(find.byKey(const Key('water_heater_popup_mode_1')));
    final away = tester.getRect(find.byKey(const Key('water_heater_popup_away')));
    final power = tester.getRect(find.byKey(const Key('water_heater_popup_power')));
    expect(electric.top, greaterThan(eco.bottom - 1), reason: 'the modes one under the other');
    expect(eco.height, lessThanOrEqualTo(48));
    expect(away.top, greaterThan(electric.bottom), reason: 'the away switch and power button are under the list');
    expect(away.top, power.top, reason: 'side by side');
    expect(away.height, greaterThanOrEqualTo(44));
    await tester.tap(find.byKey(const Key('water_heater_popup_away')));
    await tester.tap(find.byKey(const Key('water_heater_popup_power')));
    expect(_flat(sent), [
      ['set_away_mode', {'away_mode': true}],
      ['turn_off', <String, dynamic>{}],
    ]);

    // Many modes: only the list scrolls, and the pinned buttons stay where they are.
    sent.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(whPopup(makeWh(attrs: {...whAttrs, 'operation_list': [for (var i = 0; i < 12; i++) 'mode $i']}), sent));
    await settle(tester);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    final pinnedBefore = tester.getRect(find.byKey(const Key('water_heater_popup_away'))).top;
    expect(find.byKey(const Key('water_heater_popup_mode_11')).hitTestable(), findsNothing);
    await tester.drag(find.byKey(const Key('water_heater_popup_mode_list')), const Offset(0, -2000));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_mode_11')).hitTestable(), findsOneWidget);
    expect(tester.getRect(find.byKey(const Key('water_heater_popup_away'))).top, pinnedBefore);
    expect(tester.takeException(), isNull);
  });

  testWidgets('water heater popup: with few modes the away switch is in the row on page 1', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(whPopup(makeWh(attrs: {...whAttrs, 'operation_list': ['eco', 'off']}), sent));
    await settle(tester);
    final target = tester.getRect(find.byKey(const Key('water_heater_popup_target_plus')));
    final away = tester.getRect(find.byKey(const Key('water_heater_popup_away')));
    expect(away.top, greaterThanOrEqualTo(target.bottom));
    expect(away.height, greaterThanOrEqualTo(44));
    await tester.tap(find.byKey(const Key('water_heater_popup_away')));
    expect(_flat(sent), [
      ['set_away_mode', {'away_mode': true}],
    ]);
  });

  testWidgets('a water heater with no modes is on, not unavailable, and its step buttons are not huge', (tester) async {
    final sent = <_Sent>[];
    final target = makeWh(
        state: 'unknown',
        caps: const {'target_temperature'},
        attrs: const {'min_temp': 37.8, 'max_temp': 60.0, 'temperature': 50.0, 'current_temperature': 47.8});
    expect(waterHeaterUnavailable(target.state, target.attributes), isFalse);
    expect(waterHeaterUnavailable('unknown', {'operation_mode': 'eco'}), isTrue, reason: 'unknown with modes is unknown');
    expect(waterHeaterUnavailable('unavailable', const {}), isTrue);
    expect(waterHeaterModeLabel(target.state, target.attributes), 'On');
    await tester.pumpWidget(whPopup(target, sent));
    await settle(tester);
    expect(find.text('Unavailable'), findsNothing);
    expect(find.text('On'), findsOneWidget);
    for (final k in ['water_heater_popup_target_minus', 'water_heater_popup_target_plus']) {
      final r = tester.getRect(find.byKey(Key(k)));
      expect(r.height, lessThanOrEqualTo(110), reason: k);
      expect(r.height, greaterThanOrEqualTo(60), reason: k);
    }
    // Centred in the page, not stuck to the top.
    final page = tester.getRect(find.byKey(const Key('water_heater_popup_pages')));
    final plus = tester.getRect(find.byKey(const Key('water_heater_popup_target_plus')));
    expect(plus.center.dy, greaterThan(page.center.dy - 40));
    await tester.tap(find.byKey(const Key('water_heater_popup_target_plus')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(_flat(sent), [
      ['set_temperature', {'temperature': 50.5}],
    ]);
  });

  testWidgets('a header with no reading shows the state, not "--"', (tester) async {
    await tester.pumpWidget(humPopup(makeHum(attrs: {...humAttrs, 'current_humidity': null}), <_Sent>[]));
    await settle(tester);
    expect(find.text('--'), findsNothing);
    expect(find.byKey(const Key('humidifier_popup_current')), findsNothing);
    expect(find.text('Humidifying'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(whPopup(makeWh(attrs: {...whAttrs, 'current_temperature': null}), <_Sent>[]));
    await settle(tester);
    expect(find.text('--'), findsNothing);
    expect(find.byKey(const Key('water_heater_popup_current')), findsNothing);
  });

  testWidgets('water heater popup: seven modes are page 2 as a list with the active one lit; scroll to one and pick it', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(whPopup(makeWh(), sent));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_mode_list')), findsNothing);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_mode_list')), findsOneWidget);
    expect(find.text('Eco'), findsOneWidget, reason: 'the first modes are there');
    // Heat pump is the fifth: scroll to it.
    await tester.dragUntilVisible(
        find.byKey(const Key('water_heater_popup_mode_4')), find.byKey(const Key('water_heater_popup_mode_list')), const Offset(0, -80));
    await settle(tester);
    expect(find.text('Heat pump'), findsOneWidget);
    await tester.tap(find.byKey(const Key('water_heater_popup_mode_4')));
    expect(_flat(sent), [
      ['set_operation_mode', {'operation_mode': 'heat_pump'}],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('water heater popup: with a few modes they join the row; off is one big Turn on button', (tester) async {
    final sent = <_Sent>[];
    final few = {...whAttrs, 'operation_list': ['eco', 'off']};
    await tester.pumpWidget(whPopup(makeWh(attrs: few), sent));
    await settle(tester);
    // One page: the away switch and both modes in the row.
    expect(find.byKey(const Key('water_heater_popup_mode_0')), findsOneWidget);
    expect(find.byKey(const Key('water_heater_popup_mode_1')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_target_plus')), findsOneWidget, reason: 'still the only page');
    await tester.tap(find.byKey(const Key('water_heater_popup_mode_1')));
    expect(_flat(sent), [
      ['set_operation_mode', {'operation_mode': 'off'}],
    ]);

    sent.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(whPopup(makeWh(state: 'off', attrs: {...whAttrs, 'operation_mode': 'off'}), sent));
    await settle(tester);
    expect(find.byKey(const Key('water_heater_popup_target_plus')), findsNothing);
    await tester.tap(find.byKey(const Key('water_heater_popup_turn_on')));
    expect(_flat(sent), [
      ['turn_on', <String, dynamic>{}],
    ]);
  });

  testWidgets('every page of every humidifier and water heater fits 170x320', (tester) async {
    final hums = [
      makeHum(),
      makeHum(state: 'off'),
      makeHum(caps: {...humCaps, 'mode'}, attrs: {...humAttrs, 'available_modes': ['a', 'b', 'c', 'd'], 'mode': 'a'}),
      makeHum(caps: const {'toggle'}, attrs: const {}),
    ];
    for (final h in hums) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(humPopup(h, <_Sent>[]));
      await settle(tester);
      for (var i = 0; i < 3; i++) {
        expect(tester.takeException(), isNull, reason: '${h.state} ${h.capabilities}');
        PopupNavigation.handleStep(1);
        await settle(tester);
      }
    }
    final whs = [
      makeWh(),
      makeWh(state: 'off'),
      makeWh(attrs: {...whAttrs, 'operation_list': ['eco', 'off']}),
      makeWh(caps: const {'target_temperature', 'turn_on', 'turn_off'}, attrs: {...whAttrs, 'operation_list': <String>[]}),
      makeWh(caps: const {'operation_mode'}, attrs: whAttrs),
    ];
    for (final w in whs) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(whPopup(w, <_Sent>[]));
      await settle(tester);
      for (var i = 0; i < 3; i++) {
        expect(tester.takeException(), isNull, reason: '${w.state} ${w.capabilities}');
        PopupNavigation.handleStep(1);
        await settle(tester);
      }
    }
  });
}

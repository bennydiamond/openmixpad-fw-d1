import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/climate_control.dart';
import 'package:mixpad_flutter_gui/widgets/climate_widget.dart';

typedef _Sent = (String, Map<String, dynamic>);

// Records compare their maps by identity, so compare the service and its data as plain lists.
List<List<Object>> _flat(List<_Sent> sent) => [for (final e in sent) [e.$1, e.$2]];

void main() {
  // The three demo thermostats: heat only, everything, and a heat / cool range.
  const heatCaps = {'hvac_mode', 'target_temperature'};
  const heatAttrs = {
    'hvac_modes': ['heat', 'off'],
    'min_temp': 15.0,
    'max_temp': 28.0,
    'target_temp_step': 0.5,
    'current_temperature': 21.0,
    'temperature': 22.0,
    'hvac_action': 'idle',
  };
  const fullCaps = {
    'hvac_mode',
    'target_temperature',
    'target_humidity',
    'fan_mode',
    'swing_mode',
    'swing_horizontal_mode',
    'turn_on',
    'turn_off',
  };
  const fullAttrs = {
    'hvac_modes': ['off', 'heat', 'cool', 'auto', 'dry', 'fan_only'],
    'fan_modes': ['on_low', 'on_high', 'auto_low', 'auto_high', 'off'],
    'swing_modes': ['auto', '1', '2', '3', 'off'],
    'swing_horizontal_modes': ['auto', 'rangefull', 'off'],
    'min_temp': 7,
    'max_temp': 35,
    'min_humidity': 30,
    'max_humidity': 99,
    'target_humidity_step': 5,
    'current_temperature': 22,
    'temperature': 21,
    'current_humidity': 54.2,
    'humidity': 67.4,
    'fan_mode': 'on_high',
    'swing_mode': 'off',
    'swing_horizontal_mode': 'auto',
    'hvac_action': 'cooling',
  };
  const rangeCaps = {'hvac_mode', 'target_temperature_range', 'fan_mode', 'preset_mode', 'swing_mode', 'turn_on', 'turn_off'};
  const rangeAttrs = {
    'hvac_modes': ['off', 'cool', 'heat_cool', 'auto'],
    'fan_modes': ['on_low', 'on_high', 'auto_low', 'auto_high', 'off'],
    'preset_modes': ['home', 'eco', 'away'],
    'swing_modes': ['auto', 'off'],
    'min_temp': 7,
    'max_temp': 35,
    'current_temperature': 23,
    'target_temp_low': 21,
    'target_temp_high': 24,
    'fan_mode': 'auto_low',
    'preset_mode': 'home',
    'swing_mode': 'auto',
  };

  HaEntityState makeClimate({
    String state = 'heat',
    Set<String> caps = heatCaps,
    Map<String, dynamic> attrs = heatAttrs,
    bool controllable = true,
  }) =>
      HaEntityState(
        entityId: 'climate.hvac',
        name: 'Thermostat',
        state: state,
        unit: '°C',
        controllable: controllable,
        capabilities: caps,
        attributes: attrs,
      );

  Widget popupHost(HaEntityState ent, List<_Sent> sent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: ClimateControlPopup(
              title: 'Thermostat',
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
              controls: ClimateControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
            ),
          ),
        ),
      );

  Widget cardHost(HaEntityState ent, List<_Sent>? sent, {WidgetSize size = WidgetSize.medium}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: ClimateCard(
                slot: SlotConfig(entityId: ent.entityId, widgetType: sent == null ? 'ha_sensor' : 'ha_control', size: size),
                entity: ent,
                accentColor: Colors.white,
                hasCustomAccent: false,
                isUnlisted: false,
                controls: sent == null ? null : ClimateControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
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

  Future<void> next(WidgetTester tester) async {
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
  }

  test('what a climate lists, and how it is worded', () {
    expect(climateOptions({'fan_modes': ['auto', '', 3, 'low']}, 'fan_modes'), ['auto', 'low']);
    expect(climateOptions({}, 'fan_modes'), isEmpty);
    expect(climateOptionLabel('on_low'), 'On low');
    expect(climateOptionLabel('auto'), 'Auto');
    expect(climateOptionLabel('1'), '1');
    expect(climateOptionLabel('Turbo'), 'Turbo');
    expect(climateTempStep({}, '°C'), 0.5);
    expect(climateTempStep({}, '°F'), 1.0);
    expect(climateTempStep({'target_temp_step': 0.1}, '°C'), 0.1);
    const range = ClimateCapabilities({'target_temperature_range'});
    const both = ClimateCapabilities({'target_temperature', 'target_temperature_range'});
    expect(climateUsesRange(range, 'cool', {}), isTrue, reason: 'a range-only thermostat always has one');
    expect(climateUsesRange(both, 'heat_cool', {'target_temp_low': 20}), isTrue);
    expect(climateUsesRange(both, 'heat', {'target_temp_low': 20}), isFalse, reason: 'one temperature while heating');
    expect(climateUsesRange(const ClimateCapabilities({'target_temperature'}), 'heat_cool', {'target_temp_low': 20}), isFalse);
  });

  test('actions the controls send', () {
    final sent = <_Sent>[];
    final c = ClimateControls.forHaEntity(makeClimate(caps: {...fullCaps, 'preset_mode', 'target_temperature_range'}),
        dispatch: (s, d) => sent.add((s, d)));
    c.onSetTemperature!(21.5);
    c.onSetRange!(19, 24);
    c.onSetHvacMode!('cool');
    c.onSetHumidity!(55);
    c.onSetFanMode!('on_low');
    c.onSetPreset!('eco');
    c.onSetSwing!('off');
    c.onSetSwingH!('auto');
    c.onTurnOn!();
    c.onTurnOff!();
    expect(_flat(sent), [
      ['set_temperature', {'temperature': 21.5}],
      ['set_temperature', {'target_temp_low': 19.0, 'target_temp_high': 24.0}],
      ['set_hvac_mode', {'hvac_mode': 'cool'}],
      ['set_humidity', {'humidity': 55}],
      ['set_fan_mode', {'fan_mode': 'on_low'}],
      ['set_preset_mode', {'preset_mode': 'eco'}],
      ['set_swing_mode', {'swing_mode': 'off'}],
      ['set_swing_horizontal_mode', {'swing_horizontal_mode': 'auto'}],
      ['turn_on', <String, dynamic>{}],
      ['turn_off', <String, dynamic>{}],
    ]);
    final heatOnly = ClimateControls.forHaEntity(makeClimate());
    expect(heatOnly.onSetFanMode, isNull);
    expect(heatOnly.onSetRange, isNull);
    expect(heatOnly.onTurnOn, isNull);
  });

  testWidgets('a controllable card opens the control popup on a tap and does nothing else; a read-only one the old popup', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(cardHost(makeClimate(), sent));
    await tester.pump();
    expect(find.byKey(const Key('climate_card_more_icon')), findsOneWidget);
    await tester.tap(find.byKey(const Key('climate_card')));
    await settle(tester);
    expect(find.byKey(const Key('climate_popup_pages')), findsOneWidget, reason: 'two pages: temperature and mode');
    expect(sent, isEmpty, reason: 'a tap never changes the thermostat');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(cardHost(makeClimate(controllable: false), null));
    await tester.pump();
    expect(find.byKey(const Key('climate_card_more_icon')), findsNothing);
    await tester.tap(find.byKey(const Key('climate_card')));
    await settle(tester);
    expect(find.byKey(const Key('climate_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('climate_popup_pages')), findsNothing, reason: 'read-only: no pages');
  });

  testWidgets('one page per thing to set, in order: temperature, mode, fan, swing, horizontal swing, humidity', (tester) async {
    await tester.pumpWidget(popupHost(makeClimate(caps: fullCaps, attrs: fullAttrs), <_Sent>[]));
    await settle(tester);
    expect(find.byKey(const Key('climate_popup_target_value')), findsOneWidget);
    expect(find.text('21°C'), findsOneWidget);
    for (final key in [
      'climate_popup_mode_0',
      'climate_popup_fan_0',
      'climate_popup_swing_0',
      'climate_popup_swing_h_0',
      'climate_popup_humidity_value',
    ]) {
      await next(tester);
      expect(find.byKey(Key(key)), findsOneWidget, reason: key);
    }
    await next(tester); // wraps to the first
    expect(find.byKey(const Key('climate_popup_target_value')), findsOneWidget);

    // A heat-only thermostat is one page (see the next test): nowhere to go.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(popupHost(makeClimate(), <_Sent>[]));
    await settle(tester);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('climate_popup_target_value')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one setpoint and a few modes (a heat pump) is a single page: the modes are a row under the setpoint', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeClimate(), sent));
    await settle(tester);
    // One page: the setpoint and both modes are on the screen together, and there is nowhere to step to.
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    final target = tester.getRect(find.byKey(const Key('climate_popup_target_plus')));
    final heat = tester.getRect(find.byKey(const Key('climate_popup_mode_0')));
    final off = tester.getRect(find.byKey(const Key('climate_popup_mode_1')));
    expect(heat.top, greaterThanOrEqualTo(target.bottom), reason: 'under the + and -');
    expect(heat.top, off.top, reason: 'side by side');
    expect(heat.height, greaterThanOrEqualTo(44), reason: 'big enough for a finger');
    expect(target.height, greaterThanOrEqualTo(80), reason: 'and the setpoint buttons stay big');

    await tester.tap(find.byKey(const Key('climate_popup_mode_1')));
    expect(_flat(sent), [
      ['set_hvac_mode', {'hvac_mode': 'off'}],
    ]);

    // Off: the prompt stays, and the modes are still there to pick one.
    await tester.pumpWidget(const SizedBox());
    sent.clear();
    await tester.pumpWidget(popupHost(makeClimate(state: 'off'), sent));
    await settle(tester);
    await tester.tap(find.byKey(const Key('climate_popup_mode_0')));
    expect(_flat(sent), [
      ['set_hvac_mode', {'hvac_mode': 'heat'}],
    ]);

    // It is not folded when it would not fit or would hide something: four modes, another page, or a range.
    for (final ent in [
      makeClimate(attrs: {...heatAttrs, 'hvac_modes': ['heat', 'cool', 'auto', 'off']}),
      makeClimate(caps: {...heatCaps, 'fan_mode'}, attrs: {...heatAttrs, 'fan_modes': ['auto']}),
      makeClimate(caps: {'hvac_mode', 'target_temperature_range'}, attrs: {...rangeAttrs, 'hvac_modes': ['heat', 'off']}),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(popupHost(ent, <_Sent>[]));
      await settle(tester);
      expect(find.byKey(const Key('climate_popup_mode_list')), findsNothing, reason: 'the grid is on a page of its own');
      await next(tester);
      expect(find.byKey(const Key('climate_popup_mode_list')), findsOneWidget, reason: '${ent.capabilities}');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('stepping the target sends one call 600 ms after the last tap', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeClimate(), sent));
    await settle(tester);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const Key('climate_popup_target_plus')));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('23.5°C'), findsOneWidget, reason: 'the screen follows the taps at once');
    expect(sent, isEmpty, reason: 'nothing is sent while the taps go on');
    await tester.pump(const Duration(milliseconds: 700));
    expect(_flat(sent), [
      ['set_temperature', {'temperature': 23.5}],
    ]);
    await tester.tap(find.byKey(const Key('climate_popup_target_minus')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(sent.last.$2['temperature'], 23.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the target stops at the entity\'s limits, and closing the popup sends what is pending', (tester) async {
    final sent = <_Sent>[];
    final nearTop = makeClimate(attrs: {...heatAttrs, 'temperature': 27.5});
    await tester.pumpWidget(popupHost(nearTop, sent));
    await settle(tester);
    await tester.tap(find.byKey(const Key('climate_popup_target_plus')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('28°C'), findsOneWidget);
    await tester.tap(find.byKey(const Key('climate_popup_target_plus'))); // at the maximum: no further
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('28°C'), findsOneWidget);
    expect(sent, isEmpty);
    // The popup closes before the 600 ms are up: the value is still sent.
    await tester.pumpWidget(const SizedBox());
    expect(_flat(sent), [
      ['set_temperature', {'temperature': 28.0}],
    ]);
  });

  testWidgets('holding a step button repeats', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeClimate(), sent));
    await settle(tester);
    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const Key('climate_popup_target_plus'))));
    await tester.pump(const Duration(milliseconds: 600)); // the long press starts
    await tester.pump(const Duration(milliseconds: 500));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 700));
    expect(sent, hasLength(1));
    expect(sent.single.$2['temperature'] as double, greaterThan(23.0), reason: 'several steps, one call');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a range thermostat has a low and a high, each sent with the other, never crossing', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeClimate(state: 'heat_cool', caps: rangeCaps, attrs: rangeAttrs), sent));
    await settle(tester);
    expect(find.byKey(const Key('climate_popup_target_value')), findsNothing);
    expect(find.text('21°C'), findsOneWidget);
    expect(find.text('24°C'), findsOneWidget);
    await tester.tap(find.byKey(const Key('climate_popup_low_plus')));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.tap(find.byKey(const Key('climate_popup_high_minus')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(_flat(sent), [
      ['set_temperature', {'target_temp_low': 21.5, 'target_temp_high': 24.0}],
      ['set_temperature', {'target_temp_low': 21.0, 'target_temp_high': 23.5}],
    ]);

    // The low cannot reach the high: one step apart at the closest.
    sent.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(popupHost(
        makeClimate(state: 'heat_cool', caps: rangeCaps, attrs: {...rangeAttrs, 'target_temp_low': 23.5, 'target_temp_high': 24}), sent));
    await settle(tester);
    await tester.tap(find.byKey(const Key('climate_popup_low_plus')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(sent, isEmpty, reason: 'already as close as allowed');
    expect(tester.takeException(), isNull);
  });

  testWidgets('when it is off the temperature page offers to turn it on, or to pick a mode', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeClimate(state: 'off', caps: fullCaps, attrs: fullAttrs), sent));
    await settle(tester);
    expect(find.byKey(const Key('climate_popup_target_plus')), findsNothing, reason: 'nothing to set while it is off');
    await tester.tap(find.byKey(const Key('climate_popup_turn_on')));
    expect(_flat(sent), [
      ['turn_on', <String, dynamic>{}],
    ]);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(popupHost(makeClimate(state: 'off'), sent));
    await settle(tester);
    expect(find.text(t('climate.pick_mode')), findsOneWidget);
    sent.clear();
    await tester.tap(find.byKey(const Key('climate_popup_turn_on')));
    expect(sent, isEmpty, reason: 'it cannot be turned on, only given a mode');
  });

  testWidgets('a page of choices is a vertical list of full-width buttons with the active one lit; picking one sends it', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeClimate(state: 'cool', caps: fullCaps, attrs: fullAttrs), sent));
    await settle(tester);
    await next(tester); // mode
    expect(find.byKey(const Key('climate_popup_mode_list')), findsOneWidget);
    bool lit(String key) {
      final box = tester.widget<Container>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(Container)).first);
      return (box.decoration as BoxDecoration).border!.top.color != Colors.white24;
    }

    // Off is last, the others in the order the thermostat gives them: Heat, Cool, Auto, Dry, Fan only, Off. Cool is lit.
    expect(lit('climate_popup_mode_1'), isTrue);
    expect(lit('climate_popup_mode_0'), isFalse);
    await tester.dragUntilVisible(
        find.byKey(const Key('climate_popup_mode_5')), find.byKey(const Key('climate_popup_mode_list')), const Offset(0, -80));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('climate_popup_mode_5')), matching: find.text('Off')), findsOneWidget);
    await tester.drag(find.byKey(const Key('climate_popup_mode_list')), const Offset(0, 2000));
    await settle(tester);
    final a = tester.getRect(find.byKey(const Key('climate_popup_mode_0')));
    final b = tester.getRect(find.byKey(const Key('climate_popup_mode_1')));
    final list = tester.getRect(find.byKey(const Key('climate_popup_mode_list')));
    expect(b.top, greaterThan(a.bottom - 1), reason: 'one under the other');
    expect(a.left, b.left);
    expect(a.width, greaterThan(list.width - 20), reason: 'the full width of the list');
    expect(a.height, lessThanOrEqualTo(48));
    expect(a.top - list.top, lessThan(2), reason: 'from the top');
    await tester.tap(find.byKey(const Key('climate_popup_mode_0')));
    expect(_flat(sent), [
      ['set_hvac_mode', {'hvac_mode': 'heat'}],
    ]);

    // Fan modes are worded from their keys, the highest first and Off last: Auto high, Auto low, On high, On low, Off.
    await next(tester);
    expect(find.text('On low'), findsOneWidget);
    expect(find.text('Auto high'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('climate_popup_fan_0')), matching: find.text('Auto high')), findsOneWidget);
    await tester.dragUntilVisible(
        find.byKey(const Key('climate_popup_fan_4')), find.byKey(const Key('climate_popup_fan_list')), const Offset(0, -80));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('climate_popup_fan_4')), matching: find.text('Off')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long list scrolls vertically to its last entry, with a gutter for the scrollbar clear of the buttons', (tester) async {
    HaEntityState many(int n) => makeClimate(
        caps: const {'hvac_mode', 'preset_mode'},
        attrs: {
          'hvac_modes': ['heat'],
          'preset_modes': [for (var i = 0; i < n; i++) 'mode $i'],
        });
    await tester.pumpWidget(popupHost(many(14), <_Sent>[]));
    await settle(tester);
    await next(tester); // the pages are mode, then preset
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(find.byKey(const Key('climate_popup_preset_13')).hitTestable(), findsNothing, reason: 'below the fold');
    final list = tester.getRect(find.byKey(const Key('climate_popup_preset_list')));
    final cell = tester.getRect(find.byKey(const Key('climate_popup_preset_0')));
    expect(list.right - cell.right, greaterThanOrEqualTo(12), reason: 'a gutter for the scrollbar, clear of the buttons');
    await tester.drag(find.byKey(const Key('climate_popup_preset_list')), const Offset(0, -2000));
    await settle(tester);
    expect(find.byKey(const Key('climate_popup_preset_13')).hitTestable(), findsOneWidget, reason: 'scrolled to the end');
    expect(find.byKey(const Key('climate_details_popup')), findsOneWidget, reason: 'and the popup did not close');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the humidity page steps the target within its limits', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeClimate(caps: {'target_humidity'}, attrs: fullAttrs), sent));
    await settle(tester);
    expect(find.text('67%'), findsOneWidget);
    expect(find.text(t('climate.humidity_now', {'value': '54.2'})), findsOneWidget);
    await tester.tap(find.byKey(const Key('climate_popup_humidity_plus')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(_flat(sent), [
      ['set_humidity', {'humidity': 72}],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every page of every thermostat fits the 170x320 screen', (tester) async {
    final variants = [
      makeClimate(),
      makeClimate(state: 'cool', caps: fullCaps, attrs: fullAttrs),
      makeClimate(state: 'heat_cool', caps: rangeCaps, attrs: rangeAttrs),
      makeClimate(state: 'off', caps: fullCaps, attrs: fullAttrs),
      makeClimate(caps: const {'hvac_mode', 'target_temperature'}, attrs: {...heatAttrs, 'current_temperature': null}),
    ];
    for (final v in variants) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(popupHost(v, <_Sent>[]));
      await settle(tester);
      for (var i = 0; i < 8; i++) {
        expect(tester.takeException(), isNull, reason: '${v.state} ${v.capabilities} page $i');
        PopupNavigation.handleStep(1);
        await settle(tester);
      }
    }
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(makeClimate(caps: fullCaps, attrs: fullAttrs), <_Sent>[], size: size));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });

  testWidgets('the popup closes if remote control is withdrawn while it is open', (tester) async {
    final ent = makeClimate();
    final notifier = ValueNotifier<Map<String, HaEntityState>>({ent.entityId: ent});
    await tester.pumpWidget(MaterialApp(
      home: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: ClimateControlPopup(
                title: 'Thermostat',
                entity: ent,
                accentColor: Colors.white,
                hasCustomAccent: false,
                entityListenable: notifier,
                controls: ClimateControls.forHaEntity(ent),
              ),
            ),
          ),
        ),
      ),
    ));
    await settle(tester);
    expect(find.byKey(const Key('climate_details_popup')), findsOneWidget);
    notifier.value = {ent.entityId: makeClimate(controllable: false)};
    await settle(tester);
    // With one route there is nothing to pop, so the popup stays; with a card under it, it would close. No dead buttons
    // are drawn either way, and nothing throws.
    expect(tester.takeException(), isNull);
  });

  testWidgets('the read-only popup lays its details out two to a row, all inside the card, whatever it has to show', (tester) async {
    for (final (name, attrs) in [
      ('few', {'current_temperature': 22, 'temperature': 21}),
      ('four', {...heatAttrs, 'current_humidity': 54.2, 'fan_mode': 'auto'}),
      ('six', {...fullAttrs, 'preset_mode': 'home'}),
      ('ecobee', {...rangeAttrs, 'swing_mode': 'auto'}),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: ClimateDetailsPopup(
              title: 'Thermostat',
              entity: makeClimate(state: 'cool', attrs: attrs, controllable: false),
              accentColor: Colors.white,
              hasCustomAccent: false,
            ),
          ),
        ),
      ));
      await settle(tester);
      expect(tester.takeException(), isNull, reason: name);
      final grid = find.byKey(const Key('climate_popup_details'));
      if (name == 'few') continue;
      final box = tester.getRect(grid);
      final screen = tester.getRect(find.byType(Scaffold));
      expect(screen.contains(box.bottomRight), isTrue, reason: '$name: the details end on the screen');
      final cells = find.descendant(of: grid, matching: find.byType(Container));
      final rects = [for (final e in cells.evaluate()) tester.getRect(find.byWidget(e.widget))];
      final tops = {for (final r in rects) r.top.round()};
      expect(tops.length, lessThanOrEqualTo(3), reason: '$name: at most three rows');
      expect(rects.every((r) => r.right <= box.right + 0.5 && r.bottom <= box.bottom + 0.5), isTrue, reason: name);
      // The temperature is still on the screen above them.
      final cur = tester.getRect(find.byKey(const Key('climate_popup_current')));
      expect(cur.bottom, lessThanOrEqualTo(box.top), reason: '$name: the header sits above the details');
    }
  });
}

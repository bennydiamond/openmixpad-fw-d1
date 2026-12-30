import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/fan_widget.dart';

typedef _Sent = (String, Map<String, dynamic>);

// Records compare their maps by identity, so compare the service and its data as plain lists.
List<List<Object>> _flat(List<_Sent> sent) => [for (final e in sent) [e.$1, e.$2]];

void main() {
  const allCaps = {'turn_on', 'turn_off', 'toggle', 'set_speed', 'oscillate', 'direction', 'preset_mode'};

  HaEntityState makeFan({
    String state = 'on',
    Set<String> caps = allCaps,
    Map<String, dynamic> attrs = const {},
    bool controllable = true,
  }) {
    return HaEntityState(
      entityId: 'fan.bedroom',
      name: 'Bedroom fan',
      state: state,
      controllable: controllable,
      capabilities: caps,
      attributes: attrs,
    );
  }

  // A fan with three speeds and presets, and one with a 1% step.
  const threeSpeed = {
    'percentage': 66,
    'percentage_step': 33.333333333333336,
    'oscillating': false,
    'direction': 'forward',
    'preset_mode': 'auto',
    'preset_modes': ['auto', 'sleep', 'turbo'],
  };
  const fine = {'percentage': 40, 'percentage_step': 1};

  Widget cardHost(HaEntityState ent, List<_Sent> sent, {WidgetSize size = WidgetSize.medium}) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: FanCard(
              slot: SlotConfig(entityId: ent.entityId, widgetType: 'ha_control', size: size),
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
              isUnlisted: false,
              controls: FanControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
            ),
          ),
        ),
      ),
    );
  }

  Widget popupHostBody(HaEntityState ent, List<_Sent> sent) => SizedBox(
        width: 170,
        height: 320,
        child: FanDetailsPopup(
          title: 'Bedroom fan',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: FanControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
        ),
      );

  Widget popupHost(HaEntityState ent, List<_Sent> sent) {
    return MaterialApp(
      home: Center(
        child: SizedBox(
          width: 170,
          height: 320,
          child: FanDetailsPopup(
            title: 'Bedroom fan',
            entity: ent,
            accentColor: Colors.white,
            hasCustomAccent: false,
            controls: FanControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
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

  test('speed levels of a fan with a few fixed speeds', () {
    expect(fanHasDiscreteSpeeds({'percentage_step': 33.333333333333336}), isTrue);
    expect(fanHasDiscreteSpeeds({'percentage_step': 20}), isTrue);
    expect(fanHasDiscreteSpeeds({'percentage_step': 10}), isFalse);
    expect(fanHasDiscreteSpeeds({}), isFalse, reason: 'a fan that does not say has a slider');
    expect(fanSpeedLevels({'percentage_step': 33.333333333333336}), [33, 67, 100]);
    expect(fanSpeedLevels({'percentage_step': 25}), [25, 50, 75, 100]);
    expect(fanSpeedLevels({'percentage_step': 50}), [50, 100]);
    expect(fanPresetModes({'preset_modes': ['a', '', 3, 'b']}), ['a', 'b']);
    expect(fanPresetModes({}), isEmpty);
  });

  test('which speed a percentage is: the nearest level, so 67% on a 3-speed fan is Medium', () {
    const three = {'percentage_step': 33.333333333333336};
    expect([for (final p in [0, 33, 34, 50, 66, 67, 83, 100]) fanSpeedIndex({...three, 'percentage': p})],
        [0, 1, 1, 1, 2, 2, 2, 3]); // 50 and 83 sit halfway: the slower one
    expect(fanSpeedIndex({...three}), 0, reason: 'no percentage');
    expect([for (final p in [25, 50, 75, 100]) fanSpeedIndex({'percentage_step': 25, 'percentage': p})], [1, 2, 3, 4]);
    expect(fanSpeedText({...three, 'percentage': 67}), 'Speed 2 of 3');
  });

  testWidgets('the lit entry is the fan\'s speed, and Off is worded Off whatever state the fan is in', (tester) async {
    Future<void> show(Map<String, dynamic> attrs, {Map<String, String> labels = const {}}) async {
      final fan = makeFan(attrs: attrs);
      await tester.pumpWidget(popupHost(
          HaEntityState(
              entityId: fan.entityId,
              name: fan.name,
              state: 'on',
              controllable: true,
              capabilities: allCaps,
              attributes: attrs,
              labels: labels),
          <_Sent>[]));
      await settle(tester);
    }

    bool lit(String key) {
      final box = tester.widget<Container>(find
          .descendant(of: find.byKey(Key(key)), matching: find.byType(Container))
          .first);
      return (box.decoration as BoxDecoration).border!.top.color != Colors.white24;
    }

    await show({...threeSpeed, 'percentage': 67}, labels: const {'state': 'On'});
    expect(lit('fan_popup_speed_2'), isTrue);
    expect(lit('fan_popup_speed_3'), isFalse);
    expect(lit('fan_popup_speed_1'), isFalse);
    expect(lit('fan_popup_off_btn'), isFalse);
    expect(find.descendant(of: find.byKey(const Key('fan_popup_off_btn')), matching: find.text('Off')), findsOneWidget,
        reason: 'the Off entry must not borrow the word for the current state ("On")');
  });

  test('preset names are shown capitalised, as Home Assistant shows them', () {
    expect(fanPresetLabel('auto'), 'Auto');
    expect(fanPresetLabel('sleep mode'), 'Sleep mode');
    expect(fanPresetLabel('Turbo'), 'Turbo');
    expect(fanPresetLabel('Eco-AI'), 'Eco-AI', reason: 'a name that already has capitals is left alone');
    expect(fanPresetLabel(''), '');
  });

  test('actions the controls send', () {
    final sent = <_Sent>[];
    final c = FanControls.forHaEntity(makeFan(), dispatch: (s, d) => sent.add((s, d)));
    c.onToggle!();
    c.onSetPercentage!(150);
    c.onOscillate!(true);
    c.onSetDirection!('reverse');
    c.onSetPreset!('sleep');
    expect(_flat(sent), [
      ['toggle', <String, dynamic>{}],
      ['set_percentage', {'percentage': 100}],
      ['oscillate', {'oscillating': true}],
      ['set_direction', {'direction': 'reverse'}],
      ['set_preset_mode', {'preset_mode': 'sleep'}],
    ]);

    // A fan that only switches has nothing else to send.
    final basic = FanControls.forHaEntity(makeFan(caps: const {'turn_on', 'turn_off', 'toggle'}));
    expect(basic.onSetPercentage, isNull);
    expect(basic.onOscillate, isNull);
    expect(basic.onSetDirection, isNull);
    expect(basic.onSetPreset, isNull);
  });

  testWidgets('a tap switches the fan, a long press opens the popup', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(cardHost(makeFan(attrs: threeSpeed), sent));
    await tester.pump();
    expect(find.byKey(const Key('fan_card_more_icon')), findsOneWidget);

    await tester.tap(find.byKey(const Key('fan_card')));
    await tester.pump();
    expect(_flat(sent), [['toggle', <String, dynamic>{}]]);
    expect(find.byKey(const Key('fan_details_popup')), findsNothing, reason: 'a tap does not open the popup');

    await tester.longPress(find.byKey(const Key('fan_card')));
    await settle(tester);
    expect(find.byKey(const Key('fan_details_popup')), findsOneWidget);
    expect(sent, hasLength(1), reason: 'a long press does not switch it');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap does nothing while the fan is offline or unknown', (tester) async {
    for (final state in ['unavailable', 'unknown']) {
      final sent = <_Sent>[];
      await tester.pumpWidget(cardHost(makeFan(state: state), sent));
      await tester.pump();
      await tester.tap(find.byKey(const Key('fan_card')));
      await tester.pump();
      expect(sent, isEmpty, reason: state);
    }
  });

  testWidgets('without remote control a tap still opens the read-only popup', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 320,
          child: FanCard(
            slot: SlotConfig(entityId: 'fan.bedroom', widgetType: 'fan', size: WidgetSize.medium),
            entity: makeFan(attrs: threeSpeed, controllable: false),
            accentColor: Colors.white,
            hasCustomAccent: false,
            isUnlisted: false,
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('fan_card_more_icon')), findsNothing);
    await tester.tap(find.byKey(const Key('fan_card')));
    await settle(tester);
    expect(find.byKey(const Key('fan_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_power_btn')), findsNothing, reason: 'read-only has no buttons');
  });

  testWidgets('popup of a three-speed fan: the speeds then Off on page 1, the switches and presets on page 2', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeFan(attrs: threeSpeed), sent));
    await settle(tester);

    expect(find.byKey(const Key('fan_popup_speed_slider')), findsNothing);
    for (final i in [1, 2, 3]) {
      expect(find.byKey(Key('fan_popup_speed_$i')), findsOneWidget);
    }
    expect(find.byKey(const Key('fan_popup_speed_4')), findsNothing);
    expect(find.text('66%'), findsOneWidget);
    // Page 1 is the speed only: no separate power button, none of the switches.
    expect(find.byKey(const Key('fan_popup_power_btn')), findsNothing);
    expect(find.byKey(const Key('fan_popup_oscillate_btn')), findsNothing);
    expect(find.byKey(const Key('fan_popup_presets_btn')), findsNothing);
    final y = (String k) => tester.getCenter(find.byKey(Key(k))).dy;
    expect(y('fan_popup_speed_3'), lessThan(y('fan_popup_speed_2')));
    expect(y('fan_popup_speed_2'), lessThan(y('fan_popup_speed_1')));
    expect(y('fan_popup_speed_1'), lessThan(y('fan_popup_off_btn')));

    await tester.tap(find.byKey(const Key('fan_popup_speed_3')));
    await tester.tap(find.byKey(const Key('fan_popup_speed_1')));
    await tester.tap(find.byKey(const Key('fan_popup_off_btn')));
    expect(_flat(sent), [
      ['set_percentage', {'percentage': 100}],
      ['set_percentage', {'percentage': 33}],
      ['toggle', <String, dynamic>{}],
    ]);

    // Page 2, to the right: Oscillate and Direction on top, the presets filling the rest.
    sent.clear();
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_speed_1')), findsNothing);
    await tester.tap(find.byKey(const Key('fan_popup_oscillate_btn')));
    await tester.tap(find.byKey(const Key('fan_popup_direction_btn')));
    expect(_flat(sent), [
      ['oscillate', {'oscillating': true}],
      ['set_direction', {'direction': 'reverse'}],
    ]);
    expect(y('fan_popup_oscillate_btn'), lessThan(y('fan_popup_preset_0')));
    expect(y('fan_popup_preset_0'), lessThan(y('fan_popup_preset_2')));
    final list = tester.getRect(find.byKey(const Key('fan_popup_preset_list')));
    final box = tester.getRect(find.byKey(const Key('fan_popup_pages')));
    expect(list.bottom, closeTo(box.bottom - 12, 12), reason: 'the presets reach the foot of the page, not a short stack');
    expect(tester.takeException(), isNull);
  });

  testWidgets('popup of a fan with a fine step has a slider that sets the speed when released', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeFan(attrs: fine, caps: const {'turn_on', 'turn_off', 'toggle', 'set_speed'}), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_speed_slider')), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_oscillate_btn')), findsNothing);
    expect(find.byKey(const Key('fan_popup_direction_btn')), findsNothing);
    expect(find.byKey(const Key('fan_popup_presets_btn')), findsNothing);

    final box = tester.getRect(find.byKey(const Key('fan_popup_speed_slider')));
    await tester.tapAt(Offset(box.center.dx, box.top + 4));
    await tester.pump();
    expect(sent.single.$1, 'set_percentage');
    expect(sent.single.$2['percentage'], greaterThan(80));
    expect(sent.single.$2['percentage'], lessThanOrEqualTo(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fan that only switches shows a power button and nothing else', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(
        popupHost(makeFan(state: 'off', caps: const {'turn_on', 'turn_off', 'toggle'}), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_power_btn')), findsOneWidget);
    expect(find.text(t('fan.turn_on')), findsOneWidget, reason: 'the fan is off');
    expect(find.byKey(const Key('fan_popup_speed_slider')), findsNothing);
    expect(find.byKey(const Key('fan_popup_speed_1')), findsNothing);
    await tester.tap(find.byKey(const Key('fan_popup_power_btn')));
    expect(_flat(sent), [['toggle', <String, dynamic>{}]]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the presets are on page 2, the active one lit; picking one sets it', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeFan(attrs: threeSpeed), sent));
    await settle(tester);

    // A swipe to the left reaches it as well as prev / next.
    await tester.drag(find.byKey(const Key('fan_popup_pages')), const Offset(-200, 0));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_preset_list')), findsOneWidget);
    for (final i in [0, 1, 2]) {
      expect(find.byKey(Key('fan_popup_preset_$i')), findsOneWidget);
    }
    await tester.tap(find.byKey(const Key('fan_popup_preset_2')));
    expect(_flat(sent), [
      ['set_preset_mode', {'preset_mode': 'turbo'}],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fan with switches but no presets has them on page 2, filling it; with a power button only, on page 1', (tester) async {
    await tester.pumpWidget(popupHost(
        makeFan(attrs: {...threeSpeed, 'preset_modes': null}, caps: const {'turn_on', 'turn_off', 'toggle', 'set_speed', 'oscillate'}),
        <_Sent>[]));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_pages')), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_oscillate_btn')), findsNothing);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_oscillate_btn')), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_direction_btn')), findsNothing);

    // No speed to share the page with: the switch stays beside the power button, on the one page.
    await tester.pumpWidget(popupHost(
        makeFan(attrs: const {}, caps: const {'turn_on', 'turn_off', 'toggle', 'oscillate'}), <_Sent>[]));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_pages')), findsNothing);
    expect(find.byKey(const Key('fan_popup_power_btn')), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_oscillate_btn')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every control page fits the 170x320 screen', (tester) async {
    final sent = <_Sent>[];
    final variants = [
      makeFan(attrs: threeSpeed),
      makeFan(attrs: {...threeSpeed, 'percentage_step': 25}),
      makeFan(attrs: {...threeSpeed, 'percentage_step': 50, 'preset_modes': ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h']}),
      makeFan(attrs: fine, caps: allCaps),
      makeFan(state: 'off', attrs: const {}),
      makeFan(caps: const {'turn_on', 'turn_off', 'toggle'}),
    ];
    for (final v in variants) {
      await tester.pumpWidget(popupHost(v, sent));
      await settle(tester);
      expect(tester.takeException(), isNull, reason: '${v.capabilities} ${v.attributes}');
    }
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(makeFan(attrs: threeSpeed), sent, size: size));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });

  testWidgets('the buttons wear Home Assistant\'s icons and words for a three-speed fan', (tester) async {
    const path = 'M4 4h16v16H4z';
    final attrs = {
      ...threeSpeed,
      'control_icons': {for (final k in ['speed_1', 'speed_2', 'speed_3', 'oscillate', 'forward', 'reverse']) k: path},
    };
    await tester.pumpWidget(popupHost(makeFan(attrs: attrs), <_Sent>[]));
    await settle(tester);
    expect(find.text(t('fan.speed_low')), findsOneWidget);
    expect(find.text(t('fan.speed_medium')), findsOneWidget);
    expect(find.text(t('fan.speed_high')), findsOneWidget);
    // Every button with an icon from Home Assistant draws it, not the Material one.
    for (final key in ['fan_popup_speed_1', 'fan_popup_speed_3']) {
      expect(find.descendant(of: find.byKey(Key(key)), matching: find.byType(Icon)), findsNothing, reason: key);
    }
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    for (final key in ['fan_popup_oscillate_btn', 'fan_popup_direction_btn']) {
      expect(find.byKey(Key(key)), findsOneWidget, reason: key);
      expect(find.descendant(of: find.byKey(Key(key)), matching: find.byType(Icon)), findsNothing, reason: key);
    }
    // Without them (or for a two-speed fan) the Material icons stand in, and the speeds are numbered.
    await tester.pumpWidget(const SizedBox()); // a new popup, back on page 1
    await tester.pumpWidget(popupHost(makeFan(attrs: {...threeSpeed, 'percentage_step': 50, 'percentage': 50}), <_Sent>[]));
    await settle(tester);
    expect(find.text('2'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('fan_popup_speed_1')), matching: find.byType(Icon)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('prev and next from the LCD mirror cycle the pages, and are absorbed by a popup with one', (tester) async {
    await tester.pumpWidget(popupHost(makeFan(attrs: threeSpeed), <_Sent>[]));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_speed_1')), findsOneWidget);

    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_preset_list')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue, reason: 'wraps back to the first page');
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_speed_1')), findsOneWidget);
    expect(PopupNavigation.handleStep(-1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_preset_list')), findsOneWidget);

    // No presets, one page: the command is still taken, so it does not move the page behind the popup.
    await tester.pumpWidget(popupHost(makeFan(caps: const {'turn_on', 'turn_off', 'toggle'}), <_Sent>[]));
    await settle(tester);
    expect(PopupNavigation.handleStep(1), isTrue);

    // Closed: nothing is registered any more.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(PopupNavigation.handleStep(1), isFalse);
  });

  testWidgets('the entry that matches the fan is lit; Off does nothing on a fan that is already off', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeFan(state: 'off', attrs: {...threeSpeed, 'percentage': null}), sent));
    await settle(tester);
    expect(find.text('Off'), findsWidgets);
    await tester.tap(find.byKey(const Key('fan_popup_off_btn')));
    expect(sent, isEmpty);
    await tester.tap(find.byKey(const Key('fan_popup_speed_2')));
    expect(_flat(sent), [
      ['set_percentage', {'percentage': 67}],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fan with more than three speeds is stepped with arrows, and Off is its own button', (tester) async {
    HaEntityState five(String state, int? pct) => makeFan(
        state: state, attrs: {...threeSpeed, 'percentage_step': 20, 'percentage': pct, 'preset_modes': null});
    final sent = <_Sent>[];

    await tester.pumpWidget(popupHost(five('on', 60), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_speed_1')), findsNothing, reason: 'no list of five buttons');
    expect(find.text('60%'), findsOneWidget);
    expect(find.text(t('fan.speed_of', {'speed': 3, 'steps': 5})), findsOneWidget);
    await tester.tap(find.byKey(const Key('fan_popup_speed_up')));
    await tester.tap(find.byKey(const Key('fan_popup_speed_down')));
    await tester.tap(find.byKey(const Key('fan_popup_off_btn')));
    expect(_flat(sent), [
      ['set_percentage', {'percentage': 80}],
      ['set_percentage', {'percentage': 40}],
      ['toggle', <String, dynamic>{}],
    ]);

    // At the top it reads Max and Up does nothing; at the bottom Down does nothing (Off is the way down).
    sent.clear();
    await tester.pumpWidget(popupHost(five('on', 100), sent));
    await settle(tester);
    expect(find.text(t('fan.max')), findsOneWidget);
    await tester.tap(find.byKey(const Key('fan_popup_speed_up')));
    expect(sent, isEmpty);
    await tester.pumpWidget(popupHost(five('on', 20), sent));
    await settle(tester);
    await tester.tap(find.byKey(const Key('fan_popup_speed_down')));
    expect(sent, isEmpty);

    // Off: Up turns it on at the slowest speed, Down does nothing, Off does nothing.
    await tester.pumpWidget(popupHost(five('off', null), sent));
    await settle(tester);
    await tester.tap(find.byKey(const Key('fan_popup_speed_down')));
    await tester.tap(find.byKey(const Key('fan_popup_off_btn')));
    expect(sent, isEmpty);
    await tester.tap(find.byKey(const Key('fan_popup_speed_up')));
    expect(_flat(sent), [
      ['set_percentage', {'percentage': 20}],
    ]);

    // Four speeds are stepped too; three or fewer stay a list.
    await tester.pumpWidget(popupHost(makeFan(attrs: {...threeSpeed, 'percentage_step': 25, 'percentage': 50}), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_speed_up')), findsOneWidget);
    await tester.pumpWidget(popupHost(makeFan(attrs: threeSpeed), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_speed_up')), findsNothing);
    expect(find.byKey(const Key('fan_popup_speed_1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fan with presets and no speed: one list of the presets and Off, the active one lit', (tester) async {
    const presetCaps = {'turn_on', 'turn_off', 'toggle', 'preset_mode'};
    const presetAttrs = {'preset_modes': ['auto', 'smart', 'sleep', 'on'], 'preset_mode': 'sleep'};
    final sent = <_Sent>[];
    bool lit(String key) {
      final box = tester.widget<Container>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(Container)).first);
      return (box.decoration as BoxDecoration).border!.top.color != Colors.white24;
    }

    await tester.pumpWidget(popupHost(makeFan(caps: presetCaps, attrs: presetAttrs), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_pages')), findsNothing, reason: 'one page: nothing else to put on a second');
    expect(find.byKey(const Key('fan_popup_power_btn')), findsNothing, reason: 'Off is in the list');
    expect(find.text('Sleep'), findsWidgets);
    for (final (i, name) in ['Auto', 'Smart', 'Sleep', 'On'].indexed) {
      expect(find.descendant(of: find.byKey(Key('fan_popup_preset_$i')), matching: find.text(name)), findsOneWidget);
    }
    expect(lit('fan_popup_preset_2'), isTrue);
    expect(lit('fan_popup_preset_0'), isFalse);
    expect(lit('fan_popup_off_btn'), isFalse);
    final y = (String k) => tester.getCenter(find.byKey(Key(k))).dy;
    expect(y('fan_popup_preset_3'), lessThan(y('fan_popup_off_btn')), reason: 'Off is last');

    await tester.tap(find.byKey(const Key('fan_popup_preset_0')));
    await tester.tap(find.byKey(const Key('fan_popup_off_btn')));
    expect(_flat(sent), [
      ['set_preset_mode', {'preset_mode': 'auto'}],
      ['toggle', <String, dynamic>{}],
    ]);

    // Off: Off is lit and does nothing; a preset still sets (and so switches the fan on).
    sent.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(popupHost(makeFan(state: 'off', caps: presetCaps, attrs: {...presetAttrs, 'preset_mode': null}), sent));
    await settle(tester);
    expect(lit('fan_popup_off_btn'), isTrue);
    await tester.tap(find.byKey(const Key('fan_popup_off_btn')));
    expect(sent, isEmpty);
    await tester.tap(find.byKey(const Key('fan_popup_preset_1')));
    expect(_flat(sent), [
      ['set_preset_mode', {'preset_mode': 'smart'}],
    ]);

    // Switches go to a second page; many presets scroll.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(popupHost(makeFan(caps: {...presetCaps, 'oscillate'}, attrs: presetAttrs), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_pages')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_oscillate_btn')), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_preset_0')), findsNothing, reason: 'the presets are not repeated on page 2');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(popupHost(
        makeFan(caps: presetCaps, attrs: {'preset_modes': [for (var i = 0; i < 10; i++) 'mode $i'], 'preset_mode': 'mode 1'}), sent));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_preset_0')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with many presets only they scroll: Off stays pinned and a swipe up in the list does not close the popup',
      (tester) async {
    const presetCaps = {'turn_on', 'turn_off', 'toggle', 'preset_mode'};
    final sent = <_Sent>[];
    await tester.pumpWidget(MaterialApp(
      home: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => Center(child: popupHostBody(
            makeFan(caps: presetCaps, attrs: {'preset_modes': [for (var i = 0; i < 10; i++) 'mode $i'], 'preset_mode': 'mode 1'}),
            sent,
          )),
        ),
      ),
    ));
    await settle(tester);
    final screen = tester.getRect(find.byType(Scaffold).first);
    double offY() => tester.getCenter(find.byKey(const Key('fan_popup_off_btn'))).dy;
    final before = offY();
    expect(find.byKey(const Key('fan_popup_preset_9')).hitTestable(), findsNothing, reason: 'the last preset is below the fold');
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(screen.contains(Offset(screen.center.dx, before)), isTrue, reason: 'Off is on screen');

    // Scroll the list with a swipe up: it moves, Off stays, and the popup stays open.
    await tester.drag(find.byKey(const Key('fan_popup_preset_list')), const Offset(0, -400));
    await settle(tester);
    expect(find.byKey(const Key('fan_details_popup')), findsOneWidget, reason: 'still open');
    expect(find.byKey(const Key('fan_popup_preset_9')).hitTestable(), findsOneWidget, reason: 'scrolled to the end');
    expect(offY(), before, reason: 'Off did not move');
    await tester.tap(find.byKey(const Key('fan_popup_preset_9')));
    await tester.tap(find.byKey(const Key('fan_popup_off_btn')));
    expect(_flat(sent), [
      ['set_preset_mode', {'preset_mode': 'mode 9'}],
      ['toggle', <String, dynamic>{}],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fine-step fan has the dimmer screen: a Close pill, one header button with the name, the slider below', (tester) async {
    const caps = {'turn_on', 'turn_off', 'toggle', 'set_speed'};
    final sent = <_Sent>[];
    await tester.pumpWidget(popupHost(makeFan(caps: caps, attrs: fine), sent));
    await settle(tester);
    final slider = tester.getRect(find.byKey(const Key('fan_popup_speed_slider')));
    final pill = tester.getRect(find.byKey(const Key('fan_popup_power_btn')));
    // The dimmer's screen: no title row, a Close pill, the fan's name once, in the header button.
    expect(find.byKey(const Key('fan_popup_title')), findsNothing);
    expect(find.descendant(of: find.byKey(const Key('fan_popup_close')), matching: find.text(t('main.close'))), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('fan_popup_power_btn')), matching: find.text('Bedroom fan')), findsOneWidget);
    expect(pill.height, 52);
    expect(find.descendant(of: find.byKey(const Key('fan_popup_power_btn')), matching: find.text('40%')), findsOneWidget);
    expect(slider.top, greaterThan(pill.bottom), reason: 'the slider is under the header line');
    expect(slider.width, greaterThanOrEqualTo(100), reason: 'the dimmer slider, full size');
    expect((slider.center.dx - pill.right).abs(), lessThan(slider.width), reason: 'under the pill, not beside a column of buttons');
    await tester.tap(find.byKey(const Key('fan_popup_power_btn')));
    expect(_flat(sent), [
      ['toggle', <String, dynamic>{}],
    ]);

    // Off: the pill says so, and the slider is still there to switch it on at a speed.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(popupHost(makeFan(state: 'off', caps: caps, attrs: const {'percentage_step': 1}), sent));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const Key('fan_popup_power_btn')), matching: find.text(t('state.off'))), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_speed_slider')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the preset list leaves a gutter for its scrollbar, clear of the buttons', (tester) async {
    await tester.pumpWidget(popupHost(
        makeFan(caps: const {'turn_on', 'turn_off', 'toggle', 'preset_mode'}, attrs: {'preset_modes': [for (var i = 0; i < 10; i++) 'mode $i']}),
        <_Sent>[]));
    await settle(tester);
    final list = tester.getRect(find.byKey(const Key('fan_popup_preset_list')));
    final button = tester.getRect(find.byKey(const Key('fan_popup_preset_0')));
    expect(list.right - button.right, greaterThanOrEqualTo(12));
    expect(tester.takeException(), isNull);
  });
}

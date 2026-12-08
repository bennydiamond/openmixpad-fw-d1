import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/lawn_mower_control.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/lawn_mower_widget.dart';
import 'package:mixpad_flutter_gui/widgets/vacuum_control.dart';
import 'package:mixpad_flutter_gui/widgets/vacuum_widget.dart';

typedef _Sent = (String, Map<String, dynamic>);

// Records compare their maps by identity, so compare the service and its data as plain lists.
List<List<Object>> _flat(List<_Sent> sent) => [for (final e in sent) [e.$1, e.$2]];

void main() {
  // ---- vacuum --------------------------------------------------------------------------------------------------
  const vacCaps = {'start', 'pause', 'stop', 'return_home', 'fan_speed', 'locate', 'clean_spot'};
  const vacAttrs = {
    'fan_speed_list': ['min', 'medium', 'high', 'max'],
    'fan_speed': 'medium',
  };

  HaEntityState makeVac({
    String state = 'docked',
    Set<String> caps = vacCaps,
    Map<String, dynamic> attrs = vacAttrs,
    bool controllable = true,
  }) =>
      HaEntityState(
        entityId: 'vacuum.robot',
        name: 'Robot',
        state: state,
        controllable: controllable,
        capabilities: caps,
        attributes: attrs,
      );

  Widget vacPopup(HaEntityState ent, List<_Sent> sent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: VacuumControlPopup(
              title: 'Robot',
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
              controls: VacuumControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
            ),
          ),
        ),
      );

  Widget vacCard(HaEntityState ent, List<_Sent>? sent) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: VacuumCard(
                slot: SlotConfig(
                    entityId: ent.entityId, widgetType: sent == null ? 'ha_sensor' : 'ha_control', size: WidgetSize.medium),
                entity: ent,
                accentColor: Colors.white,
                hasCustomAccent: false,
                isUnlisted: false,
                controls: sent == null ? null : VacuumControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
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

  test('what the vacuum controls send, with the fallbacks for a vacuum without start and stop', () {
    final sent = <_Sent>[];
    final c = VacuumControls.forHaEntity(makeVac(), dispatch: (s, d) => sent.add((s, d)));
    c.onStart!();
    c.onPause!();
    c.onStop!();
    c.onDock!();
    c.onLocate!();
    c.onSpot!();
    c.onSetFanSpeed!('high');
    expect(_flat(sent), [
      ['start', <String, dynamic>{}],
      ['pause', <String, dynamic>{}],
      ['stop', <String, dynamic>{}],
      ['return_to_base', <String, dynamic>{}],
      ['locate', <String, dynamic>{}],
      ['clean_spot', <String, dynamic>{}],
      ['set_fan_speed', {'fan_speed': 'high'}],
    ]);
    sent.clear();
    final old = VacuumControls.forHaEntity(makeVac(caps: const {'turn_on', 'turn_off'}), dispatch: (s, d) => sent.add((s, d)));
    old.onStart!();
    old.onStop!();
    expect(_flat(sent), [
      ['turn_on', <String, dynamic>{}],
      ['turn_off', <String, dynamic>{}],
    ]);
    expect(VacuumControls.forHaEntity(makeVac(caps: const {'start'})).onDock, isNull);
    expect(vacuumFanSpeeds({'fan_speed_list': ['min', '', 3, 'max']}), ['min', 'max']);
    expect(vacuumFanSpeedLabel('auto_clean'), 'Auto clean');
    expect(vacuumFanSpeedLabel('auto_clean', {'fan_speed_labels': {'auto_clean': 'Nettoyage auto'}}), 'Nettoyage auto');
    expect(vacuumStatusLines('docked', {'status': 'Docked', 'error': 'Brush stuck'}), ['Brush stuck']);
  });

  testWidgets('vacuum card: a tap opens the popup and never starts it', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(vacCard(makeVac(), sent));
    await tester.pump();
    expect(find.byKey(const Key('vacuum_card_more_icon')), findsOneWidget);
    await tester.tap(find.byKey(const Key('vacuum_card')));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_pages')), findsOneWidget);
    expect(sent, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(vacCard(makeVac(controllable: false), null));
    await tester.pump();
    expect(find.byKey(const Key('vacuum_card_more_icon')), findsNothing);
    await tester.tap(find.byKey(const Key('vacuum_card')));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('vacuum_popup_pages')), findsNothing);
  });

  testWidgets('vacuum popup: the big button follows the state, Dock and Stop only when they can do something', (tester) async {
    final sent = <_Sent>[];
    Future<void> show(HaEntityState e) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(vacPopup(e, sent));
      await settle(tester);
    }

    // Docked: Start; nothing to dock or stop.
    await show(makeVac());
    expect(find.descendant(of: find.byKey(const Key('vacuum_popup_primary')), matching: find.text('Start')), findsOneWidget);
    await tester.tap(find.byKey(const Key('vacuum_popup_primary')));
    await tester.tap(find.byKey(const Key('vacuum_popup_dock')));
    await tester.tap(find.byKey(const Key('vacuum_popup_stop')));
    expect(_flat(sent), [
      ['start', <String, dynamic>{}],
    ], reason: 'Dock and Stop do nothing while it is docked');

    // Cleaning: Pause, and Dock and Stop work.
    sent.clear();
    await show(makeVac(state: 'cleaning'));
    expect(find.descendant(of: find.byKey(const Key('vacuum_popup_primary')), matching: find.text('Pause')), findsOneWidget);
    await tester.tap(find.byKey(const Key('vacuum_popup_primary')));
    await tester.tap(find.byKey(const Key('vacuum_popup_dock')));
    await tester.tap(find.byKey(const Key('vacuum_popup_stop')));
    expect(_flat(sent), [
      ['pause', <String, dynamic>{}],
      ['return_to_base', <String, dynamic>{}],
      ['stop', <String, dynamic>{}],
    ]);

    // Paused: Resume.
    await show(makeVac(state: 'paused'));
    expect(find.text('Resume'), findsOneWidget);

    // Returning: Start, and Dock is lit but does nothing.
    sent.clear();
    await show(makeVac(state: 'returning'));
    await tester.tap(find.byKey(const Key('vacuum_popup_dock')));
    expect(sent, isEmpty);

    // Cleaning with no pause: the big button is Stop, and there is no second Stop.
    await show(makeVac(state: 'cleaning', caps: const {'start', 'stop', 'return_home'}));
    expect(find.descendant(of: find.byKey(const Key('vacuum_popup_primary')), matching: find.text('Stop')), findsOneWidget);
    expect(find.byKey(const Key('vacuum_popup_stop')), findsNothing);

    // Unavailable: nothing works.
    sent.clear();
    await show(makeVac(state: 'unavailable'));
    await tester.tap(find.byKey(const Key('vacuum_popup_primary')));
    expect(sent, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('vacuum popup: an error shows under the state', (tester) async {
    await tester.pumpWidget(vacPopup(makeVac(state: 'error', attrs: {...vacAttrs, 'error': 'Brush stuck'}), <_Sent>[]));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_status_line')), findsOneWidget);
    expect(find.text('Brush stuck'), findsOneWidget);
  });

  testWidgets('vacuum popup: the fan speeds are a vertical list, the tools a page of their own, the details the last', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(vacPopup(makeVac(attrs: {...vacAttrs, 'cleaned_area': 12.5}), sent));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_fan_0')), findsNothing);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    // Page 2: the four speeds one under the other, none taller than 48, from the top; no tools here.
    final rects = [for (var i = 0; i < 4; i++) tester.getRect(find.byKey(Key('vacuum_popup_fan_$i')))];
    for (var i = 1; i < 4; i++) {
      expect(rects[i].top, greaterThan(rects[i - 1].bottom - 1), reason: 'speed $i under speed ${i - 1}');
    }
    expect(rects[0].height, lessThanOrEqualTo(48));
    expect(find.byKey(const Key('vacuum_popup_locate')), findsNothing);
    // Highest first: Max, High, Medium, Min.
    for (final (i, name) in ['Max', 'High', 'Medium', 'Min'].indexed) {
      expect(find.descendant(of: find.byKey(Key('vacuum_popup_fan_$i')), matching: find.text(name)), findsOneWidget, reason: name);
    }
    await tester.tap(find.byKey(const Key('vacuum_popup_fan_1')));
    expect(_flat(sent), [
      ['set_fan_speed', {'fan_speed': 'high'}],
    ]);

    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_fan_0')), findsNothing);
    await tester.tap(find.byKey(const Key('vacuum_popup_locate')));
    await tester.tap(find.byKey(const Key('vacuum_popup_spot')));
    expect(_flat(sent).skip(1), [
      ['locate', <String, dynamic>{}],
      ['clean_spot', <String, dynamic>{}],
    ]);

    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_cleaned_area')), findsOneWidget);
    expect(find.text('12.5'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('vacuum popup: ten speeds scroll vertically to the last, and the popup stays open', (tester) async {
    final sent = <_Sent>[];
    final ent = makeVac(attrs: {
      'fan_speed_list': [for (var i = 0; i < 10; i++) 'speed $i'],
      'fan_speed': 'speed 1',
    });
    await tester.pumpWidget(vacPopup(ent, sent));
    await settle(tester);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_fan_9')).hitTestable(), findsNothing, reason: 'below the fold');
    await tester.drag(find.byKey(const Key('vacuum_popup_fan_list')), const Offset(0, -2000));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_fan_9')).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('vacuum_popup_fan_9')));
    expect(_flat(sent), [
      ['set_fan_speed', {'fan_speed': 'speed 0'}], // the slowest is last: the highest is first
    ]);
    expect(find.byKey(const Key('vacuum_details_popup')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ---- areas ---------------------------------------------------------------------------------------------------
  final areaNames = ['Attic', 'Bathroom', 'Bedroom', 'Garage', 'Hall', 'Kitchen', 'Laundry', 'Living room', 'Office', 'Porch', 'Stairs', 'Study'];
  Map<String, dynamic> areaAttrs([List<String>? names]) => {
        'cleaning_areas': [
          for (final (i, n) in (names ?? areaNames).indexed) {'id': 'area_$i', 'name': n},
        ],
      };

  test('the areas a vacuum can clean, and what cleaning them sends', () {
    expect(vacuumCleaningAreas(areaAttrs(['Kitchen', 'Hall'])).map((a) => (a.id, a.name)).toList(), [('area_0', 'Kitchen'), ('area_1', 'Hall')]);
    expect(vacuumCleaningAreas({'cleaning_areas': [{'id': '', 'name': 'x'}, {'id': 'a'}, 'nope', {'id': 'b', 'name': ' Den '}]}).map((a) => a.name).toList(), ['Den']);
    expect(vacuumCleaningAreas({}), isEmpty);
    final sent = <_Sent>[];
    final c = VacuumControls.forHaEntity(makeVac(caps: const {'start', 'clean_area'}), dispatch: (s, d) => sent.add((s, d)));
    c.onCleanAreas!(['area_1', 'area_3']);
    expect(_flat(sent), [
      ['clean_area', {'cleaning_area_id': ['area_1', 'area_3']}],
    ]);
    expect(VacuumControls.forHaEntity(makeVac(caps: const {'start'})).onCleanAreas, isNull);
    expect(const VacuumCapabilities({'clean_area'}).hasAnyInteractive, isTrue);
  });

  testWidgets('vacuum popup: the areas are a vertical list; tick some and press Clean, pinned under the list', (tester) async {
    final sent = <_Sent>[];
    final ent = makeVac(caps: {...vacCaps, 'clean_area'}, attrs: {...vacAttrs, ...areaAttrs()});
    await tester.pumpWidget(vacPopup(ent, sent));
    await settle(tester);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_areas_list')), findsOneWidget);

    final first = tester.getRect(find.byKey(const Key('vacuum_popup_area_0')));
    final second = tester.getRect(find.byKey(const Key('vacuum_popup_area_1')));
    final clean = tester.getRect(find.byKey(const Key('vacuum_popup_clean_areas')));
    expect(second.top, greaterThan(first.bottom - 1), reason: 'one under the other');
    expect(first.height, lessThanOrEqualTo(48));
    expect(clean.top, greaterThan(second.bottom), reason: 'Clean is under the list');
    expect(find.text('Select areas'), findsOneWidget, reason: 'nothing is ticked: Clean is dimmed');
    await tester.tap(find.byKey(const Key('vacuum_popup_clean_areas')));
    expect(sent, isEmpty);

    // Tick two (Bathroom, then Attic), scroll to the last and tick that one: Clean sends all three in the list's order.
    await tester.tap(find.byKey(const Key('vacuum_popup_area_1')));
    await tester.tap(find.byKey(const Key('vacuum_popup_area_0')));
    await tester.pump();
    expect(find.text('Clean multiple areas'), findsOneWidget, reason: 'two areas: the button says so');
    expect(find.byKey(const Key('vacuum_popup_area_11')).hitTestable(), findsNothing, reason: 'below the fold');
    final pinnedBefore = tester.getRect(find.byKey(const Key('vacuum_popup_clean_areas'))).top;
    await tester.drag(find.byKey(const Key('vacuum_popup_areas_list')), const Offset(0, -2000));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_area_11')).hitTestable(), findsOneWidget);
    expect(tester.getRect(find.byKey(const Key('vacuum_popup_clean_areas'))).top, pinnedBefore, reason: 'Clean did not move');
    await tester.tap(find.byKey(const Key('vacuum_popup_area_11')));
    await tester.pump();
    expect(find.text('Clean multiple areas'), findsOneWidget);
    // A second tap unticks.
    await tester.tap(find.byKey(const Key('vacuum_popup_area_11')));
    await tester.pump();
    expect(find.text('Clean multiple areas'), findsOneWidget);
    await tester.tap(find.byKey(const Key('vacuum_popup_area_11')));
    await tester.pump();
    expect(find.text('Clean multiple areas'), findsOneWidget);
    await tester.tap(find.byKey(const Key('vacuum_popup_clean_areas')));
    await tester.pump();
    expect(_flat(sent), [
      ['clean_area', {'cleaning_area_id': ['area_0', 'area_1', 'area_11']}],
    ]);
    expect(find.text('Select areas'), findsOneWidget, reason: 'the ticks are cleared once sent');
    expect(find.byKey(const Key('vacuum_details_popup')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('vacuum popup: no Areas page without the capability or without areas; nothing works while it is unavailable', (tester) async {
    // The capability but no areas, and areas but no capability: no page.
    for (final ent in [
      makeVac(caps: {...vacCaps, 'clean_area'}, attrs: vacAttrs),
      makeVac(attrs: {...vacAttrs, ...areaAttrs()}),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(vacPopup(ent, <_Sent>[]));
      await settle(tester);
      for (var i = 0; i < 4; i++) {
        expect(find.byKey(const Key('vacuum_popup_areas_list')), findsNothing);
        PopupNavigation.handleStep(1);
        await settle(tester);
      }
    }
    final sent = <_Sent>[];
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
        vacPopup(makeVac(state: 'unavailable', caps: {...vacCaps, 'clean_area'}, attrs: {...vacAttrs, ...areaAttrs()}), sent));
    await settle(tester);
    PopupNavigation.handleStep(1);
    await settle(tester);
    await tester.tap(find.byKey(const Key('vacuum_popup_area_0')));
    await tester.pump();
    expect(find.text('Select areas'), findsOneWidget, reason: 'it cannot be ticked while unavailable');
    expect(sent, isEmpty);
  });

  testWidgets('vacuum popup: a vacuum with only Start has one page', (tester) async {
    await tester.pumpWidget(vacPopup(makeVac(caps: const {'start'}, attrs: const {}), <_Sent>[]));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_primary')), findsOneWidget);
    expect(find.byKey(const Key('vacuum_popup_dock')), findsNothing);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('vacuum_popup_primary')), findsOneWidget, reason: 'the only page');
  });

  // ---- lawn mower ----------------------------------------------------------------------------------------------
  const mowCaps = {'start_mowing', 'pause', 'dock'};

  HaEntityState makeMow({
    String state = 'docked',
    Set<String> caps = mowCaps,
    Map<String, dynamic> attrs = const {},
    bool controllable = true,
  }) =>
      HaEntityState(
        entityId: 'lawn_mower.mower',
        name: 'Mower',
        state: state,
        controllable: controllable,
        capabilities: caps,
        attributes: attrs,
      );

  Widget mowPopup(HaEntityState ent, List<_Sent> sent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: LawnMowerControlPopup(
              title: 'Mower',
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
              controls: LawnMowerControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
            ),
          ),
        ),
      );

  Widget mowCard(HaEntityState ent, List<_Sent>? sent) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: LawnMowerCard(
                slot: SlotConfig(
                    entityId: ent.entityId, widgetType: sent == null ? 'ha_sensor' : 'ha_control', size: WidgetSize.medium),
                entity: ent,
                accentColor: Colors.white,
                hasCustomAccent: false,
                isUnlisted: false,
                controls: sent == null ? null : LawnMowerControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
              ),
            ),
          ),
        ),
      );

  test('what the mower controls send', () {
    final sent = <_Sent>[];
    final c = LawnMowerControls.forHaEntity(makeMow(caps: {...mowCaps, 'stop'}), dispatch: (s, d) => sent.add((s, d)));
    c.onStart!();
    c.onPause!();
    c.onDock!();
    c.onStop!();
    expect(_flat(sent), [
      ['start_mowing', <String, dynamic>{}],
      ['pause', <String, dynamic>{}],
      ['dock', <String, dynamic>{}],
      ['stop', <String, dynamic>{}],
    ]);
    expect(LawnMowerControls.forHaEntity(makeMow(caps: const {'start_mowing'})).onDock, isNull);
  });

  testWidgets('lawn mower card: a controllable one opens its popup on a tap even with nothing else to show', (tester) async {
    final sent = <_Sent>[];
    await tester.pumpWidget(mowCard(makeMow(), sent));
    await tester.pump();
    expect(find.byKey(const Key('lawn_mower_card_more_icon')), findsOneWidget);
    await tester.tap(find.byKey(const Key('lawn_mower_card')));
    await settle(tester);
    expect(find.byKey(const Key('lawn_mower_popup_pages')), findsOneWidget);
    expect(sent, isEmpty, reason: 'a tap never starts it');

    // Read-only with no details: nothing to open, as before.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(mowCard(makeMow(controllable: false), null));
    await tester.pump();
    await tester.tap(find.byKey(const Key('lawn_mower_card')));
    await settle(tester);
    expect(find.byKey(const Key('lawn_mower_details_popup')), findsNothing);
  });

  testWidgets('lawn mower popup: Mow, Pause and Resume follow the state; Dock and Stop when they can do something', (tester) async {
    final sent = <_Sent>[];
    Future<void> show(HaEntityState e) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(mowPopup(e, sent));
      await settle(tester);
    }

    await show(makeMow());
    expect(find.descendant(of: find.byKey(const Key('lawn_mower_popup_primary')), matching: find.text('Mow')), findsOneWidget);
    await tester.tap(find.byKey(const Key('lawn_mower_popup_primary')));
    await tester.tap(find.byKey(const Key('lawn_mower_popup_dock')));
    expect(_flat(sent), [
      ['start_mowing', <String, dynamic>{}],
    ], reason: 'Dock does nothing while it is docked');

    sent.clear();
    await show(makeMow(state: 'mowing', caps: {...mowCaps, 'stop'}));
    expect(find.descendant(of: find.byKey(const Key('lawn_mower_popup_primary')), matching: find.text('Pause')), findsOneWidget);
    await tester.tap(find.byKey(const Key('lawn_mower_popup_primary')));
    await tester.tap(find.byKey(const Key('lawn_mower_popup_dock')));
    await tester.tap(find.byKey(const Key('lawn_mower_popup_stop')));
    expect(_flat(sent), [
      ['pause', <String, dynamic>{}],
      ['dock', <String, dynamic>{}],
      ['stop', <String, dynamic>{}],
    ]);

    await show(makeMow(state: 'paused'));
    expect(find.text('Resume'), findsOneWidget);

    // An error shows under the state.
    await show(makeMow(state: 'error', attrs: const {'error': 'Stuck in a hole'}));
    expect(find.text('Stuck in a hole'), findsOneWidget);

    // Unavailable: nothing works.
    sent.clear();
    await show(makeMow(state: 'unavailable'));
    await tester.tap(find.byKey(const Key('lawn_mower_popup_primary')));
    expect(sent, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('lawn mower popup: the details are a second page, only when it reports some', (tester) async {
    await tester.pumpWidget(mowPopup(makeMow(), <_Sent>[]));
    await settle(tester);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.byKey(const Key('lawn_mower_popup_primary')), findsOneWidget, reason: 'one page');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(mowPopup(makeMow(attrs: const {'current_zone': 'Front lawn', 'mowed_area': 42.5}), <_Sent>[]));
    await settle(tester);
    expect(PopupNavigation.handleStep(1), isTrue);
    await settle(tester);
    expect(find.text('Front lawn'), findsOneWidget);
    expect(find.text('42.5'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every page of every vacuum and mower fits 170x320', (tester) async {
    final vacs = [
      makeVac(),
      makeVac(state: 'cleaning', attrs: {...vacAttrs, 'cleaned_area': 3, 'cleaning_time': 20, 'current_room': 'Kitchen', 'filter_left': 80, 'error': 'x'}),
      makeVac(state: 'error', attrs: {...vacAttrs, 'error': 'A very long error text that goes on and on'}),
      makeVac(caps: const {'start'}, attrs: const {}),
      makeVac(attrs: {...vacAttrs, 'fan_speed_list': [for (var i = 0; i < 10; i++) 'speed $i']}),
    ];
    for (final v in vacs) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(vacPopup(v, <_Sent>[]));
      await settle(tester);
      for (var i = 0; i < 5; i++) {
        expect(tester.takeException(), isNull, reason: '${v.state} ${v.capabilities}');
        PopupNavigation.handleStep(1);
        await settle(tester);
      }
    }
    final mows = [
      makeMow(),
      makeMow(state: 'mowing', caps: {...mowCaps, 'stop'}, attrs: const {'current_zone': 'Front', 'mowed_area': 4, 'error': 'e', 'next_start': 'tomorrow'}),
      makeMow(state: 'error', attrs: const {'error': 'A very long error text that goes on and on'}),
      makeMow(caps: const {'start_mowing'}),
    ];
    for (final m in mows) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(mowPopup(m, <_Sent>[]));
      await settle(tester);
      for (var i = 0; i < 3; i++) {
        expect(tester.takeException(), isNull, reason: '${m.state} ${m.capabilities}');
        PopupNavigation.handleStep(1);
        await settle(tester);
      }
    }
  });

  test('the strings exist', () {
    for (final k in ['vacuum.start', 'vacuum.resume', 'vacuum.pause', 'vacuum.stop', 'vacuum.dock', 'vacuum.locate', 'vacuum.spot', 'lawn_mower.start', 'lawn_mower.dock']) {
      expect(t(k), isNot(k), reason: k);
    }
  });

  testWidgets('the details are scrolling texts, so one that does not fit can be read in full', (tester) async {
    await tester.pumpWidget(vacPopup(
        makeVac(attrs: {...vacAttrs, 'cleaned_area': 12.5, 'cleaning_time': 34, 'current_room': 'The big kitchen', 'filter_left': 76}),
        <_Sent>[]));
    await settle(tester);
    for (var i = 0; i < 3; i++) {
      PopupNavigation.handleStep(1);
      await settle(tester);
    }
    // The last page: every label and every value is a scrolling text, and the whole text is there to be scrolled.
    for (final text in ['Cleaned area', 'Cleaning time', 'Current room', 'The big kitchen', 'Filter left']) {
      expect(find.ancestor(of: find.text(text), matching: find.byType(MarqueeText)), findsOneWidget, reason: text);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a list that does not scroll takes the whole width; one that does keeps a gutter for its scrollbar', (tester) async {
    Future<(Rect, Rect)> show(int n) async {
      final attrs = {...vacAttrs, 'fan_speed_list': [for (var i = 0; i < n; i++) 'speed $i'], 'fan_speed': 'speed 0'};
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(vacPopup(makeVac(attrs: attrs), <_Sent>[]));
      await settle(tester);
      PopupNavigation.handleStep(1);
      await settle(tester);
      return (tester.getRect(find.byKey(const Key('vacuum_popup_fan_list'))), tester.getRect(find.byKey(const Key('vacuum_popup_fan_0'))));
    }

    var (list, cell) = await show(3);
    expect(find.byType(Scrollbar), findsNothing);
    expect(list.right - cell.right, lessThan(1), reason: 'three speeds: the buttons run the whole width');
    (list, cell) = await show(12);
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(list.right - cell.right, greaterThanOrEqualTo(12), reason: 'twelve scroll: a gutter for the scrollbar');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the entry that is chosen or ticked is clearly lit, and a name in a list scrolls', (tester) async {
    await tester.pumpWidget(vacPopup(makeVac(), <_Sent>[]));
    await settle(tester);
    PopupNavigation.handleStep(1);
    await settle(tester);
    BoxDecoration deco(String key) =>
        tester.widget<Container>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(Container)).first).decoration as BoxDecoration;
    final lit = deco('vacuum_popup_fan_2'); // medium is the vacuum's speed, the third from the top (Max, High, Medium, Min)
    final plain = deco('vacuum_popup_fan_0');
    expect(lit.color!.a, greaterThanOrEqualTo(0.5), reason: 'a fill that shows');
    expect((lit.border as Border).top.width, 2, reason: 'and a thicker outline');
    expect(plain.color!.a, lessThan(0.2));
    expect((plain.border as Border).top.width, 1);
    expect(find.descendant(of: find.byKey(const Key('vacuum_popup_fan_2')), matching: find.byType(MarqueeText)), findsOneWidget);
  });

  testWidgets('a card of plain text is centred in its tile, with the corner badge or without', (tester) async {
    for (final controllable in [true, false]) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(mowCard(makeMow(controllable: controllable, attrs: const {'current_zone': 'Front lawn'}), controllable ? <_Sent>[] : null));
      await tester.pump();
      final card = tester.getRect(find.byKey(const Key('lawn_mower_card')));
      final name = tester.getRect(find.text('Mower'));
      expect((name.center.dx - card.center.dx).abs(), lessThan(3), reason: 'controllable: $controllable');
      expect((name.center.dy - card.center.dy).abs(), lessThan(40), reason: 'vertically too');
    }
  });
}

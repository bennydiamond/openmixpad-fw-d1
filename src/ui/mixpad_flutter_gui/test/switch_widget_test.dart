import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/switch_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';

void main() {
  HaEntityState makeEntity({
    String entityId = 'switch.ac',
    String state = 'on',
    String deviceClass = '',
    Set<String> capabilities = const {'turn_on', 'turn_off', 'toggle'},
    Map<String, dynamic> attributes = const {},
  }) {
    return HaEntityState(
      entityId: entityId,
      name: 'AC',
      state: state,
      deviceClass: deviceClass,
      iconSvg: 'M12 2L12 12',
      controllable: capabilities.isNotEmpty,
      capabilities: capabilities,
      attributes: attributes,
    );
  }

  SlotConfig makeSlot(String entityId, WidgetSize size, {bool controllable = true}) {
    return SlotConfig(
      widgetType: controllable ? 'ha_control' : 'ha_sensor',
      size: size,
      title: '',
      entityId: entityId,
    );
  }

  testWidgets('SwitchCard renders 1u, 2u, 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final ent = makeEntity(state: size == WidgetSize.small ? 'off' : 'on');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 158,
                height: size == WidgetSize.small ? 72 : (size == WidgetSize.medium ? 156 : 244),
                child: SwitchCard(
                  slot: makeSlot(ent.entityId, size),
                  entity: ent,
                  accentColor: const Color(0xFFFF9500),
                  hasCustomAccent: false,
                  isUnlisted: false,
                  controls: SwitchControls.forHaEntity(ent, sendAction: (_, __, ___, ____) async => true),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('switch_card')), findsOneWidget);
      expect(find.byKey(const Key('switch_card_more_icon')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Single tap toggles switch and unavailable ignores tap', (tester) async {
    final dispatched = <(String, String, String, Map<String, dynamic>)>[];
    Future<bool> record(String id, String dom, String svc, Map<String, dynamic> data) async {
      dispatched.add((id, dom, svc, data));
      return true;
    }

    final sw = makeEntity(entityId: 'switch.ac', state: 'off');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 158,
            height: 156,
            child: SwitchCard(
              slot: makeSlot(sw.entityId, WidgetSize.medium),
              entity: sw,
              accentColor: const Color(0xFFFF9500),
              hasCustomAccent: false,
              isUnlisted: false,
              controls: SwitchControls.forHaEntity(sw, sendAction: record),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('switch_card_gesture')));
    await tester.pump();
    expect(dispatched.length, 1);
    expect(dispatched.last.$1, 'switch.ac');
    expect(dispatched.last.$2, 'switch');
    expect(dispatched.last.$3, 'toggle');

    dispatched.clear();
    final offline = makeEntity(entityId: 'input_boolean.guest', state: 'unavailable');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 158,
            height: 156,
            child: SwitchCard(
              slot: makeSlot(offline.entityId, WidgetSize.medium),
              entity: offline,
              accentColor: const Color(0xFFFF9500),
              hasCustomAccent: false,
              isUnlisted: false,
              controls: SwitchControls.forHaEntity(offline, sendAction: record),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('switch_card_gesture')));
    await tester.pump();
    expect(dispatched, isEmpty);
  });

  testWidgets('Long press opens SwitchDetailsPopup with HA vertical toggle and live updates', (tester) async {
    final dispatched = <(String, String, String, Map<String, dynamic>)>[];
    Future<bool> record(String id, String dom, String svc, Map<String, dynamic> data) async {
      dispatched.add((id, dom, svc, data));
      return true;
    }

    final swOff = makeEntity(entityId: 'switch.ac', state: 'off');
    final notifier = ValueNotifier<Map<String, HaEntityState>>({swOff.entityId: swOff});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 158,
            height: 156,
            child: ValueListenableBuilder<Map<String, HaEntityState>>(
              valueListenable: notifier,
              builder: (_, map, __) {
                final ent = map[swOff.entityId]!;
                return SwitchCard(
                  slot: makeSlot(ent.entityId, WidgetSize.medium),
                  entity: ent,
                  accentColor: const Color(0xFFFF9500),
                  hasCustomAccent: false,
                  isUnlisted: false,
                  entityListenable: notifier,
                  controls: SwitchControls.forHaEntity(ent, sendAction: record),
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.longPress(find.byKey(const Key('switch_card_gesture')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('switch_details_popup')), findsOneWidget);
    expect(find.text('Off'), findsWidgets);

    // Tapping vertical toggle while off dispatches turn_on.
    await tester.tap(find.byKey(const Key('switch_popup_toggle')));
    await tester.pump();
    expect(dispatched.last.$3, 'turn_on');

    // Live entity update flips popup to On and tapping again dispatches turn_off.
    notifier.value = {swOff.entityId: makeEntity(entityId: 'switch.ac', state: 'on')};
    await tester.pumpAndSettle();
    expect(find.text('On'), findsWidgets);

    await tester.tap(find.byKey(const Key('switch_popup_toggle')));
    await tester.pump();
    expect(dispatched.last.$3, 'turn_off');

    await tester.pump(const Duration(seconds: 13));
    notifier.dispose();
  });

  testWidgets('Automation popup exposes toggle switch and Run now button', (tester) async {
    final dispatched = <(String, String, String, Map<String, dynamic>)>[];
    Future<bool> record(String id, String dom, String svc, Map<String, dynamic> data) async {
      dispatched.add((id, dom, svc, data));
      return true;
    }

    final auto = makeEntity(
      entityId: 'automation.night_lights',
      state: 'on',
      capabilities: const {'turn_on', 'turn_off', 'toggle', 'trigger'},
      attributes: {'last_triggered': DateTime.now().toUtc().subtract(const Duration(minutes: 5)).toIso8601String()},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 158,
            height: 156,
            child: SwitchCard(
              slot: makeSlot(auto.entityId, WidgetSize.medium),
              entity: auto,
              accentColor: const Color(0xFFFF9500),
              hasCustomAccent: false,
              isUnlisted: false,
              controls: SwitchControls.forHaEntity(auto, sendAction: record),
            ),
          ),
        ),
      ),
    );

    await tester.longPress(find.byKey(const Key('switch_card_gesture')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('switch_popup_run_btn')), findsOneWidget);
    expect(find.byKey(const Key('switch_popup_last_triggered')), findsOneWidget);

    await tester.tap(find.byKey(const Key('switch_popup_run_btn')));
    await tester.pump();
    expect(dispatched.last.$1, 'automation.night_lights');
    expect(dispatched.last.$2, 'automation');
    expect(dispatched.last.$3, 'trigger');
    expect(dispatched.last.$4, {'skip_condition': false});
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('A switch not yet known (Home Assistant down since boot) draws the default icon, then the real one', (tester) async {
    Widget card(HaEntityState? ent) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 158,
              height: 156,
              child: SwitchCard(
                slot: makeSlot('switch.ac', WidgetSize.medium),
                entity: ent,
                accentColor: const Color(0xFFFF9500),
                hasCustomAccent: false,
                isUnlisted: false,
              ),
            ),
          ),
        );

    await tester.pumpWidget(card(null));
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.toggle_off), findsOneWidget);

    // Home Assistant is back: its icon replaces the default.
    await tester.pumpWidget(card(makeEntity(state: 'off')));
    expect(find.byIcon(Icons.toggle_off), findsNothing);
    final icon = tester.widget<LightIcon>(find.byType(LightIcon));
    expect(icon.iconSvgPath, 'M12 2L12 12');
  });

  test('The generic card falls back by the domain of its entity id while the entity is unknown', () {
    IconData icon(String id) => TileSlotPage.fallbackSensorIcon(null, '', id);
    expect(icon('input_select.mode'), Icons.format_list_bulleted);
    expect(icon('zone.home'), Icons.place_outlined);
    expect(icon('remote.hub'), Icons.settings_remote_outlined);
    expect(icon('update.core'), Icons.inventory_2_outlined);
    expect(icon('sensor.anything'), Icons.sensors);
    expect(icon(''), Icons.sensors);
  });
}

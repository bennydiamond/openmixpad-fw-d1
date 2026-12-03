import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/siren_remote_update_popups.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  testWidgets('SirenControlPopup silences on tap when on and requires hold when off', (tester) async {
    final dispatched = <Map<String, dynamic>>[];

    final onSiren = HaEntityState(
      entityId: 'siren.hallway',
      name: 'Hallway Siren',
      state: 'on',
      controllable: true,
      capabilities: const {'turn_on', 'turn_off'},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SirenControlPopup(
          title: 'Hallway Siren',
          entity: onSiren,
          accentColor: const Color(0xFF38BDF8),
          controls: SirenControls.forHaEntity(onSiren, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('siren_btn_silence')));
    expect(dispatched, [
      {'service': 'turn_off', 'data': <String, dynamic>{}},
    ]);

    dispatched.clear();
    final offSiren = HaEntityState(
      entityId: 'siren.hallway',
      name: 'Hallway Siren',
      state: 'off',
      controllable: true,
      capabilities: const {'turn_on', 'turn_off', 'tones', 'volume_set', 'duration'},
      attributes: const {
        'available_tones': ['alarm', 'chime'],
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SirenControlPopup(
          title: 'Hallway Siren',
          entity: offSiren,
          accentColor: const Color(0xFF38BDF8),
          controls: SirenControls.forHaEntity(offSiren, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();

    // Bare tap must NOT trigger siren.turn_on.
    await tester.tap(find.byKey(const Key('siren_btn_sound')));
    await tester.pump();
    expect(dispatched, isEmpty);

    // Holding past long-press + hold duration triggers siren.turn_on.
    final g = await tester.startGesture(tester.getCenter(find.byKey(const Key('siren_btn_sound'))));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 850));
    await g.up();
    await tester.pump();
    expect(dispatched.length, 1);
    expect(dispatched.first['service'], 'turn_on');
  });

  testWidgets('RemoteControlPopup dispatches power and activity selection', (tester) async {
    final dispatched = <Map<String, dynamic>>[];
    final ent = HaEntityState(
      entityId: 'remote.living_tv',
      name: 'Living TV',
      state: 'on',
      controllable: true,
      capabilities: const {'on_off', 'activity'},
      attributes: const {
        'current_activity': 'Watch TV',
        'activity_list': ['Watch TV', 'Play PS5'],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: RemoteControlPopup(
          title: 'Living TV',
          entity: ent,
          accentColor: const Color(0xFF38BDF8),
          controls: RemoteControls.forHaEntity(ent, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('remote_btn_power')));
    // Swipe to page 2 for Activities.
    await tester.fling(find.byKey(const Key('remote_popup_pages')), const Offset(-300, 0), 800);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play PS5'));
    expect(dispatched, [
      {'service': 'turn_off', 'data': <String, dynamic>{}},
      {'service': 'turn_on', 'data': <String, dynamic>{'activity': 'Play PS5'}},
    ]);

    // Assumed-state remote shows separate Turn on / Turn off buttons.
    dispatched.clear();
    final ir = HaEntityState(
      entityId: 'remote.bedroom_ir',
      name: 'Bedroom IR',
      state: 'on',
      controllable: true,
      capabilities: const {'on_off'},
      attributes: const {'assumed_state': true},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteControlPopup(
          title: 'Bedroom IR',
          entity: ir,
          accentColor: const Color(0xFF38BDF8),
          controls: RemoteControls.forHaEntity(ir, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('remote_btn_turn_on')));
    await tester.tap(find.byKey(const Key('remote_btn_turn_off')));
    expect(dispatched, [
      {'service': 'turn_on', 'data': <String, dynamic>{}},
      {'service': 'turn_off', 'data': <String, dynamic>{}},
    ]);
  });

  testWidgets('UpdateControlPopup requires 2-step confirmation and hides actions while installing', (tester) async {
    final dispatched = <Map<String, dynamic>>[];
    final available = HaEntityState(
      entityId: 'update.firmware',
      name: 'Firmware',
      state: 'on',
      controllable: true,
      capabilities: const {'install', 'backup', 'skip'},
      attributes: const {
        'installed_version': '1.0.0',
        'latest_version': '1.1.0',
        'in_progress': false,
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: UpdateControlPopup(
          title: 'Firmware',
          entity: available,
          accentColor: const Color(0xFF38BDF8),
          controls: UpdateControls.forHaEntity(available, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();

    // First tap opens confirmation view without dispatching yet.
    await tester.tap(find.byKey(const Key('update_btn_install')));
    await tester.pump();
    expect(dispatched, isEmpty);
    expect(find.byKey(const Key('update_btn_confirm')), findsOneWidget);

    await tester.tap(find.byKey(const Key('update_btn_confirm')));
    await tester.pump();
    expect(dispatched, [
      {'service': 'install', 'data': <String, dynamic>{'backup': true}},
    ]);

    // While installing, action buttons are hidden.
    final installing = HaEntityState(
      entityId: 'update.firmware',
      name: 'Firmware',
      state: 'on',
      controllable: true,
      capabilities: const {'install', 'backup', 'skip'},
      attributes: const {
        'installed_version': '1.0.0',
        'latest_version': '1.1.0',
        'in_progress': true,
        'update_percentage': 42,
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: UpdateControlPopup(
          title: 'Firmware',
          entity: installing,
          accentColor: const Color(0xFF38BDF8),
          controls: UpdateControls.forHaEntity(installing, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('update_btn_install')), findsNothing);
    expect(find.byKey(const Key('update_popup_status')), findsOneWidget);

    // Live transition from installing -> off updates popup status color to emerald.
    final notifier = ValueNotifier<Map<String, HaEntityState>>({'update.firmware': installing});
    await tester.pumpWidget(
      MaterialApp(
        home: UpdateControlPopup(
          title: 'Firmware',
          entity: installing,
          accentColor: const Color(0xFF38BDF8),
          entityListenable: notifier,
          controls: UpdateControls.forHaEntity(installing),
        ),
      ),
    );
    await tester.pump();
    expect((tester.widget<Text>(find.byKey(const Key('update_popup_status'))).style?.color), const Color(0xFF38BDF8));

    notifier.value = {
      'update.firmware': HaEntityState(
        entityId: 'update.firmware',
        name: 'Firmware',
        state: 'off',
        controllable: true,
        capabilities: const {'install', 'backup', 'skip'},
        attributes: const {'installed_version': '1.1.0', 'latest_version': '1.1.0', 'in_progress': false},
      ),
    };
    await tester.pump();
    expect((tester.widget<Text>(find.byKey(const Key('update_popup_status'))).style?.color), const Color(0xFF34D399));
  });

  testWidgets('TileSlotPage shows tune badge only on ha_control, not ha_sensor', (tester) async {
    final ent = HaEntityState(
      entityId: 'siren.hallway',
      name: 'Hallway Siren',
      state: 'off',
      controllable: true,
      capabilities: const {'turn_on', 'turn_off'},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p',
              title: 'Safety',
              layout: SlotLayout.widgets,
              slots: [
                SlotConfig(widgetType: 'ha_control', entityId: 'siren.hallway', size: WidgetSize.medium),
                SlotConfig(widgetType: 'ha_sensor', entityId: 'siren.hallway', size: WidgetSize.small),
              ],
            ),
            haConnected: true,
            haEntities: {'siren.hallway': ent},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('siren_card_badge')), findsOneWidget);
  });
}

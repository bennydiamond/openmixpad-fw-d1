import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/lock_control.dart';
import 'package:mixpad_flutter_gui/widgets/lock_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';

void main() {
  HaEntityState makeLock({
    String state = 'locked',
    String changedBy = 'Keypad',
    int? batteryLevel = 88,
    Set<String> caps = const {'lock', 'unlock', 'open'},
    bool controllable = true,
  }) {
    return HaEntityState(
      entityId: 'lock.front_door',
      name: 'Front Door',
      state: state,
      controllable: controllable,
      capabilities: caps,
      lastChanged: DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String(),
      attributes: {
        if (changedBy.isNotEmpty) 'changed_by': changedBy,
        if (batteryLevel != null) 'battery_level': batteryLevel,
      },
    );
  }

  Widget wrap(Widget child) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 170, height: 320, child: child),
          ),
        ),
      );

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  testWidgets('LockCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_lock',
        title: size == WidgetSize.large ? '' : 'Entry',
        layout: SlotLayout.widgets,
        slots: [
          SlotConfig(
            entityId: 'lock.front_door',
            widgetType: 'ha_sensor',
            size: size,
          ),
        ],
      );

      await tester.pumpWidget(
        wrap(
          TileSlotPage(
            pageConfig: page,
            haEntities: {'lock.front_door': makeLock()},
            haConnected: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('lock_card')), findsOneWidget);
      expect(find.byKey(const Key('lock_card_more_icon')), findsNothing);
      expect(find.text(haWord('lock', 'locked')), findsOneWidget);
      expect(find.text('Keypad'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('LockCard shows unlocked and jammed states clearly', (tester) async {
    for (final entry in [('unlocked', haWord('lock', 'unlocked')), ('jammed', haWord('lock', 'jammed'))]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 170,
              height: 200,
              child: LockCard(
                slot: SlotConfig(entityId: 'lock.front_door', widgetType: 'ha_sensor', size: WidgetSize.medium),
                entity: makeLock(state: entry.$1, changedBy: ''),
                accentColor: const Color(0xFF34D399),
                hasCustomAccent: false,
                isUnlisted: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(entry.$2), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Controllable LockCard shows tune badge and opens popup on tap without acting', (tester) async {
    final sent = <String>[];
    final ent = makeLock(state: 'locked');
    await tester.pumpWidget(
      wrap(
        LockCard(
          slot: SlotConfig(
            entityId: 'lock.front_door',
            widgetType: 'ha_control',
            size: WidgetSize.medium,
          ),
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          isUnlisted: false,
          controls: LockControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('lock_card_more_icon')), findsOneWidget);

    await tester.tap(find.byKey(const Key('lock_card')));
    await settle(tester);

    expect(find.byKey(const Key('lock_details_popup')), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets('Locked popup requires hold-to-unlock', (tester) async {
    final sent = <String>[];
    final ent = makeLock(state: 'locked');
    await tester.pumpWidget(
      wrap(
        LockControlPopup(
          title: 'Front Door',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: LockControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await settle(tester);

    expect(find.byKey(const Key('lock_popup_unlock')), findsOneWidget);
    expect(find.byKey(const Key('lock_popup_open')), findsOneWidget);

    // Quick tap does not unlock.
    await tester.tap(find.byKey(const Key('lock_popup_unlock')));
    await settle(tester);
    expect(sent, isEmpty);

    // Full hold unlocks.
    final center = tester.getCenter(find.byKey(const Key('lock_popup_unlock')));
    final g = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 850));
    await g.up();
    await settle(tester);
    expect(sent, ['unlock']);

    // Full hold on Open from locked state dispatches open.
    final openCenter = tester.getCenter(find.byKey(const Key('lock_popup_open')));
    final g2 = await tester.startGesture(openCenter);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 850));
    await g2.up();
    await settle(tester);
    expect(sent, ['unlock', 'open']);
  });

  testWidgets('Unlocked popup locks on single tap and requires hold-to-open', (tester) async {
    final sent = <String>[];
    final ent = makeLock(state: 'unlocked', caps: const {'lock', 'unlock', 'open'});
    await tester.pumpWidget(
      wrap(
        LockControlPopup(
          title: 'Front Door',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: LockControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await settle(tester);

    expect(find.byKey(const Key('lock_popup_lock')), findsOneWidget);
    expect(find.byKey(const Key('lock_popup_open')), findsOneWidget);

    await tester.tap(find.byKey(const Key('lock_popup_lock')));
    await settle(tester);
    expect(sent, ['lock']);

    // Quick tap on Open does not unlatch.
    await tester.tap(find.byKey(const Key('lock_popup_open')));
    await settle(tester);
    expect(sent, ['lock']);

    // Full hold on Open dispatches open.
    final center = tester.getCenter(find.byKey(const Key('lock_popup_open')));
    final g = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 850));
    await g.up();
    await settle(tester);
    expect(sent, ['lock', 'open']);
  });

  testWidgets('Lock popup updates live and closes when control is withdrawn', (tester) async {
    final ent = makeLock(state: 'locked');
    final notifier = ValueNotifier<Map<String, HaEntityState>>({ent.entityId: ent});
    await tester.pumpWidget(
      wrap(
        LockCard(
          slot: SlotConfig(
            entityId: 'lock.front_door',
            widgetType: 'ha_control',
            size: WidgetSize.medium,
          ),
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          isUnlisted: false,
          entityListenable: notifier,
          controls: LockControls.forHaEntity(ent, dispatch: (_, __) {}),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('lock_card')));
    await settle(tester);
    expect(find.byKey(const Key('lock_popup_unlock')), findsOneWidget);

    notifier.value = {ent.entityId: makeLock(state: 'unlocked')};
    await settle(tester);
    expect(find.byKey(const Key('lock_popup_lock')), findsOneWidget);

    notifier.value = {ent.entityId: makeLock(state: 'unlocked', controllable: false)};
    await tester.pump();
    await settle(tester);
    expect(find.byKey(const Key('lock_details_popup')), findsNothing);
  });
}

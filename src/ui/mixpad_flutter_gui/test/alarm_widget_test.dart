import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/alarm_control.dart';
import 'package:mixpad_flutter_gui/widgets/alarm_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';

void main() {
  const allCaps = {
    'disarm',
    'arm_home',
    'arm_away',
    'arm_night',
    'arm_vacation',
    'arm_custom_bypass',
  };

  HaEntityState makeAlarm({
    String state = 'armed_away',
    String? changedBy,
    String lastChanged = '',
    Set<String> caps = allCaps,
    bool controllable = true,
  }) {
    return HaEntityState(
      entityId: 'alarm_control_panel.test_alarm',
      name: 'Home Alarm',
      state: state,
      controllable: controllable,
      capabilities: caps,
      lastChanged: lastChanged,
      attributes: {
        if (changedBy != null) 'changed_by': changedBy,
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

  testWidgets('AlarmCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_alarm',
        title: size == WidgetSize.large ? '' : 'Security',
        layout: SlotLayout.widgets,
        slots: [
          SlotConfig(
            entityId: 'alarm_control_panel.test_alarm',
            widgetType: 'ha_sensor',
            size: size,
          ),
        ],
      );

      await tester.pumpWidget(
        wrap(
          TileSlotPage(
            pageConfig: page,
            haEntities: {
              'alarm_control_panel.test_alarm': makeAlarm(
                changedBy: 'Alice',
                lastChanged: DateTime.now().subtract(const Duration(minutes: 5)).toUtc().toIso8601String(),
              ),
            },
            haConnected: true,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('alarm_card')), findsOneWidget);
      expect(find.byKey(const Key('alarm_card_more_icon')), findsNothing);
      expect(find.text(haWord('alarm_control_panel', 'armed_away')), findsOneWidget);
      if (size != WidgetSize.small) {
        expect(find.text('By Alice'), findsOneWidget);
        expect(find.byKey(const Key('alarm_card_ago')), findsOneWidget);
      } else {
        expect(find.byKey(const Key('alarm_card_ago')), findsNothing);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Controllable AlarmCard shows tune badge and opens popup on tap without acting', (tester) async {
    final sent = <String>[];
    final ent = makeAlarm(state: 'disarmed');
    await tester.pumpWidget(
      wrap(
        AlarmCard(
          slot: SlotConfig(
            entityId: 'alarm_control_panel.test_alarm',
            widgetType: 'ha_control',
            size: WidgetSize.medium,
          ),
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          isUnlisted: false,
          controls: AlarmControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('alarm_card_more_icon')), findsOneWidget);

    await tester.tap(find.byKey(const Key('alarm_card')));
    await settle(tester);

    expect(find.byKey(const Key('alarm_details_popup')), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets('Disarmed popup lists supported arm modes and dispatches on tap', (tester) async {
    final sent = <String>[];
    final ent = makeAlarm(state: 'disarmed', caps: {'disarm', 'arm_home', 'arm_away', 'arm_night'});
    await tester.pumpWidget(
      wrap(
        AlarmControlPopup(
          title: 'Home Alarm',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: AlarmControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await settle(tester);

    expect(find.text(t('alarm.arm_home')), findsOneWidget);
    expect(find.text(t('alarm.arm_away')), findsOneWidget);
    expect(find.text(t('alarm.arm_night')), findsOneWidget);
    expect(find.text(t('alarm.arm_vacation')), findsNothing);

    await tester.tap(find.text(t('alarm.arm_away')));
    await settle(tester);
    expect(sent, ['alarm_arm_away']);
  });

  testWidgets('Armed popup requires hold-to-disarm (quick tap and early release do not disarm)', (tester) async {
    final sent = <String>[];
    final ent = makeAlarm(state: 'armed_away', changedBy: 'Bob');
    await tester.pumpWidget(
      wrap(
        AlarmControlPopup(
          title: 'Home Alarm',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: AlarmControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await settle(tester);

    expect(find.byKey(const Key('alarm_popup_disarm')), findsOneWidget);
    expect(find.text(t('alarm.changed_by', {'who': 'Bob'})), findsOneWidget);

    // Quick tap does not disarm.
    await tester.tap(find.byKey(const Key('alarm_popup_disarm')));
    await settle(tester);
    expect(sent, isEmpty);

    // Early release after long press starts (before 800 ms fill completes) does not disarm.
    final center = tester.getCenter(find.byKey(const Key('alarm_popup_disarm')));
    final g1 = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 250));
    await g1.up();
    await settle(tester);
    expect(sent, isEmpty);

    // Full hold completes and dispatches alarm_disarm.
    final g2 = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 850));
    await g2.up();
    await settle(tester);
    expect(sent, ['alarm_disarm']);
  });

  testWidgets('Quick-arm popup without disarm capability shows code-required notice when armed', (tester) async {
    final ent = makeAlarm(state: 'armed_home', caps: {'arm_home', 'arm_away'});
    await tester.pumpWidget(
      wrap(
        AlarmControlPopup(
          title: 'Home Alarm',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: AlarmControls.forHaEntity(ent, dispatch: (_, __) {}),
        ),
      ),
    );
    await settle(tester);

    expect(find.byKey(const Key('alarm_popup_code_notice')), findsOneWidget);
    expect(find.text(t('alarm.disarm_requires_code')), findsOneWidget);
    expect(find.byKey(const Key('alarm_popup_disarm')), findsNothing);
  });

  testWidgets('Popup updates live and closes when control is withdrawn or swiped up', (tester) async {
    final ent = makeAlarm(state: 'disarmed');
    final notifier = ValueNotifier<Map<String, HaEntityState>>({ent.entityId: ent});
    await tester.pumpWidget(
      wrap(
        AlarmCard(
          slot: SlotConfig(
            entityId: 'alarm_control_panel.test_alarm',
            widgetType: 'ha_control',
            size: WidgetSize.medium,
          ),
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          isUnlisted: false,
          entityListenable: notifier,
          controls: AlarmControls.forHaEntity(ent, dispatch: (_, __) {}),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('alarm_card')));
    await settle(tester);
    expect(find.byKey(const Key('alarm_details_popup')), findsOneWidget);
    expect(find.text(t('alarm.arm_home')), findsOneWidget);

    // Live state transition to armed_away switches popup to Hold to Disarm.
    notifier.value = {ent.entityId: makeAlarm(state: 'armed_away')};
    await settle(tester);
    expect(find.byKey(const Key('alarm_popup_disarm')), findsOneWidget);

    // Withdrawing controllable closes the popup.
    notifier.value = {ent.entityId: makeAlarm(state: 'armed_away', controllable: false)};
    await tester.pump();
    await settle(tester);
    expect(find.byKey(const Key('alarm_details_popup')), findsNothing);
  });

  testWidgets('Trigger page requires hold-to-trigger and dispatches alarm_trigger', (tester) async {
    final sent = <String>[];
    final ent = makeAlarm(state: 'disarmed', caps: const {'disarm', 'arm_away', 'trigger'});
    await tester.pumpWidget(
      wrap(
        AlarmControlPopup(
          title: 'Home Alarm',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: AlarmControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await settle(tester);

    // Swipe to page 2 (Trigger page).
    await tester.drag(find.byKey(const Key('alarm_popup_pages')), const Offset(-140, 0));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(find.byKey(const Key('alarm_popup_trigger')), findsOneWidget);

    // Quick tap does not trigger.
    await tester.tap(find.byKey(const Key('alarm_popup_trigger')));
    await settle(tester);
    expect(sent, isEmpty);

    // Full hold triggers alarm_trigger.
    final center = tester.getCenter(find.byKey(const Key('alarm_popup_trigger')));
    final g = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 850));
    await g.up();
    await settle(tester);
    expect(sent, ['alarm_trigger']);
  });

  testWidgets('Trigger-only alarm shows trigger page directly as single page', (tester) async {
    final sent = <String>[];
    final ent = makeAlarm(state: 'armed_away', caps: const {'trigger'});
    await tester.pumpWidget(
      wrap(
        AlarmControlPopup(
          title: 'Home Alarm',
          entity: ent,
          accentColor: Colors.white,
          hasCustomAccent: false,
          controls: AlarmControls.forHaEntity(ent, dispatch: (s, _) => sent.add(s)),
        ),
      ),
    );
    await settle(tester);

    expect(find.byKey(const Key('alarm_popup_trigger')), findsOneWidget);
    expect(find.byKey(const Key('alarm_popup_code_notice')), findsNothing);
    expect(find.byKey(const Key('alarm_popup_no_actions')), findsNothing);
  });

  test('alarmStatusLabel and alarmStatusColor map key states', () {
    expect(alarmStatusLabel('disarmed'), haWord('alarm_control_panel', 'disarmed'));
    expect(alarmStatusLabel('armed_home'), haWord('alarm_control_panel', 'armed_home'));
    expect(alarmStatusLabel('triggered'), haWord('alarm_control_panel', 'triggered'));
    expect(alarmStatusColor('disarmed'), const Color(0xFF34D399));
    expect(alarmStatusColor('triggered'), const Color(0xFFFB7185));
    expect(alarmStatusColor('armed_away'), const Color(0xFFFF9500));
  });
}

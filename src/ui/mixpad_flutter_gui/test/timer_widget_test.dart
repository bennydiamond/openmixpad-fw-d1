import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/timer_control.dart';
import 'package:mixpad_flutter_gui/widgets/timer_widget.dart';

void main() {
  HaEntityState makeTimer({
    String state = 'idle',
    String duration = '0:05:00',
    String? remaining,
    String? finishesAt,
    Set<String> caps = const {'start', 'pause', 'cancel', 'finish', 'change'},
    bool controllable = true,
  }) {
    return HaEntityState(
      entityId: 'timer.kitchen',
      name: 'Kitchen',
      state: state,
      controllable: controllable,
      capabilities: caps,
      attributes: {
        'duration': duration,
        if (remaining != null) 'remaining': remaining,
        if (finishesAt != null) 'finishes_at': finishesAt,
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

  test('parseTimerDuration, formatTimerCountdown, and timerPresetsFor scale with initial duration', () {
    expect(parseTimerDuration('0:05:00'), const Duration(minutes: 5));
    expect(parseTimerDuration('01:02:03'), const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(parseTimerDuration(90), const Duration(seconds: 90));
    expect(formatTimerCountdown(const Duration(minutes: 5, seconds: 9)), '05:09');
    expect(formatTimerCountdown(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');

    expect(
      timerPresetsFor(const Duration(minutes: 5)).map((p) => p.$2).toList(),
      ['00:00:30', '00:01:00', '00:02:00', '00:05:00', '00:10:00'],
    );
    expect(
      timerPresetsFor(const Duration(hours: 2)).map((p) => p.$2).toList(),
      ['00:15:00', '00:30:00', '01:00:00', '01:30:00', '02:00:00'],
    );
  });

  testWidgets('TimerCard renders 1u, 2u, and 3u without overflow', (tester) async {
    final ent = makeTimer(state: 'paused', remaining: '0:02:30');
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final slot = SlotConfig(widgetType: 'ha_control', entityId: 'timer.kitchen', size: size);
      await tester.pumpWidget(
        wrap(
          TimerCard(
            slot: slot,
            entity: ent,
            accentColor: const Color(0xFF34D399),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: TimerControls.forHaEntity(ent),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('timer_card_countdown')), findsOneWidget);
      expect(find.text('02:30'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('TimerCard ticks when active and stops cleanly on dispose', (tester) async {
    final finishesAt = DateTime.now().toUtc().add(const Duration(seconds: 65)).toIso8601String();
    final ent = makeTimer(state: 'active', duration: '0:02:00', finishesAt: finishesAt);
    final slot = SlotConfig(widgetType: 'ha_control', entityId: 'timer.kitchen', size: WidgetSize.medium);
    final calls = <String>[];

    await tester.pumpWidget(
      wrap(
        TimerCard(
          slot: slot,
          entity: ent,
          accentColor: const Color(0xFF34D399),
          hasCustomAccent: false,
          isUnlisted: false,
          controls: TimerControls.forHaEntity(ent, dispatch: (svc, _) => calls.add(svc)),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const Key('timer_card_countdown')), findsOneWidget);

    await tester.longPress(find.byType(TimerCard));
    await tester.pump();
    expect(calls, ['pause']);

    // Disposing cancels periodic timer without leaking pending timers.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('TimerControlPopup dispatches idle, active, and paused actions', (tester) async {
    final dispatched = <Map<String, dynamic>>[];

    // Idle state -> Start & presets
    final idleEnt = makeTimer(state: 'idle', duration: '0:05:00');
    await tester.pumpWidget(
      MaterialApp(
        home: TimerControlPopup(
          title: 'Kitchen',
          entity: idleEnt,
          accentColor: const Color(0xFF34D399),
          hasCustomAccent: false,
          controls: TimerControls.forHaEntity(
            idleEnt,
            dispatch: (s, d) => dispatched.add({'service': s, 'data': d}),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('timer_btn_start')));
    await tester.tap(find.byKey(const Key('timer_preset_00:05:00')));
    expect(dispatched, [
      {'service': 'start', 'data': <String, dynamic>{}},
      {'service': 'start', 'data': <String, dynamic>{'duration': '00:05:00'}},
    ]);

    // Active state -> Pause, -1m, +1m, Cancel, Finish
    dispatched.clear();
    final activeEnt = makeTimer(
      state: 'active',
      duration: '0:05:00',
      finishesAt: DateTime.now().toUtc().add(const Duration(minutes: 3)).toIso8601String(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: TimerControlPopup(
          title: 'Kitchen',
          entity: activeEnt,
          accentColor: const Color(0xFF34D399),
          hasCustomAccent: false,
          controls: TimerControls.forHaEntity(
            activeEnt,
            dispatch: (s, d) => dispatched.add({'service': s, 'data': d}),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('timer_btn_pause')));
    await tester.tap(find.byKey(const Key('timer_btn_minus_1m')));
    await tester.tap(find.byKey(const Key('timer_btn_plus_1m')));
    await tester.tap(find.byKey(const Key('timer_btn_cancel')));
    await tester.tap(find.byKey(const Key('timer_btn_finish')));
    expect(dispatched, [
      {'service': 'pause', 'data': <String, dynamic>{}},
      {'service': 'change', 'data': <String, dynamic>{'duration': '-00:01:00'}},
      {'service': 'change', 'data': <String, dynamic>{'duration': '+00:01:00'}},
      {'service': 'cancel', 'data': <String, dynamic>{}},
      {'service': 'finish', 'data': <String, dynamic>{}},
    ]);

    // Dispose cleanly
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('TileSlotPage routes ha_sensor timer to read-only TimerCard', (tester) async {
    final ent = makeTimer(state: 'paused', remaining: '0:01:15', controllable: false, caps: const {});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p',
              title: 'Timers',
              layout: SlotLayout.widgets,
              slots: [SlotConfig(widgetType: 'ha_sensor', entityId: 'timer.kitchen', size: WidgetSize.medium)],
            ),
            haConnected: true,
            haEntities: {'timer.kitchen': ent},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(TimerCard), findsOneWidget);
    expect(find.byIcon(Icons.info_outline), findsOneWidget);

    await tester.tap(find.byType(TimerCard));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('timer_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('timer_btn_start')), findsNothing);
  });
}

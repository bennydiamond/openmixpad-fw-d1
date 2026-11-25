import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/alarm_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';

void main() {
  HaEntityState makeAlarm({
    String state = 'armed_away',
    String? changedBy,
  }) {
    return HaEntityState(
      entityId: 'alarm_control_panel.test_alarm',
      name: 'Home Alarm',
      state: state,
      attributes: {
        if (changedBy != null) 'changed_by': changedBy,
      },
    );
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
            widgetType: 'alarm_control_panel',
            size: size,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 170,
                height: 320,
                child: TileSlotPage(
                  pageConfig: page,
                  haEntities: {'alarm_control_panel.test_alarm': makeAlarm(changedBy: 'Alice')},
                  haConnected: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('alarm_card')), findsOneWidget);
      expect(find.text(haWord('alarm_control_panel', 'armed_away')), findsOneWidget);
      if (size != WidgetSize.small) {
        expect(find.text('By Alice'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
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

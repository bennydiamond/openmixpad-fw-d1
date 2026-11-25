import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/lock_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';

void main() {
  HaEntityState makeLock({
    String state = 'locked',
    String changedBy = 'Keypad',
    int? batteryLevel = 88,
  }) {
    return HaEntityState(
      entityId: 'lock.front_door',
      name: 'Front Door',
      state: state,
      lastChanged: DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String(),
      attributes: {
        if (changedBy.isNotEmpty) 'changed_by': changedBy,
        if (batteryLevel != null) 'battery_level': batteryLevel,
      },
    );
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
            widgetType: 'lock',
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
                  haEntities: {'lock.front_door': makeLock()},
                  haConnected: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('lock_card')), findsOneWidget);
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
                slot: SlotConfig(entityId: 'lock.front_door', widgetType: 'lock', size: WidgetSize.medium),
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
}

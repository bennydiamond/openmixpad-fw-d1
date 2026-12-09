import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/climate_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';

void main() {
  HaEntityState makeClimate({
    String hvacMode = 'heat',
    String hvacAction = 'heating',
    Map<String, dynamic>? extraAttrs,
  }) {
    return HaEntityState(
      entityId: 'climate.living_room',
      name: 'Living Room',
      state: hvacMode,
      unit: '°C',
      attributes: {
        'current_temperature': 20.5,
        'temperature': 21.5,
        'temperature_unit': '°C',
        'hvac_action': hvacAction,
        'current_humidity': 45,
        'preset_mode': 'home',
        ...?extraAttrs,
      },
    );
  }

  testWidgets('ClimateCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_climate',
        title: size == WidgetSize.large ? '' : 'Climate',
        layout: SlotLayout.widgets,
        slots: [
          SlotConfig(
            entityId: 'climate.living_room',
            widgetType: 'climate',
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
                  haEntities: {'climate.living_room': makeClimate()},
                  haConnected: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('climate_card')), findsOneWidget);
      if (size == WidgetSize.small) {
        expect(tester.widget<ClimateStatusIcon>(find.byType(ClimateStatusIcon)).animate, isTrue);
      }
      expect(find.text('20.5°C'), findsOneWidget);
      expect(find.textContaining(haWord('climate', 'heating', attribute: 'hvac_action')), findsWidgets);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Tapping ClimateCard opens details popup, updates live, and closes on swipe up or inactivity', (tester) async {
    final entity = makeClimate(hvacMode: 'cool', hvacAction: 'cooling');
    final notifier = ValueNotifier<Map<String, HaEntityState>>({entity.entityId: entity});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 170,
            height: 200,
            child: ClimateCard(
              slot: SlotConfig(entityId: entity.entityId, widgetType: 'climate', size: WidgetSize.medium),
              entity: entity,
              accentColor: const Color(0xFF38BDF8),
              hasCustomAccent: false,
              isUnlisted: false,
              entityListenable: notifier,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('climate_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('climate_details_popup')), findsOneWidget);
    expect(find.text(haWord('climate', 'cooling', attribute: 'hvac_action')), findsOneWidget);

    // Live update while popup is open (e.g. setpoint & mode changed in HA)
    final updated = makeClimate(
      hvacMode: 'heat',
      hvacAction: 'heating',
      extraAttrs: {'temperature': 23.0, 'current_temperature': 19.5},
    );
    notifier.value = {entity.entityId: updated};
    await tester.pump();
    expect(find.text(haWord('climate', 'heating', attribute: 'hvac_action')), findsOneWidget);
    expect(find.text('19.5°C'), findsOneWidget);
    expect(find.text('23°C'), findsOneWidget);

    await tester.fling(find.byKey(const Key('climate_details_popup')), const Offset(0, -160), 800);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('climate_details_popup')), findsNothing);

    // Re-open and verify 12s inactivity auto-close
    await tester.tap(find.byKey(const Key('climate_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('climate_details_popup')), findsOneWidget);

    await tester.pump(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('climate_details_popup')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

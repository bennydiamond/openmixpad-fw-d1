import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  Widget host(String widgetType, {String entityId = '', Widget Function(SlotConfig slot)? builder}) {
    final page = PageConfig(
      id: 'p3',
      title: 'Lights',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: entityId, widgetType: widgetType, size: WidgetSize.small)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, mainSwitchBuilder: builder),
          ),
        ),
      ),
    );
  }

  testWidgets("a device light widget on any page is the screen's own light tile, not an inert card", (tester) async {
    var taps = 0;
    await tester.pumpWidget(host('local_control', entityId: 'openmixpad.light', builder: (slot) {
      expect(slot.isDeviceLight, isTrue);
      return GestureDetector(
        key: const Key('light_tile'),
        onTap: () => taps++,
        child: const SizedBox.expand(child: Text('light tile')),
      );
    }));
    await tester.pump();
    expect(find.text('light tile'), findsOneWidget);
    expect(find.text(t('sensor.badge_control')), findsNothing);
    await tester.tap(find.byKey(const Key('light_tile')));
    expect(taps, 1);

    for (final legacy in ['main_switch', 'control', 'switch', 'light']) {
      expect(SlotConfig(entityId: '', widgetType: legacy).isDeviceLight, isFalse, reason: legacy);
    }
  });

  testWidgets('a page can hold several local lights, or none', (tester) async {
    PageConfig page(List<SlotConfig> slots) => PageConfig(id: 'p', title: '', layout: SlotLayout.widgets, slots: slots);
    Widget at(PageConfig pg) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 170,
              height: 320,
              child: TileSlotPage(pageConfig: pg, mainSwitchBuilder: (slot) => Text('light ${slot.size.name}')),
            ),
          ),
        );
    await tester.pumpWidget(at(page([
      SlotConfig(entityId: 'openmixpad.light', widgetType: 'local_control', size: WidgetSize.medium),
      SlotConfig(entityId: 'openmixpad.light', widgetType: 'local_control', size: WidgetSize.small),
    ])));
    await tester.pump();
    expect(find.text('light medium'), findsOneWidget);
    expect(find.text('light small'), findsOneWidget);
    await tester.pumpWidget(at(page(const [])));
    await tester.pump();
    expect(find.textContaining('light '), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Home Assistant entity widget never becomes the light tile', (tester) async {
    var built = 0;
    await tester.pumpWidget(host('ha_sensor', builder: (slot) {
      built++;
      return const SizedBox();
    }));
    await tester.pump();
    expect(built, 0);
    expect(SlotConfig(entityId: 'sensor.x', widgetType: 'ha_sensor').isDeviceLight, isFalse);
  });
}

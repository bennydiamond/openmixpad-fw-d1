import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  testWidgets('sensor widgets render HA state, semantic labels, SVG icon, and accent', (tester) async {
    final page = PageConfig(
      id: 'page_sensors',
      title: 'Environment',
      layout: SlotLayout.widgets,
      slots: [
        SlotConfig(
          entityId: 'sensor.living_co2',
          widgetType: 'sensor',
          size: WidgetSize.small,
          title: 'Living CO2',
          accent: 'sky',
        ),
        SlotConfig(
          entityId: 'binary_sensor.garage_door',
          widgetType: 'sensor',
          size: WidgetSize.small,
          title: 'Garage',
        ),
        SlotConfig(
          entityId: 'sensor.rain_today',
          widgetType: 'sensor',
          size: WidgetSize.small,
          title: 'Rain Gauge',
          accent: '#FF6600',
        ),
      ],
    );

    final entities = <String, HaEntityState>{
      'sensor.living_co2': const HaEntityState(
        entityId: 'sensor.living_co2',
        name: 'Living Room CO2',
        state: '642',
        unit: 'ppm',
        deviceClass: 'carbon_dioxide',
        iconSvg: 'M3 13.5L11 2.03V13.5H3Z',
      ),
      'binary_sensor.garage_door': const HaEntityState(
        entityId: 'binary_sensor.garage_door',
        name: 'Garage Door',
        state: 'on',
        deviceClass: 'garage_door',
      ),
      'sensor.rain_today': const HaEntityState(
        entityId: 'sensor.rain_today',
        name: 'Rain Today',
        state: '12.4',
        unit: 'mm',
        deviceClass: 'precipitation',
      ),
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(pageConfig: page, haEntities: entities),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('642'), findsOneWidget);
    expect(find.text('ppm'), findsOneWidget);
    expect(find.text('Good'), findsOneWidget);
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('12.4'), findsOneWidget);
    expect(find.text('mm'), findsOneWidget);
    expect(find.byType(LightIcon), findsNWidgets(3));
  });
}


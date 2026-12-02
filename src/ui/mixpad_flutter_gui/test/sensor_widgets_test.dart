import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  testWidgets('sensor widgets render HA state, semantic labels, SVG icon, and accent', (tester) async {
    final page = PageConfig(
      id: 'page_sensors',
      title: 'Environment',
      layout: SlotLayout.widgets,
      slots: [
        SlotConfig(
          entityId: 'sensor.living_co2',
          widgetType: 'ha_sensor',
          size: WidgetSize.small,
          title: 'Living CO2',
          accent: 'sky',
        ),
        SlotConfig(
          entityId: 'binary_sensor.garage_door',
          widgetType: 'ha_sensor',
          size: WidgetSize.small,
          title: 'Garage',
        ),
        SlotConfig(
          entityId: 'sensor.rain_today',
          widgetType: 'ha_sensor',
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
          body: TileSlotPage(pageConfig: page, haEntities: entities, haConnected: true),
        ),
      ),
    );
    // pumpAndSettle would never return: a label too wide for its tile scrolls for ever.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('642 ppm'), findsOneWidget);
    expect(find.text(t('sensor.chip_good')), findsOneWidget);
    expect(find.text(haWord('binary_sensor', 'on', deviceClass: 'garage_door')), findsOneWidget);
    expect(find.text('12.4 mm'), findsOneWidget);
    expect(find.byType(LightIcon), findsNWidgets(3));
  });

  testWidgets('overflowing sensor names and values use forward-scrolling marquee', (tester) async {
    final page = PageConfig(
      id: 'page_long',
      title: 'Long',
      layout: SlotLayout.widgets,
      slots: [
        SlotConfig(
          entityId: 'sensor.next_backup',
          widgetType: 'ha_sensor',
          size: WidgetSize.small,
          title: 'Backup Manager Next Scheduled Run',
        ),
      ],
    );

    final entities = <String, HaEntityState>{
      'sensor.next_backup': const HaEntityState(
        entityId: 'sensor.next_backup',
        name: 'Backup Manager Next Scheduled Run',
        state: '2026-11-19T04:00:00+00:00',
      ),
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(pageConfig: page, haEntities: entities, haConnected: true),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Backup Manager Next Scheduled Run'), findsOneWidget);
    expect(find.text('2026-11-19T04:00:00+00:00'), findsOneWidget);
    expect(find.byType(ClipRect), findsAtLeastNWidgets(2));
  });

  testWidgets('sensor widget shows allowlist warning when entity is removed from HA allowlist', (tester) async {
    final page = PageConfig(
      id: 'page_unlisted',
      title: 'Sensors',
      layout: SlotLayout.widgets,
      slots: [
        SlotConfig(
          entityId: 'sensor.secret_temp',
          widgetType: 'ha_sensor',
          size: WidgetSize.small,
          title: 'Secret Temp',
        ),
        SlotConfig(
          entityId: 'sensor.secret_power',
          widgetType: 'ha_sensor',
          size: WidgetSize.medium,
          title: 'Secret Power',
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(
            pageConfig: page,
            haEntities: const {},
            haConnected: true,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Secret Temp'), findsOneWidget);
    expect(find.text(t('sensor.unlisted')), findsOneWidget);
    expect(find.text(t('sensor.chip_allowlist')), findsOneWidget);
    expect(find.text('Secret Power'), findsOneWidget);
    expect(find.text(t('sensor.not_in_allowlist')), findsOneWidget);
    expect(find.text(t('sensor.chip_removed')), findsOneWidget);
  });

  testWidgets('sensor widgets preserve HA decimal precision (e.g. 0.03 A, 3.14 W)', (tester) async {
    final page = PageConfig(
      id: 'page_precision',
      title: 'Power',
      layout: SlotLayout.widgets,
      slots: [
        SlotConfig(entityId: 'sensor.cur', widgetType: 'ha_sensor', size: WidgetSize.small, title: 'Current'),
        SlotConfig(entityId: 'sensor.pwr', widgetType: 'ha_sensor', size: WidgetSize.small, title: 'Power'),
      ],
    );
    final entities = <String, HaEntityState>{
      'sensor.cur': const HaEntityState(entityId: 'sensor.cur', name: 'Current', state: '0.03', unit: 'A'),
      'sensor.pwr': const HaEntityState(entityId: 'sensor.pwr', name: 'Power', state: '3.14', unit: 'W'),
    };
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TileSlotPage(pageConfig: page, haEntities: entities, haConnected: true)),
      ),
    );
    await tester.pump();
    expect(find.text('0.03 A'), findsOneWidget);
    expect(find.text('3.14 W'), findsOneWidget);
  });
}


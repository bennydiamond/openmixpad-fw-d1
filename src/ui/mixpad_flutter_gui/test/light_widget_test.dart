import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/light_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  testWidgets('on/off-only light toggles on tap at 1u/2u/3u without overflow', (tester) async {
    final dispatched = <(String, Map<String, dynamic>)>[];
    final onOffLight = HaEntityState(
      entityId: 'light.porch',
      state: 'off',
      name: 'Porch',
      controllable: true,
      capabilities: const {'on_off'},
    );

    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      dispatched.clear();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: size == WidgetSize.small ? 152 : 212,
            height: size == WidgetSize.large ? 320 : 152,
            child: RemoteLightCard(
              slot: SlotConfig(entityId: 'light.porch', widgetType: 'ha_control', size: size),
              entity: onOffLight,
              accentColor: const Color(0xFFFF9500),
              hasCustomAccent: false,
              isUnlisted: false,
              controls: RemoteLightControls.forHaEntity(onOffLight, dispatch: (s, d) => dispatched.add((s, d))),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const Key('remote_light_card')));
      expect(dispatched.length, 1);
      expect(dispatched.first.$1, 'toggle');
      expect(dispatched.first.$2, isEmpty);
    }
  });

  testWidgets('3u dimmable light slider throttles and sends brightness_pct on release', (tester) async {
    final dispatched = <(String, Map<String, dynamic>)>[];
    final dimLight = HaEntityState(
      entityId: 'light.living',
      state: 'on',
      name: 'Living',
      controllable: true,
      capabilities: const {'on_off', 'brightness', 'color_temp'},
      attributes: const {'brightness': 128, 'color_temp_kelvin': 3000},
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 212,
          height: 320,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.living', widgetType: 'ha_control', size: WidgetSize.large),
            entity: dimLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: RemoteLightControls.forHaEntity(dimLight, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));

    await tester.tap(find.byKey(const Key('light_card_power_btn')));
    expect(dispatched.last.$1, 'toggle');

    await tester.drag(find.byKey(const Key('remote_light_3u_slider')), const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 250));
    expect(dispatched.any((e) => e.$1 == 'turn_on' && e.$2.containsKey('brightness_pct')), isTrue);
  });

  testWidgets('remote light popup pages, color swatches, effects, and ha_sensor read-only gating', (tester) async {
    final dispatched = <(String, Map<String, dynamic>)>[];
    final fullLight = HaEntityState(
      entityId: 'light.rgb',
      state: 'on',
      name: 'RGB Strip',
      controllable: true,
      capabilities: const {'on_off', 'brightness', 'color_temp', 'color', 'effect'},
      attributes: const {
        'brightness': 200,
        'color_temp_kelvin': 4000,
        'min_color_temp_kelvin': 2700,
        'max_color_temp_kelvin': 6500,
        'rgb_color': [255, 255, 255],
        'effect': 'Pulse',
        'effect_list': ['Rainbow', 'Pulse'],
      },
    );
    final notifier = ValueNotifier<Map<String, HaEntityState>>({'light.rgb': fullLight});

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 212,
          height: 200,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.rgb', widgetType: 'ha_control', size: WidgetSize.medium),
            entity: fullLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            isUnlisted: false,
            entityListenable: notifier,
            controls: RemoteLightControls.forHaEntity(fullLight, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));

    await tester.tap(find.byKey(const Key('light_card_more_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_brightness_page')), findsOneWidget);

    await tester.fling(find.byKey(const Key('light_popup_pageview')), const Offset(-120, 0), 800);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_color_temp_page')), findsOneWidget);
    await tester.tap(find.byKey(const Key('light_popup_ct_warm')));
    expect(dispatched.last.$1, 'turn_on');
    expect(dispatched.last.$2, {'color_temp_kelvin': 2700});

    await tester.fling(find.byKey(const Key('light_popup_pageview')), const Offset(-120, 0), 800);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_color_page')), findsOneWidget);
    await tester.tap(find.byKey(const Key('light_swatch_blue')));
    expect(dispatched.last.$1, 'turn_on');
    expect(dispatched.last.$2, {'rgb_color': [59, 130, 246]});

    await tester.fling(find.byKey(const Key('light_popup_pageview')), const Offset(-120, 0), 800);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('light_popup_effects_page')), findsOneWidget);
    await tester.tap(find.text('Rainbow'));
    expect(dispatched.last.$1, 'turn_on');
    expect(dispatched.last.$2, {'effect': 'Rainbow'});

    // Losing remote controllability closes the popup.
    notifier.value = {
      'light.rgb': HaEntityState(
        entityId: 'light.rgb',
        state: 'on',
        name: 'RGB Strip',
        controllable: false,
        capabilities: const {'on_off'},
      ),
    };
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('remote_light_details_popup')), findsNothing);

    // ha_sensor slot stays read-only even when entity.controllable == true.
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 480,
          height: 480,
          child: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p1',
              title: 'P1',
              layout: SlotLayout.widgets,
              slots: [SlotConfig(entityId: 'light.rgb', widgetType: 'ha_sensor', size: WidgetSize.medium)],
            ),
            haEntities: {'light.rgb': fullLight},
            haConnected: true,
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('light_card_more_btn')), findsNothing);
  });

  testWidgets('1u controllable dimmable light shows top-right popup indicator', (tester) async {
    final dimLight = HaEntityState(
      entityId: 'light.bed_light',
      state: 'on',
      name: 'Bed Light',
      controllable: true,
      capabilities: const {'on_off', 'brightness'},
      attributes: const {'brightness': 128},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 152,
          height: 100,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.bed_light', widgetType: 'ha_control', size: WidgetSize.small),
            entity: dimLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: RemoteLightControls.forHaEntity(dimLight, dispatch: (_, __) {}),
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('light_card_more_btn')), findsOneWidget);
  });

  testWidgets('2u and 3u cards show color/Kelvin, active effect, and brightness backdrop on ha_control and ha_sensor',
      (tester) async {
    final ctEffectLight = HaEntityState(
      entityId: 'light.desk',
      state: 'on',
      name: 'Desk Lamp',
      controllable: true,
      capabilities: const {'on_off', 'brightness', 'color_temp', 'effect'},
      attributes: const {
        'brightness': 128, // ~50%
        'color_mode': 'color_temp',
        'color_temp_kelvin': 2700,
        'rgb_color': [255, 200, 140], // stale/computed RGB should not beat color_mode == color_temp
        'effect': 'Fireplace',
        'effect_list': ['Fireplace', 'Pulse'],
      },
    );

    // 2u ha_sensor (read-only): faint color backdrop + solid brightness fill + Kelvin + effect pill
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 186,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.desk', widgetType: 'ha_sensor', size: WidgetSize.medium),
            entity: ctEffectLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            isUnlisted: false,
          ),
        ),
      ),
    ));
    expect(find.text('50%'), findsOneWidget);
    expect(find.textContaining(' · 2700K'), findsOneWidget);
    expect(find.byKey(const Key('light_card_effect_pill')), findsOneWidget);
    expect(find.text('Fireplace'), findsOneWidget);
    final sensorPaint = tester.widget<CustomPaint>(find.byKey(const Key('remote_light_card')));
    final sensorPainter = sensorPaint.painter as RemoteLightBackdropPainter;
    expect(sensorPainter.isPowered, isTrue);
    expect(sensorPainter.fillFraction, closeTo(0.08 + 0.92 * 0.50, 0.01));

    // 2u ha_control when off: faint backdrop remains color-tinted with 0.0 solid fill and no effect pill
    final offRgbLight = HaEntityState(
      entityId: 'light.desk',
      state: 'off',
      name: 'Desk Lamp',
      controllable: true,
      capabilities: const {'on_off', 'brightness', 'color'},
      attributes: const {'rgb_color': [59, 130, 246]},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 186,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.desk', widgetType: 'ha_control', size: WidgetSize.medium),
            entity: offRgbLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: RemoteLightControls.forHaEntity(offRgbLight, dispatch: (_, __) {}),
          ),
        ),
      ),
    ));
    final offPaint = tester.widget<CustomPaint>(find.byKey(const Key('remote_light_card')));
    final offPainter = offPaint.painter as RemoteLightBackdropPainter;
    expect(offPainter.isPowered, isFalse);
    expect(offPainter.fillFraction, 0.0);
    expect(offPainter.tintColor, const Color(0xFF3B82F6));
    expect(find.byKey(const Key('light_card_effect_pill')), findsNothing);

    // 3u interactive dimmable ha_control: bottom button shows live Kelvin + effect summary
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 308,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.desk', widgetType: 'ha_control', size: WidgetSize.large),
            entity: ctEffectLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: RemoteLightControls.forHaEntity(ctEffectLight, dispatch: (_, __) {}),
          ),
        ),
      ),
    ));
    expect(find.text('2700K · Fireplace'), findsOneWidget);
  });

  testWidgets('the 3u slider card shows a long name under the level, and keeps most of its height for the slider', (tester) async {
    const name = 'Lights of the long corridor upstairs';
    final light = HaEntityState(
      entityId: 'light.corridor',
      state: 'on',
      name: name,
      controllable: true,
      capabilities: const {'on_off', 'brightness', 'color'},
      attributes: const {'brightness': 128},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 162,
            height: 279, // a page with a title
            child: RemoteLightCard(
              slot: SlotConfig(entityId: 'light.corridor', widgetType: 'ha_control', size: WidgetSize.large),
              entity: light,
              accentColor: const Color(0xFFFF9500),
              hasCustomAccent: false,
              isUnlisted: false,
              controls: RemoteLightControls.forHaEntity(light, dispatch: (_, __) {}),
            ),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text(name)).top, greaterThanOrEqualTo(tester.getRect(find.text('50%')).bottom));
    expect(tester.getSize(find.text(name)).width, greaterThan(115));
    expect(tester.getSize(find.byKey(const Key('remote_light_3u_slider'))).height, greaterThan(135));
  });

  testWidgets('3u slider while off previews locally and sends turn_on only on release', (tester) async {
    final dispatched = <(String, Map<String, dynamic>)>[];
    final offLight = HaEntityState(
      entityId: 'light.bedroom',
      state: 'off',
      name: 'Bedroom',
      controllable: true,
      capabilities: const {'on_off', 'brightness'},
      attributes: const {'brightness': 128},
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 308,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.bedroom', widgetType: 'ha_control', size: WidgetSize.large),
            entity: offLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: RemoteLightControls.forHaEntity(offLight, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));

    final sliderCenter = tester.getCenter(find.byKey(const Key('remote_light_3u_slider')));
    final gesture = await tester.startGesture(sliderCenter);
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump(const Duration(milliseconds: 250));
    expect(dispatched, isEmpty);

    await gesture.up();
    await tester.pump();
    expect(dispatched.length, 1);
    expect(dispatched.first.$1, 'turn_on');
    expect(dispatched.first.$2.containsKey('brightness_pct'), isTrue);
  });

  testWidgets('unavailable light uses neutral grey backdrop even with custom accent', (tester) async {
    final offlineLight = HaEntityState(
      entityId: 'light.hall',
      state: 'unavailable',
      name: 'Hall',
      controllable: false,
      attributes: const {'rgb_color': [59, 130, 246]},
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 186,
          child: RemoteLightCard(
            slot: SlotConfig(entityId: 'light.hall', widgetType: 'ha_sensor', size: WidgetSize.medium, accent: 'sky'),
            entity: offlineLight,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: true,
            isUnlisted: false,
          ),
        ),
      ),
    ));

    final paint = tester.widget<CustomPaint>(find.byKey(const Key('remote_light_card')));
    final painter = paint.painter as RemoteLightBackdropPainter;
    expect(painter.isPowered, isFalse);
    expect(painter.fillFraction, 0.0);
    expect(painter.tintColor, const Color(0xFF64748B));
  });

  testWidgets('color temp +/- buttons support hold-to-repeat and stop cleanly on release', (tester) async {
    final dispatched = <int>[];
    final ctLight = HaEntityState(
      entityId: 'light.desk',
      state: 'on',
      name: 'Desk',
      controllable: true,
      capabilities: const {'on_off', 'color_temp'},
      attributes: const {
        'color_temp_kelvin': 3500,
        'min_color_temp_kelvin': 2200,
        'max_color_temp_kelvin': 6500,
      },
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170,
          height: 320,
          child: RemoteLightDetailsPopup(
            title: 'Desk',
            entity: ctLight,
            accentColor: const Color(0xFFFF9500),
            hasCustomAccent: false,
            controls: RemoteLightControls.forHaEntity(
              ctLight,
              dispatch: (s, d) {
                if (s == 'turn_on' && d['color_temp_kelvin'] is int) {
                  dispatched.add(d['color_temp_kelvin'] as int);
                }
              },
            ),
          ),
        ),
      ),
    ));

    final coolerCenter = tester.getCenter(find.byKey(const Key('light_popup_ct_cooler')));
    final gesture = await tester.startGesture(coolerCenter);
    // Inside a PageView, TapGestureRecognizer waits kPressTimeout (100 ms) before firing onTapDown.
    await tester.pump(const Duration(milliseconds: 110));
    // First immediate step: 3500 -> 3750
    expect(dispatched, [3750]);

    // Hold past 350 ms delay + 2 repeat intervals (150 ms each) -> 4000, 4250
    await tester.pump(const Duration(milliseconds: 660));
    expect(dispatched, [3750, 4000, 4250]);
    expect(find.text('4250 K'), findsOneWidget);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(dispatched.length, 3);
  });
}

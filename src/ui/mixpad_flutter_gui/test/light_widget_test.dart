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
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/camera_overlay_bundle.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/camera_video_overlay_bar.dart';
import 'package:mixpad_flutter_gui/widgets/camera_widget.dart';

void main() {
  testWidgets('CameraVideoOverlayBar renders 2 slots, toggles light, and shows sensor', (tester) async {
    final actions = <(String, String)>[];
    final bundles = parseCameraOverlayBundles({
      'camera.front_door': {
        'show_on_3u': true,
        'slots': [
          {'entity_id': 'light.porch', 'label': 'Porch'},
          {'entity_id': 'binary_sensor.front_motion'},
        ],
      },
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: CameraVideoOverlayBar(
              bundle: bundles['camera.front_door']!,
              haEntities: const {
                'light.porch': HaEntityState(entityId: 'light.porch', name: 'Porch Light', state: 'off'),
                'binary_sensor.front_motion': HaEntityState(
                  entityId: 'binary_sensor.front_motion',
                  name: 'Front Motion',
                  state: 'on',
                  attributes: {'device_class': 'motion'},
                ),
              },
              haConnected: true,
              onAction: (id, svc) => actions.add((id, svc)),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('camera_video_overlay_bar')), findsOneWidget);
    expect(find.text('Porch'), findsOneWidget);
    expect(find.text('Front Motion'), findsOneWidget);

    await tester.tap(find.byKey(const Key('camera_bundle_slot_light.porch')));
    expect(actions, [('light.porch', 'turn_on')]);

    // Tapping a binary_sensor does not dispatch an action.
    await tester.tap(find.byKey(const Key('camera_bundle_slot_binary_sensor.front_motion')));
    expect(actions.length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CameraVideoOverlayBar filters removed entities and disables unavailable/offline', (tester) async {
    final actions = <(String, String)>[];
    const bundle = CameraOverlayBundle(
      slots: [
        CameraOverlaySlot(entityId: 'light.porch'),
        CameraOverlaySlot(entityId: 'switch.removed'),
      ],
    );

    // switch.removed is absent from haEntities; light.porch is unavailable.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CameraVideoOverlayBar(
            bundle: bundle,
            haEntities: const {
              'light.porch': HaEntityState(entityId: 'light.porch', name: 'Porch', state: 'unavailable'),
            },
            haConnected: true,
            onAction: (id, svc) => actions.add((id, svc)),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('camera_bundle_slot_light.porch')), findsOneWidget);
    expect(find.byKey(const Key('camera_bundle_slot_switch.removed')), findsNothing);
    await tester.tap(find.byKey(const Key('camera_bundle_slot_light.porch')));
    expect(actions, isEmpty);

    // When HA link is severed, even an available light is disabled.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CameraVideoOverlayBar(
            bundle: bundle,
            haEntities: const {
              'light.porch': HaEntityState(entityId: 'light.porch', name: 'Porch', state: 'off'),
            },
            haConnected: false,
            onAction: (id, svc) => actions.add((id, svc)),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('camera_bundle_slot_light.porch')));
    expect(actions, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CameraVideoOverlayBar requires 800ms hold to unlock a locked lock', (tester) async {
    final actions = <(String, String)>[];
    const bundle = CameraOverlayBundle(
      slots: [CameraOverlaySlot(entityId: 'lock.front_door')],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CameraVideoOverlayBar(
            bundle: bundle,
            haEntities: const {
              'lock.front_door': HaEntityState(entityId: 'lock.front_door', name: 'Front Door', state: 'locked'),
            },
            haConnected: true,
            onAction: (id, svc) => actions.add((id, svc)),
          ),
        ),
      ),
    );
    await tester.pump();

    // Quick tap does not unlock.
    await tester.tap(find.byKey(const Key('camera_bundle_hold_lock.front_door')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(actions, isEmpty);

    // Hold >800ms after long-press recognition unlocks.
    final center = tester.getCenter(find.byKey(const Key('camera_bundle_hold_lock.front_door')));
    final gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 550));
    expect(actions, isEmpty);
    await tester.pump(const Duration(milliseconds: 850));
    await gesture.up();
    await tester.pump();
    expect(actions, [('lock.front_door', 'unlock')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('3u CameraCard renders compact overlay strip when showOn3u is true', (tester) async {
    final actions = <(String, String)>[];
    const entities = {
      'camera.front_door': HaEntityState(entityId: 'camera.front_door', name: 'Front Cam', state: 'idle'),
      'light.porch': HaEntityState(entityId: 'light.porch', name: 'Porch Light', state: 'off'),
    };
    final slot = SlotConfig(
      entityId: 'camera.front_door',
      widgetType: 'ha_control',
      size: WidgetSize.large,
      title: 'Front Cam',
    );
    const bundle = CameraOverlayBundle(
      showOn3u: true,
      slots: [CameraOverlaySlot(entityId: 'light.porch', label: 'Porch')],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 154,
            height: 270,
            child: CameraCard(
              slot: slot,
              entity: entities['camera.front_door'],
              accentColor: const Color(0xFF38BDF8),
              hasCustomAccent: false,
              isUnlisted: false,
              haEntities: entities,
              haConnected: true,
              overlayBundle: bundle,
              onOverlayAction: (id, svc) => actions.add((id, svc)),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('camera_video_overlay_bar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('camera_bundle_slot_light.porch')));
    expect(actions, [('light.porch', 'turn_on')]);
    expect(tester.takeException(), isNull);
  });
}

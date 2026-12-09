import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/alarm_widget.dart';
import 'package:mixpad_flutter_gui/widgets/camera_widget.dart';
import 'package:mixpad_flutter_gui/widgets/cover_widget.dart';
import 'package:mixpad_flutter_gui/widgets/humidifier_widget.dart';
import 'package:mixpad_flutter_gui/widgets/lawn_mower_widget.dart';
import 'package:mixpad_flutter_gui/widgets/lock_widget.dart';
import 'package:mixpad_flutter_gui/widgets/status_icon_animator.dart';
import 'package:mixpad_flutter_gui/widgets/timer_widget.dart';
import 'package:mixpad_flutter_gui/widgets/vacuum_widget.dart';
import 'package:mixpad_flutter_gui/widgets/valve_widget.dart';
import 'package:mixpad_flutter_gui/widgets/water_heater_widget.dart';

void main() {
  test('domain motion helpers animate active/transitional states and rest on idle', () {
    expect(vacuumIconMotion('cleaning'), IconMotion.sway);
    expect(vacuumIconMotion('returning'), IconMotion.sway);
    expect(vacuumIconMotion('error'), IconMotion.alert);
    expect(vacuumIconMotion('docked'), isNull);

    expect(lawnMowerIconMotion('mowing'), IconMotion.sway);
    expect(lawnMowerIconMotion('returning'), IconMotion.sway);
    expect(lawnMowerIconMotion('error'), IconMotion.alert);
    expect(lawnMowerIconMotion('docked'), isNull);

    expect(coverIconMotion('opening'), IconMotion.rise);
    expect(coverIconMotion('closing'), IconMotion.fall);
    expect(coverIconMotion('open'), isNull);

    expect(valveIconMotion('opening'), IconMotion.rise);
    expect(valveIconMotion('closing'), IconMotion.fall);
    expect(valveIconMotion('closed'), isNull);

    expect(lockIconMotion('locking'), IconMotion.pulse);
    expect(lockIconMotion('unlocking'), IconMotion.pulse);
    expect(lockIconMotion('jammed'), IconMotion.alert);
    expect(lockIconMotion('locked'), isNull);

    expect(alarmIconMotion('arming'), IconMotion.pulse);
    expect(alarmIconMotion('pending'), IconMotion.pulse);
    expect(alarmIconMotion('triggered'), IconMotion.alert);
    expect(alarmIconMotion('armed_away'), isNull);

    expect(humidifierIconMotion('on', const {'action': 'humidifying'}), IconMotion.pulse);
    expect(humidifierIconMotion('on', const {'action': 'drying'}), IconMotion.pulse);
    expect(humidifierIconMotion('on', const {'action': 'idle'}), isNull);
    expect(humidifierIconMotion('off', const {}), isNull);

    expect(waterHeaterIconMotion('electric', const {}), IconMotion.pulse);
    expect(waterHeaterIconMotion('off', const {}), isNull);
    expect(waterHeaterIconMotion('eco', const {}), isNull);

    expect(timerIconMotion('active'), IconMotion.pulse);
    expect(timerIconMotion('paused'), isNull);
    expect(timerIconMotion('idle'), isNull);

    expect(cameraIconMotion(const HaEntityState(entityId: 'camera.a', state: 'recording')), IconMotion.pulse);
    expect(cameraIconMotion(const HaEntityState(entityId: 'camera.a', state: 'streaming')), IconMotion.pulse);
    expect(cameraIconMotion(const HaEntityState(entityId: 'camera.a', state: 'idle')), isNull);
  });

  testWidgets('StatusIconAnimator animates all motions and stops cleanly when null', (tester) async {
    Widget wrap(IconMotion? motion) => MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatusIconAnimator(
                motion: motion,
                child: const Icon(Icons.sync, size: 32),
              ),
            ),
          ),
        );

    for (final m in IconMotion.values) {
      await tester.pumpWidget(wrap(m));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull, reason: 'motion $m');
    }

    await tester.pumpWidget(wrap(null));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.sync), findsOneWidget);
  });
}

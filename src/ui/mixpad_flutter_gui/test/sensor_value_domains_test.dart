import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/moment_format.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/timestamp_format.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  final now = DateTime(2026, 11, 21, 12, 0); // a Saturday
  setUpAll(() => setUiLocale('en'));


  test('parsing: a timezone is converted to local time, none is taken as local, a time of day alone is not a moment', () {
    expect(parseStateTimestamp('2026-11-21 18:30:00'), DateTime(2026, 11, 21, 18, 30));
    expect(parseStateTimestamp('2026-11-21T18:30:00'), DateTime(2026, 11, 21, 18, 30));
    final utc = parseStateTimestamp('2026-11-21T18:30:00+00:00')!;
    expect(utc.isUtc, isFalse, reason: 'converted to the device\'s local time');
    expect(utc.toUtc(), DateTime.utc(2026, 11, 21, 18, 30));
    expect(parseStateTimestamp('2026-11-21T18:30:00Z')!.toUtc(), DateTime.utc(2026, 11, 21, 18, 30));
    expect(parseStateTimestamp('18:30:00'), isNull);
    expect(parseStateTimestamp(''), isNull);
    expect(parseStateTimestamp('nonsense'), isNull);
  });

  test('relative text: how long ago, how far ahead, and the day and time beyond a day', () {
    String past(Duration d) => relativeTimeText(now.subtract(d), now);
    String ahead(Duration d) => relativeTimeText(now.add(d), now);
    expect(past(const Duration(minutes: 5)), '5 minutes ago');
    expect(past(const Duration(hours: 3)), '3 hours ago');
    expect(ahead(const Duration(minutes: 20)), 'in 20 minutes');
    expect(past(const Duration(hours: 30)), 'Yesterday 06:00');
    expect(ahead(const Duration(hours: 30)), 'Tomorrow 18:00');
    expect(past(const Duration(days: 3)), 'Wed Nov 18, 2026 12:00');
  });

  test('absolute text: names for the near days, the weekday and the date for the others', () {
    expect(absoluteStateText('18:30:00', now), '18:30');
    expect(absoluteStateText('2026-11-21', now), t('todo.today'));
    expect(absoluteStateText('2026-11-22', now), 'Tomorrow');
    expect(absoluteStateText('2026-11-20', now), 'Yesterday');
    expect(absoluteStateText('2026-11-21 18:30:00', now), 'Today 18:30');
    expect(absoluteStateText('2026-11-25 18:30:00', now), 'Wed 18:30');
    expect(absoluteStateText('2020-01-01T12:00:00', now), 'Wed Jan 1, 2020 12:00');
    expect(absoluteStateText('not a date', now), 'not a date');
  });

  test('the parts: the weekday, the date and the time each apart', () {
    final tomorrow = absoluteStateParts('2026-11-22 07:00:00', now);
    expect((tomorrow.day, tomorrow.date, tomorrow.time), ('Tomorrow', '', '07:00'));
    final thisWeek = absoluteStateParts('2026-11-25 18:30:00', now);
    expect((thisWeek.day, thisWeek.dayShort, thisWeek.date, thisWeek.time), ('Wednesday', 'Wed', '', '18:30'));
    final old = absoluteStateParts('2020-01-01T12:00:00', now);
    expect((old.day, old.dayShort, old.date, old.time), ('Wednesday', 'Wed', 'Jan 1, 2020', '12:00'));
    final dateOnly = absoluteStateParts('2020-01-01', now);
    expect((dateOnly.day, dateOnly.date, dateOnly.time), ('Wednesday', 'Jan 1, 2020', ''));
    expect(absoluteStateParts('22:00:00', now), (day: '', dayShort: '', date: '', time: '22:00'));
    expect(relativeTimeParts(now.subtract(const Duration(minutes: 5)), now),
        (day: '5 minutes ago', dayShort: '5 minutes ago', date: '', time: ''));
  });

  test('the language: another one is written in its words, an unknown one is English', () {
    final t = DateTime(2026, 11, 25, 18, 30);
    setUiLocale('fr');
    expect(absoluteStateParts('2026-11-25 18:30:00', now).day, 'mercredi');
    expect(absoluteStateText('2026-11-22', now), 'Demain');
    expect(absoluteStateParts('2020-01-01', now).date, contains('janv'));
    expect(relativeTimeText(now.subtract(const Duration(minutes: 5)), now), contains('5 minutes'));
    expect(relativeTimeText(now.subtract(const Duration(minutes: 5)), now), isNot('5 minutes ago'));
    setUiLocale('de');
    expect(absoluteTimeText(t, now), startsWith('Mi'));
    setUiLocale('xx');
    expect(uiLanguageCode, 'en');
    expect(absoluteTimeText(t, now), 'Wed 18:30');
    setUiLocale('en');
  });

  String stamp(DateTime t) => t.toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+'), '');

  HaEntityState ent(String id, String state, [Map<String, dynamic> attrs = const {}, String unit = '']) {
    return HaEntityState(entityId: id, name: 'Thing', state: state, unit: unit, attributes: attrs);
  }

  Widget host(HaEntityState e, {WidgetSize size = WidgetSize.medium}) {
    final page = PageConfig(
      id: 'p_val',
      title: 'Values',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: e.entityId, widgetType: 'ha_sensor', size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, haEntities: {e.entityId: e}, haConnected: true),
          ),
        ),
      ),
    );
  }

  Future<void> show(WidgetTester tester, HaEntityState e, {WidgetSize size = WidgetSize.medium}) async {
    await tester.pumpWidget(host(e, size: size));
    await tester.pump();
    expect(tester.takeException(), isNull);
  }

  testWidgets('an event or a button that has never fired says Never, not Offline', (tester) async {
    for (final id in ['event.doorbell', 'button.push', 'input_button.go']) {
      await show(tester, ent(id, 'unknown'));
      expect(find.text(t('sensor.never')), findsOneWidget, reason: id);
      expect(find.text(t('state.offline')), findsNothing, reason: id);
    }
    // Unavailable is offline, for everything: Home Assistant cannot reach it.
    await show(tester, ent('event.doorbell', 'unavailable'));
    expect(find.text(t('state.offline')), findsOneWidget);
    expect(find.text(t('sensor.never')), findsNothing);
    await show(tester, ent('sensor.x', 'unavailable'));
    expect(find.text(t('state.offline')), findsOneWidget);
  });

  testWidgets('unknown is "no value", not offline; a timestamp sensor with no value says None', (tester) async {
    await show(tester, ent('sensor.x', 'unknown'));
    expect(find.text(t('state.no_value')), findsOneWidget);
    expect(find.text(t('state.offline')), findsNothing);
    expect(find.text('—'), findsOneWidget);

    // A backup that never ran: the sensor has the timestamp device class and the state unknown.
    final backup = HaEntityState(
      entityId: 'sensor.backup_last_successful_automatic_backup',
      name: 'Backup Last successful automatic backup',
      state: 'unknown',
      deviceClass: 'timestamp',
    );
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await show(tester, backup, size: size);
      expect(find.text(t('sensor.none')), findsOneWidget, reason: '$size');
      expect(find.text(t('state.offline')), findsNothing, reason: '$size');
    }
  });

  testWidgets('an event, a button and a timestamp sensor say how long ago, and an event shows its type', (tester) async {
    final fiveMinAgo = stamp(DateTime.now().subtract(const Duration(minutes: 5)));
    await show(tester, ent('event.doorbell', fiveMinAgo, {'event_type': 'single_click'}));
    expect(find.text('5 minutes ago'), findsOneWidget);
    expect(find.text('single click'), findsOneWidget, reason: 'the event type, under it');

    await show(tester, ent('button.push', stamp(DateTime.now().subtract(const Duration(hours: 3)))));
    expect(find.text('3 hours ago'), findsOneWidget);

    await show(tester, HaEntityState(entityId: 'sensor.last_boot', name: 'Last boot', state: fiveMinAgo, deviceClass: 'timestamp'));
    expect(find.text('5 minutes ago'), findsOneWidget);
    expect(find.textContaining('T'), findsNothing, reason: 'no raw ISO text');
  });

  testWidgets('datetime, date and time are read as a day and a time, in the system language', (tester) async {
    await show(tester, ent('datetime.alarm', '2020-01-01T12:00:00'), size: WidgetSize.small);
    expect(find.text('Wed Jan 1, 2020 12:00'), findsOneWidget);

    await show(tester, ent('date.d', '2020-01-01'), size: WidgetSize.small);
    expect(find.text('Wed Jan 1, 2020'), findsOneWidget);

    await show(tester, ent('time.night_start', '22:00:00'));
    expect(find.text('22:00'), findsOneWidget);

    setUiLocale('fr');
    await show(tester, ent('date.d', '2020-01-01'));
    expect(find.text('mercredi'), findsOneWidget, reason: 'the weekday in French');
    setUiLocale('en');
  });

  testWidgets('2u and 3u put the weekday, the date and the time on their own lines; 1u keeps one line', (tester) async {
    final alarm = ent('datetime.alarm', '2020-01-01T12:00:00');
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      await show(tester, alarm, size: size);
      expect(find.text('Wednesday'), findsOneWidget, reason: 'the weekday is not abbreviated at $size');
      expect(find.text('Jan 1, 2020'), findsOneWidget, reason: '$size');
      expect(find.text('12:00'), findsOneWidget, reason: '$size');
      expect(find.text('Wed Jan 1, 2020 12:00'), findsNothing, reason: 'not on one line at $size');
      final ys = [for (var i = 0; i < 3; i++) tester.getCenter(find.byKey(Key('sensor_value_line_$i'))).dy];
      expect(ys[0], lessThan(ys[1]), reason: 'weekday above date at $size');
      expect(ys[1], lessThan(ys[2]), reason: 'date above time at $size');
      final heights = [for (var i = 0; i < 3; i++) tester.getSize(find.byKey(Key('sensor_value_line_$i'))).height];
      expect(heights[2], greaterThan(heights[0]), reason: 'the time is the larger figure at $size');
      // The lines scale to fit and never scroll: each sits in a FittedBox, none in a marquee.
      for (var i = 0; i < 3; i++) {
        final line = find.byKey(Key('sensor_value_line_$i'));
        expect(find.ancestor(of: line, matching: find.byType(FittedBox)), findsOneWidget, reason: 'line $i at $size');
        expect(find.ancestor(of: line, matching: find.byType(MarqueeText)), findsNothing, reason: 'line $i at $size');
      }
    }
    await show(tester, alarm, size: WidgetSize.small);
    expect(find.byKey(const Key('sensor_value_line_0')), findsNothing);
    expect(find.text('Wed Jan 1, 2020 12:00'), findsOneWidget, reason: 'the one-line form keeps the short weekday');

    // A time alone, or a phrase like "5 minutes ago", has nothing to split.
    await show(tester, ent('time.t', '22:00:00'));
    expect(find.byKey(const Key('sensor_value_line_0')), findsNothing);
    expect(find.text('22:00'), findsOneWidget);
    await show(tester, ent('button.push', stamp(DateTime.now().subtract(const Duration(minutes: 5)))));
    expect(find.byKey(const Key('sensor_value_line_0')), findsNothing);
    expect(find.text('5 minutes ago'), findsOneWidget);
  });

  testWidgets('a text in password mode is hidden until a long press, which shows it for 10 s, counting down', (tester) async {
    final secret = ent('text.password', 'abc', {'mode': 'password', 'min': 0, 'max': 255});
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await show(tester, secret, size: size);
      expect(find.text('abc'), findsNothing, reason: 'the secret stays off the screen at $size');
      expect(find.text('••••••'), findsOneWidget, reason: '$size');
      expect(find.text(t('sensor.hold_to_reveal')), findsOneWidget, reason: '$size');
    }

    await show(tester, secret);
    await tester.longPress(find.byKey(const Key('sensor_secret_card')));
    await tester.pump();
    expect(find.text('abc'), findsOneWidget, reason: 'revealed');
    expect(find.text('••••••'), findsNothing);
    expect(find.text('Hides in 10s'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Hides in 7s'), findsOneWidget, reason: 'the seconds left count down');
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('Hides in 1s'), findsOneWidget);
    expect(find.text('abc'), findsOneWidget, reason: 'still showing after 9 s');
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('abc'), findsNothing, reason: 'hidden again after 10 s');
    expect(find.text('••••••'), findsOneWidget);
    expect(find.text(t('sensor.hold_to_reveal')), findsOneWidget);

    // A second long press starts the ten seconds again.
    await tester.longPress(find.byKey(const Key('sensor_secret_card')));
    await tester.pump(const Duration(seconds: 6));
    await tester.longPress(find.byKey(const Key('sensor_secret_card')));
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('abc'), findsOneWidget, reason: '12 s after the first press, 6 s after the second');
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('abc'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a longer secret stays up longer: a second more per 8 characters, up to 30', (tester) async {
    await show(tester, ent('text.password', 'x' * 40, {'mode': 'password'}));
    await tester.longPress(find.byKey(const Key('sensor_secret_card')));
    await tester.pump();
    expect(find.text('Hides in 15s'), findsOneWidget);
    await show(tester, ent('text.password', 'x' * 400, {'mode': 'password'}));
    await tester.longPress(find.byKey(const Key('sensor_secret_card')));
    await tester.pump();
    expect(find.text('Hides in 30s'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    expect(find.text(t('sensor.hold_to_reveal')), findsOneWidget);
  });

  testWidgets('ordinary text is shown as it is, without a length range or a reveal', (tester) async {
    await show(tester, ent('text.note', 'Hello world', {'mode': 'text', 'min': 0, 'max': 255}));
    expect(find.text('Hello world'), findsOneWidget);
    expect(find.textContaining('Min 0'), findsNothing, reason: 'a text\'s min and max are length limits');
    expect(find.textContaining('Range'), findsNothing);
    expect(find.text(t('sensor.hold_to_reveal')), findsNothing);
    expect(find.byKey(const Key('sensor_secret_card')), findsNothing);
  });

  testWidgets('a number shows its value and unit, and its range as a range', (tester) async {
    await show(tester, ent('number.fade', '2500.0', {'min': 0, 'max': 5000, 'step': 50, 'mode': 'box'}, 'ms'));
    expect(find.textContaining('2500'), findsWidgets);
    expect(find.text('Range 0–5000'), findsOneWidget);
    expect(find.textContaining('Min'), findsNothing);

    await show(tester, ent('input_number.pos', '40.0', {'min': 0.0, 'max': 100.0, 'step': 5.0}, '%'));
    expect(find.text('Range 0–100'), findsOneWidget);

    await show(tester, ent('number.pwm', '0.42', {'min': 0.0, 'max': 1.0, 'step': 0.01}));
    expect(find.text('Range 0–1'), findsOneWidget);
  });

  testWidgets('a select shows its option, and an input_boolean reads On or Off', (tester) async {
    await show(tester, ent('select.speed', 'ridiculous_speed', {'options': ['a', 'b']}));
    expect(find.text('ridiculous_speed'), findsOneWidget);

    await show(tester, ent('input_boolean.heater', 'on'));
    expect(find.text('On'), findsOneWidget);
    await show(tester, ent('input_boolean.heater', 'off'));
    expect(find.text('Off'), findsOneWidget);
    expect(find.text('off'), findsNothing);
  });

  testWidgets('a switch widget shows a larger icon across sizes and puts it on the second line on 1u', (tester) async {
    final sw = ent('switch.lights', 'on');
    await show(tester, sw, size: WidgetSize.small);
    final smallIcon = tester.widget<LightIcon>(find.byType(LightIcon));
    expect(smallIcon.size, 36);
    final smallIconCenterY = tester.getCenter(find.byType(LightIcon)).dy;
    final smallValueCenterY = tester.getCenter(find.text('On')).dy;
    final smallTitleCenterY = tester.getCenter(find.text('Thing')).dy;
    expect(smallIconCenterY, greaterThan(smallTitleCenterY));
    expect((smallIconCenterY - smallValueCenterY).abs(), lessThan(4));

    await show(tester, sw, size: WidgetSize.medium);
    expect(tester.widget<LightIcon>(find.byType(LightIcon)).size, 72);

    await show(tester, sw, size: WidgetSize.large);
    expect(tester.widget<LightIcon>(find.byType(LightIcon)).size, 104);
  });

  testWidgets('the cards still fit at 1u, 2u and 3u with these values', (tester) async {
    final entities = [
      ent('event.doorbell', stamp(DateTime.now().subtract(const Duration(minutes: 5))), {'event_type': 'single_click'}),
      ent('datetime.alarm', '2026-11-22T07:00:00'),
      ent('number.fade', '2500.0', {'min': 0, 'max': 5000}, 'ms'),
      ent('text.password', 'secret', {'mode': 'password'}),
    ];
    for (final e in entities) {
      for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
        await show(tester, e, size: size);
      }
    }
  });

  testWidgets('an update says whether one is waiting, with the versions and while it installs how far', (tester) async {
    const waiting = {
      'installed_version': '1.93.3',
      'latest_version': '1.94.2',
      'title': 'Philips Lamps Firmware',
      'in_progress': false,
    };
    await show(tester, ent('update.bulb', 'on', waiting), size: WidgetSize.small);
    expect(find.text(haWord('update', 'on')), findsOneWidget);
    expect(find.text('On'), findsNothing);
    await show(tester, ent('update.bulb', 'on', waiting));
    expect(find.text(haWord('update', 'on')), findsOneWidget);
    expect(find.text('1.93.3 → 1.94.2'), findsOneWidget);
    await show(tester, ent('update.bulb', 'on', waiting), size: WidgetSize.large);
    expect(find.text('1.93.3 → 1.94.2'), findsOneWidget);
    expect(find.text('Philips Lamps Firmware'), findsOneWidget);

    const current = {'installed_version': '1.0.0', 'latest_version': '1.0.0', 'in_progress': false};
    await show(tester, ent('update.app', 'off', current));
    expect(find.text(haWord('update', 'off')), findsOneWidget);
    expect(find.text('Version 1.0.0'), findsOneWidget);
    expect(find.text('Off'), findsNothing);

    await show(tester, ent('update.bulb', 'on', {...waiting, 'in_progress': true, 'update_percentage': 42}));
    expect(find.text('Installing 42%'), findsOneWidget);
    await show(tester, ent('update.bulb', 'on', {...waiting, 'in_progress': true}));
    expect(find.text(t('sensor.installing')), findsOneWidget);

    await show(tester, ent('update.bulb', 'unavailable'));
    expect(find.text(t('state.offline')), findsOneWidget);
    await show(tester, ent('update.bulb', 'unknown'));
    expect(find.text(t('state.no_value')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a siren says whether it is sounding', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await show(tester, ent('siren.siren', 'on', const {'available_tones': 'fire'}), size: size);
      expect(find.text('Sounding'), findsOneWidget, reason: '$size');
      expect(find.text('On'), findsNothing, reason: '$size');
      await show(tester, ent('siren.siren', 'off'), size: size);
      expect(find.text('Silent'), findsOneWidget, reason: '$size');
      expect(find.text('Off'), findsNothing, reason: '$size');
    }
    await show(tester, ent('siren.siren', 'unavailable'));
    expect(find.text(t('state.offline')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a geo location shows its distance, then what kind of event it is and where it came from', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await show(tester, ent('geo_location.waterspout', '14.3', const {'source': 'demo'}, 'km'), size: size);
      expect(find.textContaining('14.3', findRichText: true), findsWidgets, reason: '$size');
      expect(find.textContaining('km', findRichText: true), findsWidgets, reason: '$size');
    }
    // A real feed adds more. How serious it is is the chip, so the 1u card shows it too; under it the 2u and 3u cards show
    // the same lines: what kind of event it is, its status, its magnitude. The feed's name is never shown.
    final fire = ent(
      'geo_location.fire',
      '7.9',
      const {
        'source': 'nsw_rural_fire_service_feed',
        'category': 'Bush fire',
        'status': 'Out of control',
        'magnitude': 2,
        'alert_level': 'Emergency Warning',
      },
      'km',
    );
    await show(tester, fire, size: WidgetSize.small);
    expect(find.text('Level: Emergency Warning'), findsOneWidget);
    expect(find.text('Bush fire'), findsNothing);
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      await show(tester, fire, size: size);
      expect(find.text('Level: Emergency Warning'), findsOneWidget, reason: '$size');
      expect(find.text('Bush fire'), findsOneWidget, reason: '$size');
      expect(find.text('Out of control'), findsOneWidget, reason: '$size');
      expect(find.text('Magnitude 2'), findsOneWidget, reason: '$size');
      expect(find.text('nsw rural fire service feed'), findsNothing, reason: '$size');
    }
    // No level: no chip; a category that only repeats the entity's name is not printed twice.
    await show(
      tester,
      HaEntityState(
        entityId: 'geo_location.dust_storm',
        name: 'Dust storm',
        state: '18.2',
        unit: 'km',
        attributes: const {'source': 'dev', 'category': 'Dust storm'},
      ),
      size: WidgetSize.medium,
    );
    expect(find.text('Dust storm'), findsOneWidget, reason: 'the name only');
    expect(find.text('dev'), findsNothing);
    expect(find.textContaining('Level'), findsNothing);
    await show(tester, ent('geo_location.waterspout', 'unavailable'));
    expect(find.text(t('state.offline')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a remote names the running activity, or is just on or off', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await show(tester, ent('remote.hub', 'on', const {'current_activity': 'Watch TV'}), size: size);
      expect(find.text('Watch TV'), findsOneWidget, reason: '$size');
      // Harmony's "off" activity: the hub is on but nothing is running.
      await show(tester, ent('remote.hub', 'on', const {'current_activity': 'PowerOff'}), size: size);
      expect(find.text('Off'), findsOneWidget, reason: '$size');
      expect(find.text('PowerOff'), findsNothing, reason: '$size');
      // No activities at all (a blaster, the demo remote).
      await show(tester, ent('remote.blaster', 'on'), size: size);
      expect(find.text('On'), findsOneWidget, reason: '$size');
      await show(tester, ent('remote.blaster', 'off'), size: size);
      expect(find.text('Off'), findsOneWidget, reason: '$size');
    }
    await show(tester, ent('remote.hub', 'unavailable'));
    expect(find.text(t('state.offline')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

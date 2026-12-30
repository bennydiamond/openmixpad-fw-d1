import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/person_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  HaEntityState makePerson({String state = 'home', String entityId = 'person.alice', String? picturePath, Map<String, dynamic>? extra}) {
    return HaEntityState(
      entityId: entityId,
      name: 'Alice',
      state: state,
      attributes: {
        'source': 'device_tracker.alice_phone',
        'source_name': 'Alice iPhone with a rather long friendly name',
        'gps_accuracy': 12,
        ...?extra,
      },
      lastChanged: DateTime.now().subtract(const Duration(hours: 3)).toUtc().toIso8601String(),
      picturePath: picturePath,
    );
  }

  Widget host(WidgetSize size, HaEntityState ent, {String widgetType = 'person'}) {
    final page = PageConfig(
      id: 'p_person',
      title: size == WidgetSize.large ? '' : 'People',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: widgetType, size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, haEntities: {ent.entityId: ent}, haConnected: true),
          ),
        ),
      ),
    );
  }

  testWidgets('PersonCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(host(size, makePerson()));
      await tester.pump();
      expect(find.byKey(const Key('person_card')), findsOneWidget);
      expect(find.text(haWord('person', 'home')), findsOneWidget);
      if (size != WidgetSize.small) {
        expect(find.text('For 3 h'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a device_tracker entity uses the same card, and a zone name is shown as sent', (tester) async {
    await tester.pumpWidget(
      host(WidgetSize.medium, makePerson(state: 'Work', entityId: 'device_tracker.alice_phone'), widgetType: 'ha_sensor'),
    );
    await tester.pump();
    expect(find.byKey(const Key('person_card')), findsOneWidget);
    expect(find.text('Work'), findsOneWidget);
  });

  testWidgets('tapping PersonCard opens a popup with since, source and accuracy', (tester) async {
    await tester.pumpWidget(host(WidgetSize.medium, makePerson()));
    await tester.pump();
    await tester.tap(find.byKey(const Key('person_card')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('person_details_popup')), findsOneWidget);
    expect(find.text('3 h ago'), findsOneWidget);
    expect(find.byKey(const Key('person_popup_source')), findsOneWidget);
    expect(find.textContaining('Alice iPhone'), findsOneWidget);
    expect(find.text('device_tracker.alice_phone'), findsNothing);
    expect(find.text('12 m'), findsOneWidget);

    await tester.tap(find.byKey(const Key('person_popup_close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('person_details_popup')), findsNothing);
  });

  test('HaEntityState takes the picture path only from the device\'s own directory', () {
    HaEntityState parse(Object? path) => HaEntityState.fromJson({
          'entity_id': 'person.alice',
          'attributes': {if (path != null) 'picture_file': path},
        });
    expect(parse('/tmp/mixpad_pictures/person.alice-0123abcd.jpg').picturePath,
        '/tmp/mixpad_pictures/person.alice-0123abcd.jpg');
    expect(parse('/etc/passwd').picturePath, isNull);
    expect(parse('/tmp/mixpad_pictures/../../etc/passwd').picturePath, isNull);
    expect(parse('/tmp/other/x.jpg').picturePath, isNull);
    expect(parse(42).picturePath, isNull);
    expect(parse(null).picturePath, isNull);
  });

  testWidgets('with a picture the avatar fills the card at 2u and 3u, and stays small at 1u, without overflow', (tester) async {
    // A 1x1 PNG file: the layout does not depend on what the picture shows.
    final dir = Directory.systemTemp.createTempSync('person_pic_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/alice.png')
      ..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      ));
    final sizes = <WidgetSize, double>{};
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(host(size, makePerson(picturePath: file.path)));
      await tester.pump();
      expect(find.byKey(const Key('person_avatar')), findsOneWidget);
      expect(tester.takeException(), isNull);
      sizes[size] = tester.getSize(find.byKey(const Key('person_avatar'))).width;
    }
    // 1u gives the picture what the two lines of text leave; 2u and 3u grow with the card.
    expect(sizes[WidgetSize.small]!, inInclusiveRange(28, 46));
    expect(sizes[WidgetSize.medium]!, greaterThan(sizes[WidgetSize.small]!));
    expect(sizes[WidgetSize.large]!, greaterThan(sizes[WidgetSize.medium]!));
    expect(sizes[WidgetSize.large]!, greaterThan(100));
  });

  testWidgets('PersonCard shows the avatar when there is a picture and the icon when there is not', (tester) async {
    await tester.pumpWidget(host(WidgetSize.medium, makePerson()));
    await tester.pump();
    expect(find.byKey(const Key('person_avatar')), findsNothing);
    expect(find.byIcon(Icons.person), findsOneWidget);
  });

  testWidgets('battery is on the 2u card and in the popup when the entity has it, and nowhere when it has not', (tester) async {
    await tester.pumpWidget(host(WidgetSize.small, makePerson(extra: {'battery_level': 42})));
    await tester.pump();
    expect(find.byKey(const Key('person_card_battery')), findsNothing); // 1u has no room for it
    await tester.tap(find.byKey(const Key('person_card')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('person_popup_battery')), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);
    await tester.tap(find.byKey(const Key('person_popup_close')));
    await tester.pumpAndSettle();

    await tester.pumpWidget(host(WidgetSize.medium, makePerson(extra: {'battery_level': 9})));
    await tester.pump();
    expect(find.text('Battery 9%'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(host(WidgetSize.large, makePerson()));
    await tester.pump();
    expect(find.byKey(const Key('person_card_battery')), findsNothing);
    await tester.tap(find.byKey(const Key('person_card')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('person_popup_battery')), findsNothing);
  });

  test('personBatteryPercent reads and clamps battery_level', () {
    expect(personBatteryPercent({'battery_level': 87}), 87);
    expect(personBatteryPercent({'battery_level': '45.6'}), 46);
    expect(personBatteryPercent({'battery_level': 140}), 100);
    expect(personBatteryPercent({}), isNull);
    expect(personBatteryPercent({'battery_level': 'n/a'}), isNull);
  });

  test('person helpers map states, colors and elapsed time', () {
    expect(personStatusLabel('home'), haWord('person', 'home'));
    expect(personStatusLabel('not_home'), haWord('person', 'not_home'));
    expect(personStatusLabel('Work'), 'Work');
    expect(personStatusLabel('unavailable'), t('state.unknown'));
    expect(personStatusColor('home'), const Color(0xFF34D399));
    expect(personStatusColor('not_home'), const Color(0xFF94A3B8));
    expect(personStatusColor('Work'), const Color(0xFF38BDF8));
    expect(personStatusColor('unknown'), const Color(0xFF64748B));
    final now = DateTime.utc(2026, 11, 21, 12);
    expect(personSinceLabel('2026-11-21T11:59:40Z', now), 'now');
    expect(personSinceLabel('2026-11-21T11:48:00Z', now), '12 min');
    expect(personSinceLabel('2026-11-21T09:00:00Z', now), '3 h');
    expect(personSinceLabel('2026-11-19T12:00:00Z', now), '2 d');
    expect(personSinceLabel('', now), '');
  });
}

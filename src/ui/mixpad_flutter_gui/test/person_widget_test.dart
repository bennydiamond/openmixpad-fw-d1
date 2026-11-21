import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/person_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  HaEntityState makePerson({String state = 'home', String entityId = 'person.alice'}) {
    return HaEntityState(
      entityId: entityId,
      name: 'Alice',
      state: state,
      attributes: const {
        'source': 'device_tracker.alice_phone',
        'source_name': 'Alice iPhone with a rather long friendly name',
        'gps_accuracy': 12,
      },
      lastChanged: DateTime.now().subtract(const Duration(hours: 3)).toUtc().toIso8601String(),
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
      expect(find.text('Home'), findsOneWidget);
      if (size != WidgetSize.small) {
        expect(find.text('For 3 h'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a device_tracker entity uses the same card, and a zone name is shown as sent', (tester) async {
    await tester.pumpWidget(
      host(WidgetSize.medium, makePerson(state: 'Work', entityId: 'device_tracker.alice_phone'), widgetType: 'sensor'),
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

  test('person helpers map states, colors and elapsed time', () {
    expect(personStatusLabel('home'), 'Home');
    expect(personStatusLabel('not_home'), 'Away');
    expect(personStatusLabel('Work'), 'Work');
    expect(personStatusLabel('unavailable'), 'Unknown');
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

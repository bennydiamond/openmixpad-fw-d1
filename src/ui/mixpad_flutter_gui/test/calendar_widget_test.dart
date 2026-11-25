import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/calendar_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  final now = DateTime(2026, 11, 21, 12, 0); // a Saturday

  String stamp(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')} '
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Map<String, dynamic> ev(String summary, DateTime start, DateTime end, {String? location, String? description}) => {
        'summary': summary,
        'start': stamp(start),
        'end': stamp(end),
        'all_day': false,
        if (location != null) 'location': location,
        if (description != null) 'description': description,
      };

  // In time order, as the integration sends them: two past events, today's all-day event (still on), a timed event
  // that ended this morning, the one running now, and two to come.
  final events = <Map<String, dynamic>>[
    ev('Old meeting', DateTime(2026, 11, 18, 9), DateTime(2026, 11, 18, 10)),
    ev('Yesterday lunch', DateTime(2026, 11, 20, 12), DateTime(2026, 11, 20, 13), location: 'Cafe'),
    {'summary': 'Bin day', 'start': '2026-11-21', 'end': '2026-11-22', 'all_day': true},
    ev('Dentist', DateTime(2026, 11, 21, 8), DateTime(2026, 11, 21, 9)),
    ev('Stand-up', DateTime(2026, 11, 21, 11, 30), DateTime(2026, 11, 21, 12, 30),
        location: 'Zoom', description: 'Daily sync with the team'),
    ev('Holiday', DateTime(2026, 11, 25, 9), DateTime(2026, 11, 25, 10)),
  ];

  HaEntityState makeCalendar({List<Map<String, dynamic>>? list, Map<String, dynamic> own = const {}}) {
    return HaEntityState(
      entityId: 'calendar.work',
      name: 'Work',
      state: 'on',
      attributes: {
        if (list != null) 'events': list,
        ...own,
      },
    );
  }

  Widget popupHost(HaEntityState ent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: CalendarDetailsPopup(title: 'Work', entity: ent, clock: () => now),
          ),
        ),
      );

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  test('times and statuses', () {
    expect(parseCalendarTime('2026-11-21')!.allDay, isTrue);
    expect(parseCalendarTime('2026-11-21 19:30')!.time, DateTime(2026, 11, 21, 19, 30));
    expect(parseCalendarTime('2026-11-21T19:30:00')!.allDay, isFalse);
    expect(parseCalendarTime('nonsense'), isNull);
    expect(parseCalendarTime(null), isNull);

    final running = CalendarEvent(summary: 'x', start: DateTime(2026, 11, 21, 11), end: DateTime(2026, 11, 21, 13));
    expect(running.statusAt(now), CalendarEventStatus.ongoing);
    expect(CalendarEvent(summary: 'x', start: DateTime(2026, 11, 21, 13)).statusAt(now), CalendarEventStatus.upcoming);
    expect(CalendarEvent(summary: 'x', start: DateTime(2026, 11, 21, 9), end: DateTime(2026, 11, 21, 10)).statusAt(now),
        CalendarEventStatus.past);
    // An event that ends exactly now is over; an all-day event without an end lasts its day.
    expect(CalendarEvent(summary: 'x', start: DateTime(2026, 11, 21, 11), end: now).statusAt(now),
        CalendarEventStatus.past);
    expect(CalendarEvent(summary: 'x', start: DateTime(2026, 11, 21), allDay: true).statusAt(now),
        CalendarEventStatus.ongoing);
  });

  test('labels', () {
    CalendarEvent at(DateTime s, [DateTime? e, bool allDay = false]) => CalendarEvent(summary: 'x', start: s, end: e, allDay: allDay);
    expect(calendarWhenLabel(at(DateTime(2026, 11, 21, 11), DateTime(2026, 11, 21, 12, 30)), now), 'Now · until 12:30');
    expect(calendarWhenLabel(at(DateTime(2026, 11, 21, 19, 30), DateTime(2026, 11, 21, 20)), now), 'Today 19:30');
    expect(calendarWhenLabel(at(DateTime(2026, 11, 22, 9), DateTime(2026, 11, 22, 10)), now), 'Tomorrow 09:00');
    expect(calendarWhenLabel(at(DateTime(2026, 11, 25, 9), DateTime(2026, 11, 25, 10)), now), 'Wed 09:00');
    expect(calendarWhenLabel(at(DateTime(2026, 12, 3, 9), DateTime(2026, 12, 3, 10)), now), 'Thu Dec 3, 2026 09:00');
    expect(calendarWhenLabel(at(DateTime(2026, 11, 20, 9), DateTime(2026, 11, 20, 10)), now), 'Yesterday 09:00');
    expect(calendarWhenLabel(at(DateTime(2026, 11, 22), DateTime(2026, 11, 23), true), now), 'Tomorrow');
    expect(calendarWhenLabel(at(DateTime(2026, 11, 21), DateTime(2026, 11, 22), true), now), t('calendar.all_day_today'));

    expect(calendarRangeLabel(at(DateTime(2026, 11, 21, 19, 2), DateTime(2026, 11, 21, 20, 2))), 'Sat Nov 21, 2026 · 19:02 – 20:02');
    expect(calendarRangeLabel(at(DateTime(2026, 11, 21), DateTime(2026, 11, 22), true)), 'Sat Nov 21, 2026 · All day');
    expect(calendarRangeLabel(at(DateTime(2026, 11, 21), DateTime(2026, 11, 24), true)), 'Sat Nov 21, 2026 – Mon Nov 23, 2026');

    expect(calendarEndedAgo(at(DateTime(2026, 11, 21, 8), DateTime(2026, 11, 21, 9)), now), 'Ended 3 h ago');
    expect(calendarEndedAgo(at(DateTime(2026, 11, 20, 8), DateTime(2026, 11, 20, 9)), now), t('calendar.ended_yesterday'));
    expect(calendarEndedAgo(at(DateTime(2026, 11, 16, 8), DateTime(2026, 11, 16, 9)), now), 'Ended 5 d ago');
  });

  test('events: the fetched list, else the entity\'s own event; and which page to open', () {
    final list = calendarEvents(makeCalendar(list: events).attributes);
    expect(list.length, 6);
    expect(list.first.summary, 'Old meeting');

    final ownOnly = calendarEvents({
      'message': 'Solo',
      'start_time': '2026-11-21 19:02:25',
      'end_time': '2026-11-21 20:02:25',
      'location': 'Here',
    });
    expect(ownOnly.single.summary, 'Solo');
    expect(ownOnly.single.start, DateTime(2026, 11, 21, 19, 2));
    expect(calendarEvents({}), isEmpty);
    expect(calendarOwnEvent({}), isNull);

    // The featured event: the timed one happening now, even though the all-day event of today started earlier...
    expect(calendarFeaturedIndex(list, now), 4);
    expect(calendarInitialIndex(list, now), 4);
    // ...else the all-day one that covers today...
    final noTimed = list.where((e) => e.summary != 'Stand-up').toList();
    expect(noTimed[calendarFeaturedIndex(noTimed, now)!].summary, 'Bin day');
    // The all-day event keeps being featured until its day is over, even in the evening with nothing else on...
    expect(list[calendarFeaturedIndex(list, DateTime(2026, 11, 21, 18))!].summary, 'Bin day');
    // ...then the next one to come, never one that is over.
    expect(list[calendarFeaturedIndex(list, DateTime(2026, 11, 22, 0, 30))!].summary, 'Holiday');
    // When everything is over there is nothing to feature, and the popup opens on the most recent event.
    final past = list.sublist(0, 2);
    expect(calendarFeaturedIndex(past, now), isNull);
    expect(calendarInitialIndex(past, now), 1);
    expect(calendarInitialIndex(const [], now), 0);

    // The card: the featured event of the list, else the entity's own.
    expect(calendarCardEvent(makeCalendar(list: events).attributes, now)!.summary, 'Stand-up');
    final onlyOwn = {'message': 'Far away', 'start_time': '2027-02-01 10:00:00', 'end_time': '2027-02-01 11:00:00'};
    expect(calendarCardEvent({'events': events.sublist(0, 2), ...onlyOwn}, now)!.summary, 'Far away');
    expect(calendarCardEvent({}, now), isNull);
  });

  testWidgets('the card shows the current or next event at 1u, 2u and 3u without overflow', (tester) async {
    final soon = DateTime.now().add(const Duration(days: 2));
    final own = {
      'message': 'Dentist',
      'start_time': '${stamp(soon)}:00',
      'end_time': '${stamp(soon.add(const Duration(hours: 1)))}:00',
      'location': 'Main Street Clinic',
      'all_day': false,
    };
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_cal',
        title: size == WidgetSize.large ? '' : 'Agenda',
        layout: SlotLayout.widgets,
        slots: [SlotConfig(entityId: 'calendar.work', widgetType: 'calendar', size: size)],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 170,
                height: 320,
                child: TileSlotPage(
                    pageConfig: page, haEntities: {'calendar.work': makeCalendar(own: own)}, haConnected: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('calendar_card')), findsOneWidget);
      expect(find.text('Dentist'), findsOneWidget);
      if (size != WidgetSize.small) {
        expect(find.byKey(const Key('calendar_card_location')), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });

  test('the next event is the first one still to come after the featured one', () {
    final list = calendarEvents(makeCalendar(list: events).attributes);
    // Stand-up is happening now; the next one to come is Holiday (Dentist and Bin day are before it).
    expect(calendarNextEvent(makeCalendar(list: events).attributes, now)!.summary, 'Holiday');
    // With the meeting over and only the all-day event on, the next is still Holiday.
    final after = DateTime(2026, 11, 21, 18);
    expect(calendarNextEvent({'events': events}, after)!.summary, 'Holiday');
    // Nothing after the last one, nothing when everything is over, nothing when only the entity's own event is known.
    expect(calendarNextEvent({'events': events.sublist(0, 5)}, now), isNull);
    expect(calendarNextEvent({'events': events.sublist(0, 2)}, now), isNull);
    expect(calendarNextEvent({'message': 'Solo', 'start_time': '2026-11-21 19:00:00'}, now), isNull);
    expect(list.length, 6);
  });

  test('the card plan drops the location first, then the name, then shrinks the icon; the next line stays', () {
    CalendarCardPlan plan(double h, {int title = 10, int when = 12, bool large = false}) => planCalendarCard(h,
        large: large, titleChars: title, whenChars: when, hasLocation: true, hasName: true, hasNext: true);

    var p = plan(167); // about what a 2u card has inside, with a short title
    expect((p.location, p.name, p.icon), (true, true, 40.0));
    p = plan(167, title: 30, when: 26); // a two-line title and a two-line "when": no room for location and name
    expect((p.location, p.name, p.icon), (false, false, 40.0));
    p = plan(185, title: 30, when: 26); // a little more room: the name comes back before the location does
    expect((p.location, p.name, p.icon), (false, true, 40.0));
    p = plan(140, title: 30, when: 26); // not enough for the big icon either
    expect((p.location, p.name, p.icon), (false, false, 28.0));
    p = plan(270, large: true, title: 30, when: 26); // 3u has room for everything
    expect((p.location, p.name, p.icon), (true, true, 56.0));
  });

  testWidgets('2u and 3u cards show the next event at the bottom; 1u does not', (tester) async {
    final t0 = DateTime.now();
    final events = [
      ev('Right now', t0.subtract(const Duration(minutes: 20)), t0.add(const Duration(minutes: 40)), location: 'Room 1'),
      ev('Dentist', t0.add(const Duration(days: 2)), t0.add(const Duration(days: 2, hours: 1))),
    ];
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_cal',
        title: size == WidgetSize.large ? '' : 'Agenda',
        layout: SlotLayout.widgets,
        slots: [SlotConfig(entityId: 'calendar.work', widgetType: 'calendar', size: size)],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 170,
                height: 320,
                child: TileSlotPage(
                    pageConfig: page, haEntities: {'calendar.work': makeCalendar(list: events)}, haConnected: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Right now'), findsOneWidget);
      if (size == WidgetSize.small) {
        expect(find.byKey(const Key('calendar_card_next')), findsNothing);
      } else {
        expect(find.byKey(const Key('calendar_card_next')), findsOneWidget);
        expect(find.textContaining('Next: Dentist'), findsOneWidget);
      }
      expect(tester.takeException(), isNull, reason: '$size');
    }

    // A long title, a long location and a next event on a 2u card still fit, without overflow.
    final long = [
      ev('A very long event title that needs two whole lines to be read', t0.subtract(const Duration(minutes: 5)),
          t0.add(const Duration(days: 1, hours: 3)), location: 'Meeting room 2, third floor, north wing'),
      ev('Dentist', t0.add(const Duration(days: 3)), t0.add(const Duration(days: 3, hours: 1))),
    ];
    final page = PageConfig(
      id: 'p_cal',
      title: 'Agenda',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: 'calendar.work', widgetType: 'calendar', size: WidgetSize.medium)],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: TileSlotPage(
                  pageConfig: page, haEntities: {'calendar.work': makeCalendar(list: long)}, haConnected: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('calendar_card_next')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with no event the card says so and a tap does nothing', (tester) async {
    final page = PageConfig(
      id: 'p_cal',
      title: 'Agenda',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: 'calendar.work', widgetType: 'calendar', size: WidgetSize.small)],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: TileSlotPage(pageConfig: page, haEntities: {'calendar.work': makeCalendar()}, haConnected: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(t('calendar.no_upcoming')), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendar_card')));
    await settle(tester);
    expect(find.byKey(const Key('calendar_details_popup')), findsNothing);
  });

  testWidgets('the popup opens on the running event; swipe right goes to past events, marked as past', (tester) async {
    await tester.pumpWidget(popupHost(makeCalendar(list: events)));
    await settle(tester);

    // Opens on "Stand-up", the fifth of six: the timed event running now, not the all-day one that started earlier.
    expect(find.text('5 / 6'), findsOneWidget);
    expect(find.text('Stand-up'), findsOneWidget);
    expect(find.text('Now'), findsOneWidget);
    expect(find.byKey(const Key('calendar_event_page_ongoing')), findsOneWidget);
    expect(find.text('Zoom'), findsOneWidget);
    expect(find.text('Daily sync with the team'), findsOneWidget);

    await tester.fling(find.byKey(const Key('calendar_popup_pages')), const Offset(100, 0), 1500);
    await settle(tester);
    expect(tester.widget<Text>(find.textContaining(' / 6')).data, '4 / 6');
    expect(find.text('Dentist'), findsOneWidget); // ended at 09:00 this morning: dimmed, to the left of the running one
    expect(find.text(t('calendar.ended')), findsOneWidget);
    expect(find.byKey(const Key('calendar_event_page_past')), findsOneWidget);
    expect(find.byKey(const Key('calendar_event_ended')), findsOneWidget);
    final title = tester.widget<Text>(find.byKey(const Key('calendar_event_title')));
    expect(title.style!.decoration, TextDecoration.lineThrough, reason: 'a past event is struck through');

    // One more to the left is the all-day event of today: not over, so not dimmed.
    await tester.fling(find.byKey(const Key('calendar_popup_pages')), const Offset(100, 0), 1500);
    await settle(tester);
    expect(find.text('3 / 6'), findsOneWidget);
    expect(find.text('Bin day'), findsOneWidget);
    expect(find.text('Now'), findsOneWidget);
    expect(find.byKey(const Key('calendar_event_page_ongoing')), findsOneWidget);

    // Further back are the earlier days' events.
    await tester.fling(find.byKey(const Key('calendar_popup_pages')), const Offset(100, 0), 1500);
    await settle(tester);
    expect(find.text('Yesterday lunch'), findsOneWidget);

    // And forward again, to the one that is coming.
    for (var i = 0; i < 4; i++) {
      await tester.fling(find.byKey(const Key('calendar_popup_pages')), const Offset(-100, 0), 1500);
      await settle(tester);
    }
    expect(find.text('6 / 6'), findsOneWidget);
    expect(find.text('Holiday'), findsOneWidget);
    expect(find.text(t('calendar.upcoming')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('swipe up closes the popup, and so does the close button', (tester) async {
    for (final byButton in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: ElevatedButton(
              key: const Key('open'),
              onPressed: () {},
              child: const Text('open'),
            ),
          ),
        ),
      );
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.push(PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, __, ___) => CalendarDetailsPopup(title: 'Work', entity: makeCalendar(list: events), clock: () => now),
      ));
      await settle(tester);
      expect(find.byKey(const Key('calendar_details_popup')), findsOneWidget);
      if (byButton) {
        await tester.tap(find.byKey(const Key('calendar_popup_close')));
      } else {
        await tester.fling(find.byKey(const Key('calendar_details_popup')), const Offset(0, -300), 1500);
      }
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('calendar_details_popup')), findsNothing, reason: byButton ? 'button' : 'swipe up');
    }
  });

  testWidgets('a popup without a fetched list shows the entity\'s own event as its only page', (tester) async {
    await tester.pumpWidget(popupHost(makeCalendar(own: {
      'message': 'Solo',
      'start_time': '2026-11-21 19:02:25',
      'end_time': '2026-11-21 20:02:25',
    })));
    await settle(tester);
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.text('Solo'), findsOneWidget);
    expect(find.text(t('calendar.upcoming')), findsOneWidget);
    await tester.pump(const Duration(seconds: 13));

    await tester.pumpWidget(popupHost(makeCalendar()));
    await settle(tester);
    expect(find.text(t('calendar.no_events')), findsOneWidget);
    await tester.pump(const Duration(seconds: 13));
  });
}

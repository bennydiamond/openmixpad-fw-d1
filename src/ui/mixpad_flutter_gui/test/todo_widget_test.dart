import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/todo_control.dart';
import 'package:mixpad_flutter_gui/widgets/todo_widget.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  final now = DateTime(2026, 11, 21, 12, 0);

  Map<String, dynamic> item(String summary, {bool done = false, String? due}) => {
        'summary': summary,
        'done': done,
        if (due != null) 'due': due,
      };

  HaEntityState makeTodo({List<Map<String, dynamic>>? items, String? state}) {
    final open = items?.where((i) => i['done'] != true).length ?? 0;
    return HaEntityState(
      entityId: 'todo.shopping',
      name: 'Shopping',
      state: state ?? '$open',
      attributes: {if (items != null) 'items': items},
    );
  }

  Widget cardHost(WidgetSize size, HaEntityState ent) {
    final page = PageConfig(
      id: 'p_todo',
      title: size == WidgetSize.large ? '' : 'Lists',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'todo', size: size)],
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

  Widget popupHost(HaEntityState ent) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TodoDetailsPopup(title: 'Shopping', entity: ent, clock: () => now),
          ),
        ),
      );

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  final sample = [
    item('Milk'),
    item('Eggs', due: '2026-11-21'), // today
    item('Bread', due: '2026-11-19'), // overdue
    item('super long item string that will clip on small lcd screen'),
    item('Butter'),
    item('Cheese'),
    item('Old thing', done: true),
    item('Older thing', done: true),
  ];

  test('items, count and due statuses', () {
    final items = todoItems(makeTodo(items: sample).attributes)!;
    expect(items.length, 8);
    expect(items.where((i) => !i.done).length, 6);
    expect(todoItems({}), isNull, reason: 'no items sent is not the same as an empty list');
    expect(todoItems({'items': <dynamic>[]}), isEmpty);
    expect(todoItems({'items': [item('  ')]}), isEmpty, reason: 'an item without a title is skipped');

    expect(todoOpenCount(makeTodo(items: sample)), 6);
    expect(todoOpenCount(makeTodo(items: sample, state: '9')), 9, reason: 'the state is exact, the list is capped');
    expect(todoOpenCount(makeTodo(items: sample, state: 'unknown')), 6);

    TodoDue status(String due, {bool done = false}) {
      final p = todoItems({'items': [item('x', due: due, done: done)]})!.single;
      return todoDueStatus(p, now);
    }

    expect(status('2026-11-20'), TodoDue.overdue);
    expect(status('2026-11-21'), TodoDue.today, reason: 'a date due today is not overdue yet');
    expect(status('2026-11-22'), TodoDue.later);
    expect(status('2026-11-21 09:00'), TodoDue.overdue);
    expect(status('2026-11-21 18:00'), TodoDue.today);
    expect(status('2026-11-23 09:00'), TodoDue.later);
    expect(status('2026-11-01', done: true), TodoDue.none, reason: 'a done item is never overdue');
    expect(todoDueStatus(todoItems({'items': [item('x')]})!.single, now), TodoDue.none);
  });

  test('texts', () {
    TodoItem one(String due) => todoItems({'items': [item('x', due: due)]})!.single;
    expect(todoDueText(one('2026-11-20'), now), 'Overdue · Yesterday');
    expect(todoDueText(one('2026-11-21 18:00'), now), 'Due Today 18:00');
    expect(todoDueText(one('2026-11-21 09:00'), now), 'Overdue · Today 09:00');
    expect(todoDueText(one('2026-11-25'), now), 'Due Wed');
    expect(todoDueText(todoItems({'items': [item('x')]})!.single, now), '');
    expect(todoDueBadge(one('2026-11-20'), now), t('todo.overdue'));
    expect(todoDueBadge(one('2026-11-21'), now), t('todo.today'));
    expect(todoDueBadge(one('2026-11-25'), now), '');
    expect(todoCountText(0), t('todo.all_done'));
    expect(todoCountText(3), '3 to do');
    expect(todoStatusColor(0, false), const Color(0xFF34D399));
    expect(todoStatusColor(2, true), const Color(0xFFFB7185));
    expect(todoStatusColor(2, false), const Color(0xFF38BDF8));
  });

  test('todoRowsThatFit leaves room for the "+N more" line only when it is needed', () {
    final rows = List.filled(5, 22.0); // 110 px in all
    expect(todoRowsThatFit(110, rows), 5, reason: 'all fit: no footer needed');
    expect(todoRowsThatFit(109, rows), 4, reason: 'not all fit: 18 px are kept for the footer, 91 px hold four rows');
    expect(todoRowsThatFit(100, rows, footer: 20), 3);
    expect(todoRowsThatFit(10, rows), 0);
    expect(todoRowsThatFit(500, const []), 0);
  });

  testWidgets('1u shows the count; with nothing open it says all done', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.small, makeTodo(items: sample)));
    await tester.pump();
    expect(find.text('6 to do'), findsOneWidget);
    expect(find.byKey(const Key('todo_card_item_0')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(cardHost(WidgetSize.small, makeTodo(items: [item('Old', done: true)])));
    await tester.pump();
    expect(find.text(t('todo.all_done')), findsOneWidget);
  });

  testWidgets('2u and 3u list the open items that fit, then how many more', (tester) async {
    // A 2u card has room for about four rows (the name and, under it, the count take two lines): the six sample items
    // show as many as fit, and what is left is counted.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeTodo(items: sample)));
    await tester.pump();
    int shownRows() => find.byWidgetPredicate((w) => w.key.toString().contains('todo_card_item_')).evaluate().length;
    expect(find.text('Milk'), findsOneWidget);
    expect(find.text('Old thing'), findsNothing, reason: 'done items are not on the card');
    expect(shownRows(), inInclusiveRange(3, 6));
    if (shownRows() < 6) expect(find.text('+${6 - shownRows()} more'), findsOneWidget);
    expect(find.text('6 to do'), findsOneWidget, reason: 'the count is on its own line');
    expect(tester.takeException(), isNull);

    // With a longer list a 2u card shows as many as fit and says how many are left; a 3u card shows more.
    final many = [for (var i = 0; i < 14; i++) item('Thing $i')];
    int shown() => find.byWidgetPredicate((w) => w.key.toString().contains('todo_card_item_')).evaluate().length;
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeTodo(items: many)));
    await tester.pump();
    final shownMedium = shown();
    expect(shownMedium, inInclusiveRange(3, 8));
    expect(find.text('+${14 - shownMedium} more'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(cardHost(WidgetSize.large, makeTodo(items: many)));
    await tester.pump();
    expect(shown(), greaterThan(shownMedium));
    expect(find.byKey(const Key('todo_card_more')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 3u has room for all six sample items, with their due badges. The card reads the real clock, so the due dates
    // are made from it (a fixed date would turn overdue when the day changes).
    String ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final real = DateTime.now();
    final today = [
      for (final it in sample)
        it['summary'] == 'Eggs'
            ? item('Eggs', due: ymd(real))
            : it['summary'] == 'Bread'
                ? item('Bread', due: ymd(real.subtract(const Duration(days: 2))))
                : it,
    ];
    await tester.pumpWidget(cardHost(WidgetSize.large, makeTodo(items: today)));
    await tester.pump();
    expect(shown(), 6);
    expect(find.byKey(const Key('todo_card_more')), findsNothing);
    expect(find.text(t('todo.overdue')), findsOneWidget);
    expect(find.text(t('todo.today')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('before the items arrive the card shows the count alone; an empty list says all done', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeTodo(state: '4')));
    await tester.pump();
    expect(find.text('4'), findsOneWidget);
    expect(find.text('4 to do'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(cardHost(WidgetSize.large, makeTodo(items: [])));
    await tester.pump();
    expect(find.text(t('todo.all_done')), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the popup lists open items with due times and has a done page to swipe to', (tester) async {
    await tester.pumpWidget(popupHost(makeTodo(items: sample)));
    await settle(tester);

    expect(find.text('To do · 6'), findsOneWidget);
    expect(find.text('Milk'), findsOneWidget);
    expect(find.text('Overdue · Thu Nov 19, 2026'), findsOneWidget);
    expect(find.text('Due Today'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('Old thing'), findsNothing);

    await tester.fling(find.byKey(const Key('todo_popup_pages')), const Offset(-100, 0), 1500);
    await settle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('Done · 2'), findsOneWidget);
    expect(find.text('Old thing'), findsOneWidget);
    final done = tester.widget<Text>(find.text('Old thing'));
    expect(done.style!.decoration, TextDecoration.lineThrough, reason: 'done items are struck through');

    await tester.fling(find.byKey(const Key('todo_popup_pages')), const Offset(100, 0), 1500);
    await settle(tester);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('with no done items there is one page and no indicator; a long list scrolls with a scrollbar', (tester) async {
    final many = [for (var i = 0; i < 20; i++) item('Thing $i')];
    await tester.pumpWidget(popupHost(makeTodo(items: many)));
    await settle(tester);
    expect(find.byKey(const Key('todo_popup_indicator')), findsNothing);
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(find.text('Thing 0'), findsOneWidget);
    expect(find.text('Thing 19'), findsNothing);
    await tester.drag(find.byKey(const Key('todo_open_list')), const Offset(0, -400));
    await settle(tester);
    expect(find.text('Thing 19'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));

    await tester.pumpWidget(popupHost(makeTodo(items: [])));
    await settle(tester);
    expect(find.text(t('todo.nothing_to_do')), findsOneWidget);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('swipe up closes the popup, and so does the close button', (tester) async {
    for (final byButton in [false, true]) {
      await tester.pumpWidget(const MaterialApp(home: Center(child: Text('home'))));
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.push(PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, __, ___) => TodoDetailsPopup(title: 'Shopping', entity: makeTodo(items: sample), clock: () => now),
      ));
      await settle(tester);
      expect(find.byKey(const Key('todo_details_popup')), findsOneWidget);
      if (byButton) {
        await tester.tap(find.byKey(const Key('todo_popup_close')));
      } else {
        await tester.fling(find.byKey(const Key('todo_details_popup')), const Offset(0, -300), 1500);
      }
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('todo_details_popup')), findsNothing, reason: byButton ? 'button' : 'swipe up');
    }
  });

  testWidgets('Controllable TodoCard shows tune badge and TodoControlPopup toggles open/done items', (tester) async {
    final sent = <(String, Map<String, dynamic>)>[];
    final items = [
      {'uid': 'u1', 'summary': 'Milk', 'done': false},
      {'uid': 'u2', 'summary': 'Eggs', 'done': false, 'due': '2026-11-21'},
      {'uid': 'u3', 'summary': 'Bread', 'done': true},
    ];
    final ent = HaEntityState(
      entityId: 'todo.shopping',
      name: 'Shopping',
      state: '2',
      controllable: true,
      capabilities: const {'toggle_item'},
      attributes: {'items': items},
    );
    final notifier = ValueNotifier<Map<String, HaEntityState>>({ent.entityId: ent});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: TodoCard(
                slot: SlotConfig(entityId: ent.entityId, widgetType: 'ha_control', size: WidgetSize.medium),
                entity: ent,
                accentColor: Colors.white,
                hasCustomAccent: false,
                isUnlisted: false,
                entityListenable: notifier,
                controls: TodoControls.forHaEntity(ent, dispatch: (s, d) => sent.add((s, d))),
                clock: () => now,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('todo_card_more_icon')), findsOneWidget);

    await tester.tap(find.byKey(const Key('todo_card')));
    await settle(tester);
    expect(find.byKey(const Key('todo_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('todo_open_item_0')), findsOneWidget);

    // Tapping open item dispatches update_item completed with uid, and suppresses duplicate taps while pending.
    await tester.tap(find.byKey(const Key('todo_open_item_0')));
    await tester.tap(find.byKey(const Key('todo_open_item_0')));
    await settle(tester);
    expect(sent.length, 1);
    expect(sent[0].$1, 'update_item');
    expect(sent[0].$2, {'item': 'u1', 'status': 'completed'});

    // Drag to Done page and tap done item to re-open (undo).
    await tester.drag(find.byKey(const Key('todo_popup_pages')), const Offset(-500, 0));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('todo_done_item_0')), findsOneWidget);
    await tester.tap(find.byKey(const Key('todo_done_item_0')));
    await settle(tester);
    expect(sent.length, 2);
    expect(sent[1].$1, 'update_item');
    expect(sent[1].$2, {'item': 'u3', 'status': 'needs_action'});

    // Withdrawing controllable closes the popup.
    notifier.value = {
      ent.entityId: HaEntityState(
        entityId: ent.entityId,
        name: 'Shopping',
        state: '2',
        controllable: false,
        capabilities: const {'toggle_item'},
        attributes: {'items': items},
      ),
    };
    await tester.pump();
    await settle(tester);
    expect(find.byKey(const Key('todo_details_popup')), findsNothing);
  });
}

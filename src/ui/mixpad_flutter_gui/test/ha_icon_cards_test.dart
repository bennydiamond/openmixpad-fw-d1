import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/alarm_widget.dart';
import 'package:mixpad_flutter_gui/widgets/calendar_widget.dart';
import 'package:mixpad_flutter_gui/widgets/cover_widget.dart';
import 'package:mixpad_flutter_gui/widgets/lawn_mower_widget.dart';
import 'package:mixpad_flutter_gui/widgets/lock_widget.dart';
import 'package:mixpad_flutter_gui/widgets/person_widget.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/todo_widget.dart';
import 'package:mixpad_flutter_gui/widgets/vacuum_widget.dart';

// The icon Home Assistant sends for an entity wins over the card's own Material one, which stays as the default
// while the entity is unknown or sent no icon.
const String _ha = 'M12 2L12 12';

HaEntityState _entity(String id, String state, {String iconSvg = _ha, Map<String, dynamic> attrs = const {}, String? picture}) =>
    HaEntityState(entityId: id, name: 'X', state: state, iconSvg: iconSvg, attributes: attrs, picturePath: picture);

typedef _Build = Widget Function(SlotConfig slot, HaEntityState ent);

Widget _card(_Build build, String id, WidgetSize size, HaEntityState ent) {
  final slot = SlotConfig(entityId: id, widgetType: 'ha_sensor', size: size);
  return MaterialApp(
    home: Scaffold(
      body: Center(child: SizedBox(width: 170, height: 320, child: build(slot, ent))),
    ),
  );
}

Finder _haIcon() => find.byWidgetPredicate((w) => w is LightIcon && w.iconSvgPath == _ha);

void main() {
  const accent = Color(0xFF38BDF8);
  final cards = <String, (String, String, _Build)>{
    'lock': ('lock.door', 'locked', (s, e) => LockCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
    'cover': ('cover.blind', 'open', (s, e) => CoverCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
    'alarm': ('alarm_control_panel.home', 'disarmed', (s, e) => AlarmCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
    'vacuum': ('vacuum.rob', 'docked', (s, e) => VacuumCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
    'lawn_mower': ('lawn_mower.mow', 'docked', (s, e) => LawnMowerCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
    'person': ('person.alice', 'home', (s, e) => PersonCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
    'calendar': ('calendar.home', 'off', (s, e) => CalendarCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
    'todo': ('todo.shopping', '2', (s, e) => TodoCard(slot: s, entity: e, accentColor: accent, hasCustomAccent: false, isUnlisted: false)),
  };

  for (final MapEntry(key: name, value: (id, state, build)) in cards.entries) {
    testWidgets('$name card draws the icon Home Assistant sends, at every size', (tester) async {
      for (final size in WidgetSize.values) {
        await tester.pumpWidget(_card(build, id, size, _entity(id, state)));
        expect(tester.takeException(), isNull, reason: '$name $size');
        expect(_haIcon(), findsWidgets, reason: '$name $size');
      }
    });

    testWidgets('$name card keeps its own icon when Home Assistant sends none', (tester) async {
      await tester.pumpWidget(_card(build, id, WidgetSize.medium, _entity(id, state, iconSvg: '')));
      expect(tester.takeException(), isNull);
      expect(_haIcon(), findsNothing);
      expect(find.byType(LightIcon), findsWidgets);
    });
  }

  testWidgets('a person with a picture shows the picture, not the icon; without one, the icon', (tester) async {
    final dir = Directory.systemTemp.createTempSync('ha_icon_person');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.png')
      ..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      ));
    final build = cards['person']!.$3;
    await tester.pumpWidget(_card(build, 'person.alice', WidgetSize.medium, _entity('person.alice', 'home', picture: file.path)));
    await tester.pump();
    expect(find.byKey(const Key('person_avatar')), findsOneWidget);
    expect(_haIcon(), findsNothing);

    await tester.pumpWidget(_card(build, 'person.alice', WidgetSize.medium, _entity('person.alice', 'home')));
    await tester.pump();
    expect(find.byKey(const Key('person_avatar')), findsNothing);
    expect(_haIcon(), findsOneWidget);
  });

  testWidgets('a todo list with nothing open keeps its all-done tick', (tester) async {
    final build = cards['todo']!.$3;
    await tester.pumpWidget(_card(build, 'todo.shopping', WidgetSize.small, _entity('todo.shopping', '0')));
    expect(find.byIcon(Icons.task_alt), findsOneWidget);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/air_quality_widget.dart';
import 'package:mixpad_flutter_gui/widgets/card_backdrop.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

const _green = Color(0xFF34D399);
const _rose = Color(0xFFFB7185);

/// The first colour of a card's backdrop gradient (the card's colour at 16 %, or the neutral grey at 7 %).
Color backdropOf(BoxDecoration d) => (d.gradient! as LinearGradient).colors.first;
final Color _plainBackdrop = kCardBackdropNeutral.withValues(alpha: 0.07);

SlotColors _rules({bool tint = false}) => SlotColors.fromJson({
      'bands': [
        {'color': 'emerald'},
        {'at': 12, 'color': '#FFD60A'},
        {'at': 35.4, 'color': 'rose'},
      ],
      'tint': tint,
    })!;

void main() {
  test('a colour rule picks the band the value is in, from the lowest one up', () {
    final c = _rules();
    expect(c.colorFor('3'), 'emerald');
    expect(c.colorFor('11.99'), 'emerald');
    expect(c.colorFor('12'), '#FFD60A', reason: 'a band starts at its "at"');
    expect(c.colorFor('35.3'), '#FFD60A');
    expect(c.colorFor('35.4'), 'rose');
    expect(c.colorFor('900'), 'rose');
    expect(c.colorFor('-40'), 'emerald');
    expect(c.colorFor(' 20 '), '#FFD60A');
    expect(c.colorFor('unavailable'), isNull, reason: 'a state that is not a number keeps the card\'s own colour');
    expect(c.colorFor(''), isNull);
    expect(c.colorFor('NaN'), isNull);
  });

  test('bands are put in order, and a rule without a usable band is dropped', () {
    final c = SlotColors.fromJson({
      'bands': [
        {'at': 50, 'color': 'rose'},
        {'color': 'sky'},
        {'color': ''},
        'junk',
      ],
    })!;
    expect(c.bands.map((b) => b.color), ['sky', 'rose']);
    expect(SlotColors.fromJson({'bands': []}), isNull);
    expect(SlotColors.fromJson({'bands': 'x'}), isNull);
    expect(SlotColors.fromJson(null), isNull);
  });

  test('a slot keeps its colour rule through JSON', () {
    final slot = SlotConfig.fromJson({
      'entity_id': 'sensor.x',
      'widget_type': 'ha_sensor',
      'size': 'small',
      'colors': {
        'bands': [
          {'color': 'sky'},
          {'at': 20, 'color': 'rose'},
        ],
        'tint': true,
      },
    });
    expect(slot.colors!.tint, isTrue);
    final back = SlotConfig.fromJson(slot.toJson());
    expect(back.colors!.bands.length, 2);
    expect(back.colors!.bands[1].at, 20);
    expect(SlotConfig.fromJson({'widget_type': 'ha_sensor'}).toJson().containsKey('colors'), isFalse);
  });

  Future<void> show(WidgetTester tester, SlotConfig slot, HaEntityState entity) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 170,
              height: 320,
              child: TileSlotPage(
                pageConfig: PageConfig(id: 'p', title: '', layout: SlotLayout.widgets, slots: [slot]),
                haEntities: {entity.entityId: entity},
                haConnected: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  Color? valueColor(WidgetTester tester, String text) => tester
      .widget<MarqueeText>(find.byWidgetPredicate((w) => w is MarqueeText && w.text == text))
      .style
      .color;

  bool hasColorOf(WidgetTester tester, Color c) => find
      .byWidgetPredicate((w) => (w is Text && w.style?.color == c) || (w is MarqueeText && w.style.color == c) || (w is Icon && w.color == c))
      .evaluate()
      .isNotEmpty;

  // Some cards (cover, valve) paint their colour as a fill behind the text: look at the painters too.
  bool paintsColorOf(WidgetTester tester, Color c) => tester.widgetList<CustomPaint>(find.byType(CustomPaint)).any((w) {
        try {
          return (w.painter as dynamic).fillColor == c;
        } catch (_) {
          return false;
        }
      });

  HaEntityState pm(String state) =>
      HaEntityState(entityId: 'sensor.pm', name: 'PM', state: state, unit: 'µg/m³', deviceClass: 'humidity');

  testWidgets('the value takes the colour of its band and follows the state', (tester) async {
    SlotConfig slot(SlotColors? c) =>
        SlotConfig(entityId: 'sensor.pm', widgetType: 'ha_sensor', size: WidgetSize.small, title: 'PM', colors: c);

    await show(tester, slot(_rules()), pm('5'));
    expect(valueColor(tester, '5 µg/m³'), _green);

    await show(tester, slot(_rules()), pm('50'));
    expect(valueColor(tester, '50 µg/m³'), _rose);

    // Without a rule the value stays white.
    await show(tester, slot(null), pm('50'));
    expect(valueColor(tester, '50 µg/m³'), Colors.white);

    // A state that is not a number falls back to the card's own look.
    await show(tester, slot(_rules()), pm('unavailable'));
    expect(find.byWidgetPredicate((w) => w is MarqueeText && w.style.color == _rose), findsNothing);
  });

  testWidgets('a tint colours the card too, and no tint leaves the card plain', (tester) async {
    BoxDecoration card() {
      final box = tester.widgetList<Container>(find.byType(Container)).firstWhere(
            (c) => c.decoration is BoxDecoration && (c.decoration as BoxDecoration).borderRadius != null,
          );
      return box.decoration as BoxDecoration;
    }

    SlotConfig slot(bool tint) => SlotConfig(
        entityId: 'sensor.pm', widgetType: 'ha_sensor', size: WidgetSize.small, title: 'PM', colors: _rules(tint: tint));

    await show(tester, slot(false), pm('50'));
    expect(backdropOf(card()), _plainBackdrop);
    expect((card().border as Border).top.color, const Color(0xFF26262A));

    await show(tester, slot(true), pm('50'));
    expect(backdropOf(card()), _rose.withValues(alpha: 0.16));
    expect((card().border as Border).top.color, _rose.withValues(alpha: 0.72));
  });

  testWidgets('an air quality card follows a colour rule instead of the EPA bands', (tester) async {
    const air = HaEntityState(
      entityId: 'air_quality.home',
      name: 'Home',
      state: '14',
      unit: 'µg/m³',
      attributes: {'particulate_matter_2_5': 14},
    );
    SlotConfig slot(SlotColors? c) => SlotConfig(
        entityId: 'air_quality.home', widgetType: 'ha_sensor', size: WidgetSize.small, title: 'Air', colors: c);
    bool hasColor(Color c) => find
        .byWidgetPredicate((w) => (w is Text && w.style?.color == c) || (w is MarqueeText && w.style.color == c))
        .evaluate()
        .isNotEmpty;
    final rule = SlotColors.fromJson({
      'bands': [
        {'color': 'emerald'},
        {'at': 10, 'color': 'rose'},
      ],
    });

    await show(tester, slot(null), air);
    expect(find.byType(AirQualityCard), findsOneWidget);
    expect(hasColor(_rose), isFalse, reason: '14 is in the EPA yellow band');

    await show(tester, slot(rule), air);
    expect(hasColor(_rose), isTrue, reason: 'the rule puts 14 in its rose band');
  });

  test('state colours: a key has its colour, unavailable and unknown never do', () {
    final c = SlotColors.fromJson({
      'states': {'on': 'rose', 'off': '#112233', 'unavailable': 'sky', 'unknown': 'sky'},
      'tint': true,
    })!;
    expect(c.stateColorFor('on'), 'rose');
    expect(c.stateColorFor('off'), '#112233');
    expect(c.stateColorFor('open'), isNull, reason: 'a state with no entry keeps the card\'s colour');
    expect(c.stateColorFor('unavailable'), isNull);
    expect(c.stateColorFor('UNKNOWN'), isNull);
    expect(c.stateColorFor(''), isNull);
    expect(SlotColors.fromJson({'states': {}}), isNull);
    expect(SlotColors.fromJson({'states': {'on': ''}}), isNull);
    final back = SlotConfig.fromJson(
      SlotConfig(entityId: 'binary_sensor.d', widgetType: 'ha_sensor', colors: c).toJson(),
    );
    expect(back.colors!.states['on'], 'rose');
    expect(back.colors!.tint, isTrue);
  });

  testWidgets('a binary sensor takes the colour set for its state, and only for that state', (tester) async {
    SlotConfig slot({bool tint = false}) => SlotConfig(
          entityId: 'binary_sensor.door',
          widgetType: 'ha_sensor',
          size: WidgetSize.small,
          title: 'Door',
          colors: SlotColors(states: const {'on': 'rose', 'off': 'violet'}, tint: tint),
        );
    HaEntityState door(String state) =>
        HaEntityState(entityId: 'binary_sensor.door', name: 'Door', state: state, deviceClass: 'door');
    const violet = Color(0xFFA78BFA);

    await show(tester, slot(), door('on'));
    expect(hasColorOf(tester, _rose), isTrue, reason: 'open takes its colour');
    await show(tester, slot(), door('off'));
    expect(hasColorOf(tester, violet), isTrue, reason: 'closed takes its colour');
    // An outage is never dressed up.
    await show(tester, slot(), door('unavailable'));
    expect(hasColorOf(tester, _rose), isFalse);
    expect(hasColorOf(tester, violet), isFalse);

    // Without a tint the card stays plain even though an open door is normally an alert.
    await show(tester, slot(), door('on'));
    BoxDecoration card() => tester
        .widgetList<Container>(find.byType(Container))
        .firstWhere((c) => c.decoration is BoxDecoration && (c.decoration as BoxDecoration).borderRadius != null)
        .decoration as BoxDecoration;
    expect(backdropOf(card()), _plainBackdrop);
    await show(tester, slot(tint: true), door('on'));
    expect(backdropOf(card()), _rose.withValues(alpha: 0.16));
  });

  testWidgets('an update has a colour for installing, and an enum sensor for each option', (tester) async {
    final update = SlotConfig(
      entityId: 'update.core',
      widgetType: 'ha_sensor',
      size: WidgetSize.small,
      title: 'Core',
      colors: const SlotColors(states: {'installing': 'violet', 'on': 'rose'}),
    );
    await show(
      tester,
      update,
      const HaEntityState(entityId: 'update.core', name: 'Core', state: 'on', attributes: {'in_progress': true}),
    );
    expect(hasColorOf(tester, const Color(0xFFA78BFA)), isTrue, reason: 'installing wins over on');
    await show(tester, update, const HaEntityState(entityId: 'update.core', name: 'Core', state: 'on'));
    expect(hasColorOf(tester, _rose), isTrue);

    final mode = SlotConfig(
      entityId: 'sensor.mode',
      widgetType: 'ha_sensor',
      size: WidgetSize.small,
      title: 'Mode',
      colors: const SlotColors(states: {'charging': 'rose'}),
    );
    await show(tester, mode, const HaEntityState(entityId: 'sensor.mode', name: 'Mode', state: 'charging'));
    expect(hasColorOf(tester, _rose), isTrue);
    await show(tester, mode, const HaEntityState(entityId: 'sensor.mode', name: 'Mode', state: 'idle'));
    expect(hasColorOf(tester, _rose), isFalse, reason: 'an option with no entry keeps the card\'s own colour');
  });

  // Phase 2: the cards of their own take the colour set for the state as their accent.
  testWidgets('a card of its own takes the colour of the state, and only that state', (tester) async {
    const mine = Color(0xFF12AB34);
    // domain, entity id, a state with a colour, a state without one
    const cases = <List<String>>[
      ['lock', 'lock.front', 'locked', 'unlocked'],
      ['cover', 'cover.garage', 'open', 'closed'],
      ['valve', 'valve.water', 'open', 'closed'],
      ['alarm_control_panel', 'alarm_control_panel.pad', 'armed_away', 'disarmed'],
      ['vacuum', 'vacuum.robot', 'cleaning', 'docked'],
      ['lawn_mower', 'lawn_mower.mower', 'mowing', 'docked'],
      ['media_player', 'media_player.tv', 'playing', 'paused'],
      ['person', 'person.me', 'home', 'not_home'],
      ['camera', 'camera.porch', 'recording', 'idle'],
      ['calendar', 'calendar.family', 'on', 'off'],
    ];
    for (final c in cases) {
      final slot = SlotConfig(
        entityId: c[1],
        widgetType: 'ha_sensor',
        size: WidgetSize.medium,
        title: c[0],
        colors: SlotColors(states: {c[2]: '#12AB34'}),
      );
      HaEntityState ent(String state) => HaEntityState(entityId: c[1], name: c[0], state: state);
      await show(tester, slot, ent(c[2]));
      expect(hasColorOf(tester, mine) || paintsColorOf(tester, mine), isTrue, reason: '${c[0]} in ${c[2]} takes its colour');
      await show(tester, slot, ent(c[3]));
      expect(hasColorOf(tester, mine) || paintsColorOf(tester, mine), isFalse, reason: '${c[0]} in ${c[3]} has no colour set');
      await show(tester, slot, ent('unavailable'));
      expect(hasColorOf(tester, mine) || paintsColorOf(tester, mine), isFalse, reason: '${c[0]} unavailable is never dressed up');
    }
  });

  testWidgets('a person in any zone but home takes the colour set for "other"', (tester) async {
    const mine = Color(0xFF12AB34);
    final slot = SlotConfig(
      entityId: 'person.me',
      widgetType: 'ha_sensor',
      size: WidgetSize.medium,
      title: 'Me',
      colors: const SlotColors(states: {'other': '#12AB34'}),
    );
    await show(tester, slot, const HaEntityState(entityId: 'person.me', name: 'Me', state: 'Work'));
    expect(hasColorOf(tester, mine), isTrue);
    await show(tester, slot, const HaEntityState(entityId: 'person.me', name: 'Me', state: 'home'));
    expect(hasColorOf(tester, mine), isFalse);
  });

  // Phase 3: bands on another reading, and the climate action.
  testWidgets('bands follow the reading they name, and win over the colour of the state', (tester) async {
    const rose = Color(0xFF12AB34);
    const sky = Color(0xFFAB1234);
    SlotConfig slot(String entity, String source, {Map<String, String> states = const {}}) => SlotConfig(
          entityId: entity,
          widgetType: 'ha_sensor',
          size: WidgetSize.medium,
          title: 'x',
          colors: SlotColors(
            bands: const [ColorBand(color: '#AB1234'), ColorBand(at: 50, color: '#12AB34')],
            states: states,
            source: source,
          ),
        );
    bool shows(WidgetTester t, Color c) =>
        hasColorOf(t, c) ||
        paintsColorOf(t, c) ||
        find.byWidgetPredicate((w) => w is Container && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).border != null).evaluate().any((e) {
          final b = ((e.widget as Container).decoration as BoxDecoration).border;
          final o = b is Border ? b.top.color : null;
          return o != null && o.a > 0 && (o.r - c.r).abs() < 0.01 && (o.g - c.g).abs() < 0.01 && (o.b - c.b).abs() < 0.01;
        });

    final cases = <List<Object>>[
      ['climate.ecobee', 'current_temperature', 'heat', {'hvac_action': 'heating', 'current_temperature': 61.0, 'temperature': 10.0}],
      ['fan.living', 'percentage', 'on', {'percentage': 61}],
      ['humidifier.bed', 'current_humidity', 'on', {'current_humidity': 61, 'action': 'humidifying'}],
      ['water_heater.tank', 'current_temperature', 'eco', {'current_temperature': 61, 'temperature': 40}],
      ['cover.garage', 'current_position', 'open', {'current_position': 61}],
      ['valve.water', 'current_position', 'open', {'current_position': 61, 'reports_position': true}],
    ];
    for (final c in cases) {
      final id = c[0] as String;
      final attrs = Map<String, dynamic>.from(c[3] as Map);
      final high = HaEntityState(entityId: id, name: 'x', state: c[2] as String, attributes: attrs);
      await show(tester, slot(id, c[1] as String), high);
      expect(hasColorOf(tester, rose) || paintsColorOf(tester, rose) || shows(tester, rose), isTrue, reason: '$id above the band');
      final low = HaEntityState(entityId: id, name: 'x', state: c[2] as String, attributes: {...attrs, c[1] as String: 5});
      await show(tester, slot(id, c[1] as String), low);
      expect(hasColorOf(tester, sky) || paintsColorOf(tester, sky) || shows(tester, sky), isTrue, reason: '$id below the band');
      // A reading that is missing keeps the card's own colours.
      final none = HaEntityState(entityId: id, name: 'x', state: c[2] as String, attributes: {...attrs}..remove(c[1] as String));
      await show(tester, slot(id, c[1] as String), none);
      expect(hasColorOf(tester, rose) || hasColorOf(tester, sky), isFalse, reason: '$id with no reading');
    }
  });

  testWidgets('a climate is coloured by its action, else by its mode', (tester) async {
    const mine = Color(0xFF12AB34);
    final slot = SlotConfig(
      entityId: 'climate.ecobee',
      widgetType: 'ha_sensor',
      size: WidgetSize.medium,
      title: 'x',
      colors: const SlotColors(states: {'heating': '#12AB34', 'cool': '#12AB34'}),
    );
    await show(tester, slot, const HaEntityState(entityId: 'climate.ecobee', name: 'x', state: 'heat_cool', attributes: {'hvac_action': 'heating'}));
    expect(hasColorOf(tester, mine), isTrue, reason: 'the action wins over the mode');
    await show(tester, slot, const HaEntityState(entityId: 'climate.ecobee', name: 'x', state: 'cool'));
    expect(hasColorOf(tester, mine), isTrue, reason: 'no action: the mode');
    await show(tester, slot, const HaEntityState(entityId: 'climate.ecobee', name: 'x', state: 'unavailable', attributes: {'hvac_action': 'heating'}));
    expect(hasColorOf(tester, mine), isFalse, reason: 'an outage is never dressed up');
  });

  test('the reading an air quality card follows comes from its attributes', () {
    const c = SlotColors(bands: [ColorBand(color: 'emerald'), ColorBand(at: 1000, color: 'rose')], source: 'carbon_dioxide');
    const e = HaEntityState(entityId: 'air_quality.x', name: 'x', state: '5', attributes: {'carbon_dioxide': 1500});
    expect(c.bandColorFor(e), 'rose');
    expect(const SlotColors(bands: [ColorBand(color: 'emerald'), ColorBand(at: 1000, color: 'rose')]).bandColorFor(e), 'emerald',
        reason: 'no source: the state');
    const gone = HaEntityState(entityId: 'air_quality.x', name: 'x', state: 'unavailable', attributes: {'carbon_dioxide': 1500});
    expect(c.bandColorFor(gone), isNull, reason: 'an unavailable entity keeps no colour from a stale reading');
  });

  // Phase 4: the to-do list's derived states, and a geo location's alert level.
  testWidgets('a to-do list is open, overdue or done, and each has its colour', (tester) async {
    const mine = Color(0xFF12AB34);
    final slot = SlotConfig(
      entityId: 'todo.shopping',
      widgetType: 'ha_sensor',
      size: WidgetSize.medium,
      title: 'Shopping',
      colors: const SlotColors(states: {'overdue': '#12AB34'}),
    );
    final past = DateTime.now().subtract(const Duration(days: 3)).toIso8601String();
    final soon = DateTime.now().add(const Duration(days: 3)).toIso8601String();
    HaEntityState todo(String open, List<Map<String, dynamic>> items) =>
        HaEntityState(entityId: 'todo.shopping', name: 'Shopping', state: open, attributes: {'items': items});
    await show(tester, slot, todo('2', [{'summary': 'Milk', 'done': false, 'due': past}, {'summary': 'Eggs', 'done': false}]));
    expect(hasColorOf(tester, mine), isTrue, reason: 'an overdue item makes the list overdue');
    await show(tester, slot, todo('1', [{'summary': 'Milk', 'done': false, 'due': soon}]));
    expect(hasColorOf(tester, mine), isFalse, reason: 'items left, none overdue: open (no colour set here)');
    await show(tester, slot, todo('0', [{'summary': 'Milk', 'done': true, 'due': past}]));
    expect(hasColorOf(tester, mine), isFalse, reason: 'a done item is never overdue');
    await show(tester, slot, todo('unavailable', [{'summary': 'Milk', 'done': false, 'due': past}]));
    expect(hasColorOf(tester, mine), isFalse, reason: 'an outage is never dressed up');
    final done = SlotConfig(
      entityId: 'todo.shopping',
      widgetType: 'ha_sensor',
      size: WidgetSize.medium,
      title: 'Shopping',
      colors: const SlotColors(states: {'done': '#12AB34'}),
    );
    await show(tester, done, todo('0', const []));
    expect(hasColorOf(tester, mine), isTrue, reason: 'a complete list');
  });

  testWidgets('a geo location is coloured by its alert level, else by the distance', (tester) async {
    const level = Color(0xFF12AB34);
    const band = Color(0xFFAB1234);
    final slot = SlotConfig(
      entityId: 'geo_location.quake',
      widgetType: 'ha_sensor',
      size: WidgetSize.medium,
      title: 'Quake',
      colors: const SlotColors(bands: [ColorBand(color: '#AB1234')], states: {'Emergency Warning': '#12AB34'}),
    );
    HaEntityState geo(String km, Map<String, dynamic> attrs) =>
        HaEntityState(entityId: 'geo_location.quake', name: 'Quake', state: km, unit: 'km', attributes: attrs);
    await show(tester, slot, geo('12.5', {'alert_level': 'Emergency Warning'}));
    expect(hasColorOf(tester, level), isTrue, reason: 'the alert level wins');
    await show(tester, slot, geo('12.5', {'alert_level': 'Advice'}));
    expect(hasColorOf(tester, band), isTrue, reason: 'a level with no colour: the bands on the distance');
    await show(tester, slot, geo('12.5', {}));
    expect(hasColorOf(tester, band), isTrue, reason: 'no level at all: the bands');
    await show(tester, slot, geo('unavailable', {'alert_level': 'Emergency Warning'}));
    expect(hasColorOf(tester, level), isFalse, reason: 'an outage is never dressed up');
  });
}

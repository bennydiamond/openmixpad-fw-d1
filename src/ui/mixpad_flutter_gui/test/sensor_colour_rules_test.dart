import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/air_quality_widget.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

const _green = Color(0xFF34D399);
const _rose = Color(0xFFFB7185);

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
      'widget_type': 'sensor',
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
    expect(SlotConfig.fromJson({'widget_type': 'sensor'}).toJson().containsKey('colors'), isFalse);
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

  HaEntityState pm(String state) =>
      HaEntityState(entityId: 'sensor.pm', name: 'PM', state: state, unit: 'µg/m³', deviceClass: 'humidity');

  testWidgets('the value takes the colour of its band and follows the state', (tester) async {
    SlotConfig slot(SlotColors? c) =>
        SlotConfig(entityId: 'sensor.pm', widgetType: 'sensor', size: WidgetSize.small, title: 'PM', colors: c);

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
        entityId: 'sensor.pm', widgetType: 'sensor', size: WidgetSize.small, title: 'PM', colors: _rules(tint: tint));

    await show(tester, slot(false), pm('50'));
    expect(card().color, const Color(0xFF161616));
    expect((card().border as Border).top.color, const Color(0xFF262626));

    await show(tester, slot(true), pm('50'));
    expect(card().color, _rose.withValues(alpha: 0.14));
    expect((card().border as Border).top.color, _rose.withValues(alpha: 0.75));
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
        entityId: 'air_quality.home', widgetType: 'sensor', size: WidgetSize.small, title: 'Air', colors: c);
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
}

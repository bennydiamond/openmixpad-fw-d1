import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/card_backdrop.dart';
import 'package:mixpad_flutter_gui/widgets/air_quality_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

/// The first colour of a card's backdrop gradient.
Color backdropOf(BoxDecoration d) => (d.gradient! as LinearGradient).colors.first;

void main() {
  const home = {
    'nitrogen_oxide': 100,
    'particulate_matter_10': 23,
    'particulate_matter_2_5': 14,
  };
  const unit = 'µg/m³';

  HaEntityState makeAir({String state = '14', Map<String, dynamic> attrs = home, String u = unit}) {
    return HaEntityState(entityId: 'air_quality.home', name: 'Home air', state: state, unit: u, attributes: attrs);
  }

  Widget cardHost(WidgetSize size, HaEntityState ent, {bool unlisted = false}) {
    final page = PageConfig(
      id: 'p_air',
      title: size == WidgetSize.large ? '' : 'Air',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'air_quality', size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(
              pageConfig: page,
              haEntities: unlisted ? const {} : {ent.entityId: ent},
              haConnected: true,
            ),
          ),
        ),
      ),
    );
  }

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  test('what an air quality sensor reports, and what is made of it', () {
    expect(airNumberText(14), '14');
    expect(airNumberText(14.0), '14');
    expect(airNumberText('14.25'), '14.25');
    expect(airNumberText('unknown'), isNull);

    final h = airHeadline('14', home);
    expect((h.key, h.label, h.value, h.status), ('particulate_matter_2_5', 'PM2.5', '14', ''));
    // The state is the PM2.5 reading by Home Assistant's definition, whatever the attribute says (or if it is missing).
    final mismatch = airHeadline('40', {'particulate_matter_2_5': 14});
    expect((mismatch.key, mismatch.label, mismatch.value), ('particulate_matter_2_5', 'PM2.5', '40'));
    final plain = airHeadline('7', {'ozone': 3, 'air_quality_index': 42});
    expect((plain.key, plain.label, plain.value), ('particulate_matter_2_5', 'PM2.5', '7'));
    final idx = airHeadline('unknown', {'air_quality_index': 31});
    expect((idx.label, idx.value), ('AQI', '31'));
    expect(airHeadline('unknown', {'air_quality_index': 31}).value, '31', reason: 'the index when the state is empty');
    expect(airHeadline('unknown', {}).status, t('state.no_value'));
    expect(airHeadline('unavailable', home).status, t('state.offline'));

    expect(airOtherReadings(home, unit, 'particulate_matter_2_5'), [('PM10', '23 µg/m³'), ('N2O', '100')]);
    expect(airOtherReadings({'air_quality_index': 40, 'carbon_dioxide': 800}, 'ppm', ''), [('AQI', '40'), ('CO2', '800')]);

    expect(airColor('particulate_matter_2_5', '5', unit), const Color(0xFF34D399));
    expect(airColor('particulate_matter_2_5', '14', unit), const Color(0xFFFACC15));
    expect(airColor('particulate_matter_2_5', '40', unit), const Color(0xFFFF9500));
    expect(airColor('particulate_matter_2_5', '100', unit), const Color(0xFFFB7185));
    expect(airColor('particulate_matter_2_5', '200', unit), const Color(0xFFA78BFA));
    expect(airColor('particulate_matter_2_5', '300', unit), const Color(0xFFBE123C));
    expect(airColor('air_quality_index', '300', ''), const Color(0xFF38BDF8), reason: 'an index is not graded');
    expect(airColor('particulate_matter_2_5', '300', 'ppm'), const Color(0xFF38BDF8), reason: 'only µg/m³ is graded');
    // A state that differs from the attribute is still the PM2.5 reading and is graded.
    final e = HaEntityState(entityId: 'air_quality.x', name: 'X', state: '100', unit: unit, attributes: const {'particulate_matter_2_5': 14});
    final head = airHeadline(e.state, e.attributes);
    expect(airColor(head.key, head.value, e.unit), const Color(0xFFFB7185));
  });

  testWidgets('1u shows the name, then the number and what it is beside it', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.small, makeAir()));
    await settle(tester);
    expect(find.text('PM2.5 µg/m³'), findsOneWidget);
    expect(find.text('14'), findsOneWidget);
    final line = tester.getCenter(find.byKey(const Key('air_quality_card_line'))).dy;
    expect(tester.getCenter(find.byKey(const Key('air_quality_card_value'))).dy, closeTo(line, 1.5));
    expect(tester.getCenter(find.byKey(const Key('air_quality_card_value'))).dx,
        lessThan(tester.getCenter(find.byKey(const Key('air_quality_card_line'))).dx),
        reason: 'the number comes before what it is');
    await tester.pumpWidget(cardHost(WidgetSize.small, makeAir(state: 'unavailable')));
    await settle(tester);
    expect(find.text(t('state.offline')), findsOneWidget);
    expect(find.byKey(const Key('air_quality_card_value')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2u lists two more readings, 3u up to five; none overflow', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeAir()));
    await settle(tester);
    expect(find.byKey(const Key('air_quality_headline')), findsOneWidget);
    expect(find.text('14'), findsOneWidget);
    expect(find.text('PM2.5 µg/m³'), findsOneWidget);
    expect(tester.getCenter(find.byKey(const Key('air_quality_headline'))).dy,
        lessThan(tester.getCenter(find.byKey(const Key('air_quality_what'))).dy),
        reason: 'the number, then what it is');
    expect(find.text('PM10'), findsOneWidget);
    expect(find.text('23 µg/m³'), findsOneWidget);
    expect(find.text('N2O'), findsOneWidget);
    expect(tester.takeException(), isNull);

    const many = {
      'particulate_matter_2_5': 14,
      'particulate_matter_10': 23,
      'particulate_matter_0_1': 3,
      'air_quality_index': 52,
      'carbon_dioxide': 800,
      'carbon_monoxide': 1,
      'ozone': 30,
      'nitrogen_dioxide': 12,
    };
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeAir(attrs: many)));
    await settle(tester);
    expect(find.byKey(const Key('air_quality_reading_1')), findsOneWidget);
    expect(find.byKey(const Key('air_quality_reading_2')), findsNothing, reason: '2u shows two');
    await tester.pumpWidget(cardHost(WidgetSize.large, makeAir(attrs: many)));
    await settle(tester);
    expect(find.byKey(const Key('air_quality_reading_4')), findsOneWidget);
    expect(find.byKey(const Key('air_quality_reading_5')), findsNothing, reason: '3u shows five');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a sensor with nothing to show says so, and an unlisted one says it is not allowed', (tester) async {
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeAir(state: 'unknown', attrs: const {})));
      await settle(tester);
      expect(find.text(t('state.no_value')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('air_quality_reading_0')), findsNothing, reason: '$size');
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeAir(), unlisted: true));
    await settle(tester);
    expect(find.text(t('card.not_in_allowlist')), findsOneWidget);
  });

  testWidgets('a plain PM2.5 sensor uses the same bands for its colour', (tester) async {
    Future<Color?> iconColor(String state) async {
      final e = HaEntityState(
        entityId: 'sensor.pm',
        name: 'Dust',
        state: state,
        unit: 'µg/m³',
        deviceClass: 'pm25',
      );
      final page = PageConfig(
        id: 'p_pm',
        title: 'Air',
        layout: SlotLayout.widgets,
        slots: [SlotConfig(entityId: e.entityId, widgetType: 'ha_sensor', size: WidgetSize.medium)],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 170,
                height: 320,
                child: TileSlotPage(pageConfig: page, haEntities: {e.entityId: e}, haConnected: true),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      return tester.widget<Icon>(find.byType(Icon).first).color;
    }

    expect(await iconColor('5'), const Color(0xFF34D399));
    expect(await iconColor('14'), const Color(0xFFFACC15));
    expect(await iconColor('40'), const Color(0xFFFF9500));
    expect(await iconColor('100'), const Color(0xFFFB7185));
    expect(await iconColor('300'), const Color(0xFFBE123C));
  });

  testWidgets('tapping the card opens a popup with every reading; it closes with the button or a swipe up',
      (tester) async {
    const many = {
      'particulate_matter_2_5': 14,
      'particulate_matter_10': 23,
      'particulate_matter_0_1': 3,
      'air_quality_index': 52,
      'carbon_dioxide': 800,
      'carbon_monoxide': 1,
      'ozone': 30,
      'nitrogen_dioxide': 12,
      'nitrogen_monoxide': 4,
      'nitrogen_oxide': 100,
      'sulphur_dioxide': 2,
    };
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeAir(attrs: many)));
      await settle(tester);
      await tester.tap(find.byKey(const Key('air_quality_card')));
      await settle(tester);
      expect(find.byKey(const Key('air_quality_details_popup')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('air_quality_popup_headline')), findsOneWidget);
      // Every reading but the main one (PM2.5): ten here, all on the page.
      expect(find.byKey(const Key('air_quality_popup_reading_9')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('air_quality_popup_reading_10')), findsNothing, reason: '$size');
      Finder inPopup(String text) =>
          find.descendant(of: find.byKey(const Key('air_quality_details_popup')), matching: find.text(text));
      expect(inPopup('AQI'), findsOneWidget);
      expect(inPopup('SO2'), findsOneWidget);
      expect(inPopup('23 µg/m³'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow in the popup at $size');
      await tester.tap(find.byKey(const Key('air_quality_popup_close')));
      await settle(tester);
      expect(find.byKey(const Key('air_quality_details_popup')), findsNothing, reason: '$size');
    }

    await tester.pumpWidget(cardHost(WidgetSize.medium, makeAir()));
    await settle(tester);
    await tester.tap(find.byKey(const Key('air_quality_card')));
    await settle(tester);
    expect(find.byKey(const Key('air_quality_details_popup')), findsOneWidget);
    await tester.fling(find.byKey(const Key('air_quality_details_popup')), const Offset(0, -300), 1000);
    await settle(tester);
    expect(find.byKey(const Key('air_quality_details_popup')), findsNothing, reason: 'swipe up closes');

    // With no touch it closes by itself after 12 s.
    await tester.tap(find.byKey(const Key('air_quality_card')));
    await settle(tester);
    await tester.pump(const Duration(seconds: 13));
    await settle(tester);
    expect(find.byKey(const Key('air_quality_details_popup')), findsNothing);
  });

  testWidgets('the outline and backdrop take the band colour when the air is worse than good', (tester) async {
    BoxDecoration decoration() => tester.widget<Container>(find.byKey(const Key('air_quality_card'))).decoration! as BoxDecoration;
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeAir(state: '5')));
      await settle(tester);
      expect(backdropOf(decoration()), kCardBackdropNeutral.withValues(alpha: 0.07), reason: 'good air keeps the plain card at $size');
      await tester.pumpWidget(cardHost(size, makeAir(state: '14')));
      await settle(tester);
      expect(backdropOf(decoration()), const Color(0xFFFACC15).withValues(alpha: 0.16), reason: 'yellow backdrop at $size');
      expect((decoration().border! as Border).top.color, const Color(0xFFFACC15).withValues(alpha: 0.42));
      await tester.pumpWidget(cardHost(size, makeAir(state: '100')));
      await settle(tester);
      expect(backdropOf(decoration()), const Color(0xFFFB7185).withValues(alpha: 0.16), reason: 'red backdrop at $size');
    }
    // An index is not graded, so it stays plain.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeAir(state: 'unknown', attrs: const {'air_quality_index': 80})));
    await settle(tester);
    expect(backdropOf(decoration()), kCardBackdropNeutral.withValues(alpha: 0.07));
    expect(airIsDegraded('particulate_matter_2_5', '9', unit), isFalse);
    expect(airIsDegraded('particulate_matter_2_5', '9.1', unit), isTrue);
    expect(airIsDegraded('air_quality_index', '300', ''), isFalse);
  });
}

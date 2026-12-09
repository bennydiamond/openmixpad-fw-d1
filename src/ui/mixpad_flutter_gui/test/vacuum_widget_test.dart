import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/vacuum_widget.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  // Not pumpAndSettle: in a test the font is wide, so the status line overflows and its marquee never stops.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  HaEntityState makeVacuum({String state = 'cleaning'}) {
    return HaEntityState(
      entityId: 'vacuum.test_vacuum',
      name: 'Robo',
      state: state,
      attributes: {
        'fan_speed': 'Turbo',
        'fan_speed_list': ['Quiet', 'Standard', 'Turbo'],
        'status': 'Stuck on rug',
        'cleaned_area': 1.32,
        'current_room': 'Kitchen',
      },
    );
  }

  Widget host(WidgetSize size, HaEntityState ent) {
    final page = PageConfig(
      id: 'p_vac',
      title: size == WidgetSize.large ? '' : 'Home',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: 'vacuum.test_vacuum', widgetType: 'vacuum', size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(
              pageConfig: page,
              haEntities: {'vacuum.test_vacuum': ent},
              haConnected: true,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('VacuumCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(host(size, makeVacuum()));
      await tester.pump();

      expect(find.byKey(const Key('vacuum_card')), findsOneWidget);
      if (size == WidgetSize.small) {
        expect(find.text(haWord('vacuum', 'cleaning')), findsOneWidget);
      } else {
        expect(find.text(haWord('vacuum', 'cleaning')), findsOneWidget);
        expect(find.text('Fan: Turbo'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('tapping VacuumCard opens a read-only popup with fan and status', (tester) async {
    await tester.pumpWidget(host(WidgetSize.medium, makeVacuum()));
    await tester.pump();

    await tester.tap(find.byKey(const Key('vacuum_card')));
    await settle(tester);

    expect(find.byKey(const Key('vacuum_details_popup')), findsOneWidget);
    expect(find.byKey(const Key('vacuum_popup_fan')), findsOneWidget);
    expect(find.byIcon(Icons.air), findsNothing);
    expect(
      tester.getTopLeft(find.byKey(const Key('vacuum_popup_fan'))).dy,
      lessThan(tester.getTopLeft(find.text(t('vacuum.cleaned_area'))).dy),
    );
    expect(find.text('Quiet'), findsOneWidget);
    expect(find.text('Stuck on rug'), findsOneWidget);
    expect(find.text(t('vacuum.cleaned_area')), findsOneWidget);
    expect(find.text('1.32'), findsOneWidget);
    expect(find.text('Kitchen'), findsOneWidget);

    await tester.tap(find.byKey(const Key('vacuum_popup_close')));
    await settle(tester);
    expect(find.byKey(const Key('vacuum_details_popup')), findsNothing);
  });

  testWidgets('a long popup title scrolls instead of being cut off', (tester) async {
    const longTitle = 'Downstairs robot vacuum with a very long friendly name';
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 170,
          height: 320,
          child: VacuumDetailsPopup(
            title: longTitle,
            entity: makeVacuum(),
            accentColor: Colors.white,
            hasCustomAccent: false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('vacuum_popup_title')), findsOneWidget);
    final first = tester.getTopLeft(find.text(longTitle)).dx;
    await tester.pump(const Duration(seconds: 2));
    expect(tester.getTopLeft(find.text(longTitle)).dx, lessThan(first), reason: 'the title should be moving');
    expect(tester.takeException(), isNull);
    // Leave no timer behind: the popup closes itself after 12 s of inactivity.
    await tester.pump(const Duration(seconds: 13));
  });

  test('vacuum status helpers map key states', () {
    expect(vacuumStatusLabel('docked'), haWord('vacuum', 'docked'));
    expect(vacuumStatusLabel('returning'), haWord('vacuum', 'returning')); // Home Assistant's own English
    expect(vacuumStatusLabel('error'), haWord('vacuum', 'error'));
    expect(vacuumStatusColor('docked'), const Color(0xFF94A3B8));
    expect(vacuumStatusColor('cleaning'), const Color(0xFF34D399));
    expect(vacuumStatusColor('returning'), const Color(0xFF38BDF8));
    expect(vacuumStatusColor('error'), const Color(0xFFFB7185));
    expect(vacuumStatusColor('paused'), const Color(0xFFFF9500));
    expect(vacuumStatusColor('idle'), const Color(0xFF64748B));
  });

  test('vacuumExtraAttributes keeps known scalar keys only', () {
    final out = vacuumExtraAttributes({
      'cleaning_time': 12,
      'cleaned_area': 1.5,
      'current_room': '  ',
      'filter_left': [1],
      'unknown_key': 'x',
    });
    expect(out.map((e) => '${e.key}=${e.value}').toList(), ['Cleaned area=1.5', 'Cleaning time=12']);
  });
}


import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/lawn_mower_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  HaEntityState makeMower({String state = 'mowing', Map<String, dynamic> attributes = const {}}) {
    return HaEntityState(
      entityId: 'lawn_mower.test_mower',
      name: 'Mowbot',
      state: state,
      attributes: attributes,
    );
  }

  Widget host(HaEntityState ent) {
    final page = PageConfig(
      id: 'p_mower',
      title: 'Garden',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: 'lawn_mower.test_mower', widgetType: 'lawn_mower', size: WidgetSize.medium)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(pageConfig: page, haEntities: {'lawn_mower.test_mower': ent}, haConnected: true),
          ),
        ),
      ),
    );
  }

  testWidgets('tap opens a popup with known extra attributes; without any, tap does nothing', (tester) async {
    await tester.pumpWidget(host(makeMower(attributes: {'mowed_area': 12.5, 'status': 'Edge cutting'})));
    await tester.pump();
    await tester.tap(find.byKey(const Key('lawn_mower_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('lawn_mower_details_popup')), findsOneWidget);
    expect(find.text(t('lawn_mower.mowed_area')), findsOneWidget);
    expect(find.text('12.5'), findsOneWidget);
    expect(find.text('Edge cutting'), findsOneWidget);
    await tester.tap(find.byKey(const Key('lawn_mower_popup_close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('lawn_mower_details_popup')), findsNothing);

    await tester.pumpWidget(host(makeMower()));
    await tester.pump();
    await tester.tap(find.byKey(const Key('lawn_mower_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('lawn_mower_details_popup')), findsNothing);
  });

  test('lawnMowerExtraAttributes keeps known scalar keys and status/error different from the state', () {
    final out = lawnMowerExtraAttributes({
      'mowing_time': 30,
      'mowed_area': 1.5,
      'current_zone': ' ',
      'next_start': [1],
      'status': 'mowing',
      'error': 'Blade stuck',
      'junk': 'x',
    }, 'mowing');
    expect(out.map((e) => '${e.key}=${e.value}').toList(), ['Mowed area=1.5', 'Mowing time=30', 'Error=Blade stuck']);
  });

  testWidgets('LawnMowerCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_mower',
        title: size == WidgetSize.large ? '' : 'Garden',
        layout: SlotLayout.widgets,
        slots: [
          SlotConfig(
            entityId: 'lawn_mower.test_mower',
            widgetType: 'lawn_mower',
            size: size,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 170,
                height: 320,
                child: TileSlotPage(
                  pageConfig: page,
                  haEntities: {'lawn_mower.test_mower': makeMower()},
                  haConnected: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('lawn_mower_card')), findsOneWidget);
      expect(find.text(haWord('lawn_mower', 'mowing')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  test('lawnMowerStatusLabel and lawnMowerStatusColor map key states', () {
    expect(lawnMowerStatusLabel('docked'), haWord('lawn_mower', 'docked'));
    expect(lawnMowerStatusLabel('mowing'), haWord('lawn_mower', 'mowing'));
    expect(lawnMowerStatusLabel('error'), haWord('lawn_mower', 'error'));
    expect(lawnMowerStatusColor('docked'), const Color(0xFF94A3B8));
    expect(lawnMowerStatusColor('mowing'), const Color(0xFF34D399));
    expect(lawnMowerStatusColor('paused'), const Color(0xFFFF9500));
    expect(lawnMowerStatusColor('returning'), const Color(0xFF38BDF8));
    expect(lawnMowerStatusColor('error'), const Color(0xFFFB7185));
  });
}

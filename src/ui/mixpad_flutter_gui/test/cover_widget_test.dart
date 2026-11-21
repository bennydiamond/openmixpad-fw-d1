import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/cover_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

void main() {
  HaEntityState makeCover({
    String deviceClass = 'garage',
    String state = 'open',
    int? position = 75,
    int? tilt,
  }) {
    return HaEntityState(
      entityId: 'cover.test_cover',
      name: 'Garage Door',
      state: state,
      deviceClass: deviceClass,
      attributes: {
        if (position != null) 'current_position': position,
        if (tilt != null) 'current_tilt_position': tilt,
      },
    );
  }

  testWidgets('CoverCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_cover',
        title: size == WidgetSize.large ? '' : 'Covers',
        layout: SlotLayout.widgets,
        slots: [
          SlotConfig(
            entityId: 'cover.test_cover',
            widgetType: 'cover',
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
                  haEntities: {'cover.test_cover': makeCover(tilt: 40)},
                  haConnected: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('cover_card')), findsOneWidget);
      expect(find.text('Open • 75%'), findsOneWidget);
      if (size != WidgetSize.small) {
        expect(find.text('Tilt 40%'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });

  test('coverIsHorizontal and coverFillFraction invert all covers', () {
    expect(coverIsHorizontal('curtain'), isTrue);
    expect(coverIsHorizontal('door'), isTrue);
    expect(coverIsHorizontal('gate'), isTrue);
    expect(coverIsHorizontal('garage'), isFalse);
    expect(coverIsHorizontal('blind'), isFalse);
    expect(coverIsHorizontal('shade'), isFalse);

    expect(coverFillFraction(0.81, 'curtain'), closeTo(0.19, 1e-6));
    expect(coverFillFraction(0.81, 'blind'), closeTo(0.19, 1e-6));
    expect(coverFillFraction(0.0, 'curtain'), closeTo(1.0, 1e-6));
    expect(coverFillFraction(1.0, 'blind'), closeTo(0.0, 1e-6));
  });
}

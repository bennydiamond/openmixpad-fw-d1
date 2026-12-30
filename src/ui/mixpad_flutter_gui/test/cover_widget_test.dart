import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/cover_widget.dart';
import 'package:mixpad_flutter_gui/widgets/dimmer_slider.dart';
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
      if (size == WidgetSize.small) {
        expect(find.text('75%'), findsOneWidget);
        expect(find.text('Open'), findsOneWidget);
      } else {
        if (size == WidgetSize.medium) {
          expect(find.text('75%'), findsOneWidget);
          expect(find.text('Open'), findsOneWidget);
        } else {
          expect(find.text('Open • 75%'), findsOneWidget);
        }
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

  testWidgets('single press toggles cover, long press opens popup with position & tilt, garage safety', (tester) async {
    final dispatched = <(String, Map<String, dynamic>)>[];
    final blinds = HaEntityState(
      entityId: 'cover.blinds',
      name: 'Blinds',
      state: 'open',
      deviceClass: 'blind',
      controllable: true,
      capabilities: const {'open', 'close', 'stop', 'set_position', 'set_tilt_position'},
      attributes: const {'current_position': 70, 'current_tilt_position': 30},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 212,
          height: 200,
          child: CoverCard(
            slot: SlotConfig(entityId: 'cover.blinds', widgetType: 'ha_control', size: WidgetSize.medium),
            entity: blinds,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: CoverControls.forHaEntity(blinds, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('cover_card_more_icon')), findsOneWidget);
    await tester.tap(find.byKey(const Key('cover_card')));
    expect(dispatched.last.$1, 'close_cover');

    await tester.longPress(find.byKey(const Key('cover_card')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cover_details_popup')), findsOneWidget);
    final posSlider = tester.widget<VerticalDimmerSlider>(find.byKey(const Key('cover_popup_position_slider')));
    expect(posSlider.style, DimmerSliderStyle.solid);

    await tester.fling(find.byKey(const Key('cover_popup_pageview')), const Offset(-120, 0), 800);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cover_popup_tilt_page')), findsOneWidget);
    final tiltSlider = tester.widget<VerticalDimmerSlider>(find.byKey(const Key('cover_popup_tilt_slider')));
    expect(tiltSlider.style, DimmerSliderStyle.slattedTilt);
    await tester.drag(find.byKey(const Key('cover_popup_tilt_slider')), const Offset(0, -40));
    await tester.pump();
    expect(dispatched.last.$1, 'set_cover_tilt_position');

    // Remote prev/next navigation cycles back to main page and then to tilt page.
    expect(PopupNavigation.handleStep(-1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cover_popup_main_page')), findsOneWidget);
    expect(PopupNavigation.handleStep(1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cover_popup_tilt_page')), findsOneWidget);
    await tester.pump(const Duration(seconds: 13));

    // Closed garage requires long-press to open inside popup; single-tap opens popup instead of blind-opening.
    dispatched.clear();
    final garage = HaEntityState(
      entityId: 'cover.garage',
      name: 'Garage',
      state: 'closed',
      deviceClass: 'garage',
      controllable: true,
      capabilities: const {'open', 'close'},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 212,
          height: 200,
          child: CoverCard(
            slot: SlotConfig(entityId: 'cover.garage', widgetType: 'ha_control', size: WidgetSize.medium),
            entity: garage,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: CoverControls.forHaEntity(garage, dispatch: (s, d) => dispatched.add((s, d))),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('cover_card')));
    await tester.pumpAndSettle();
    expect(dispatched, isEmpty);
    expect(find.byKey(const Key('cover_details_popup')), findsOneWidget);
    await tester.longPress(find.byKey(const Key('cover_popup_open_btn')));
    expect(dispatched.last.$1, 'open_cover');
    await tester.pump(const Duration(seconds: 13));
  });
}

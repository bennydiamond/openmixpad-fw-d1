import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/fan_widget.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  // The turning part around the fan icon (the page has other rotating things, so look only at this one).
  final spinner = find.ancestor(of: find.byKey(const Key('fan_icon')), matching: find.byType(Flow));

  // The angle the icon is drawn at, in turns, and how far it is from an earlier one (less than half a turn away).
  double turns(WidgetTester tester) {
    final m = tester.renderObject(find.byKey(const Key('fan_icon'))).getTransformTo(null);
    return math.atan2(m.entry(1, 0), m.entry(0, 0)) / (2 * math.pi);
  }

  double turnedSince(WidgetTester tester, double before) {
    final d = turns(tester) - before;
    return d - d.roundToDouble();
  }

  // A simple square standing in for the MDI fan path Home Assistant sends.
  const square = 'M4 4h16v16H4z';

  HaEntityState makeFan({String state = 'on', Map<String, dynamic> attrs = const {}, String iconSvg = square}) {
    return HaEntityState(
      entityId: 'fan.living_room',
      name: 'Living room fan',
      state: state,
      attributes: attrs,
      iconSvg: iconSvg,
    );
  }

  const full = {
    'percentage': 66,
    'percentage_step': 33.333333333333336,
    'preset_mode': 'auto',
    'oscillating': true,
    'direction': 'reverse',
  };

  Widget cardHost(WidgetSize size, HaEntityState ent) {
    final page = PageConfig(
      id: 'p_fan',
      title: size == WidgetSize.large ? '' : 'Air',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'fan', size: size)],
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
            child: FanDetailsPopup(
              title: 'Living room fan',
              entity: ent,
              accentColor: Colors.white,
              hasCustomAccent: false,
            ),
          ),
        ),
      );

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  test('what a fan reports, and what is made of it', () {
    expect(fanPercent({'percentage': 66}), 66);
    expect(fanPercent({'percentage': 66.4}), 66);
    expect(fanPercent({'percentage': '40'}), 40);
    expect(fanPercent({'percentage': 140}), 100);
    expect(fanPercent({'percentage': null}), isNull);
    expect(fanPercent({}), isNull);
    expect(fanPreset({'preset_mode': 'Sleep'}), 'Sleep');
    expect(fanPreset({'preset_mode': 'none'}), '');
    expect(fanPreset({'preset_mode': null}), '');

    // A fan with three speeds says which one; a fan with fine steps has no "of N".
    expect(fanSpeedText({'percentage': 66, 'percentage_step': 33.333333333333336}), 'Speed 2 of 3');
    expect(fanSpeedText({'percentage': 100, 'percentage_step': 33.333333333333336}), 'Speed 3 of 3');
    expect(fanSpeedText({'percentage': 33, 'percentage_step': 33.333333333333336}), 'Speed 1 of 3');
    expect(fanSpeedText({'percentage': 50, 'percentage_step': 25}), 'Speed 2 of 4');
    expect(fanSpeedText({'percentage': 50, 'percentage_step': 1}), '');
    expect(fanSpeedText({'percentage': 0, 'percentage_step': 25}), '');
    expect(fanSpeedText({'percentage': 50}), '');

    // The direction when the fan reports one, then oscillating when it is on.
    expect(fanModes(full).map((m) => m.label).toList(), [t('fan.reverse'), t('fan.oscillating')]);
    expect(fanModes({'oscillating': false, 'direction': 'forward'}).map((m) => m.label).toList(), [t('fan.forward')]);
    expect(fanModes({'oscillating': true, 'direction': 'forward'}).map((m) => m.label).toList(), [t('fan.forward'), t('fan.oscillating')]);
    expect(fanModes({'oscillating': true}).map((m) => m.label).toList(), [t('fan.oscillating')]);
    expect(fanModes({'percentage': 50}), isEmpty, reason: 'a fan that reports neither has no tags');
    expect(fanIsReverse({'direction': 'reverse'}), isTrue);
    expect(fanIsReverse({'direction': 'forward'}), isFalse);
    expect(fanIsReverse({}), isFalse);

    expect(fanHeadline('on', {'percentage': 66}), '66%');
    expect(fanHeadline('on', {'preset_mode': 'auto'}), 'Auto');
    expect(fanHeadline('on', {}), 'On');
    expect(fanHeadline('off', {'percentage': 66}), 'Off', reason: 'a fan that is off shows off, whatever it last said');
    expect(fanHeadline('unavailable', {}), t('state.unavailable'));
    expect(fanStatusColor('on'), const Color(0xFF22D3EE));
    expect(fanStatusColor('off'), const Color(0xFF64748B));
    expect(fanStatusIcon('on'), Icons.toys);
    expect(fanStatusIcon('off'), Icons.toys_outlined);
  });

  test('how fast the icon turns', () {
    expect(fanSpinPeriod({'percentage': 100}), const Duration(milliseconds: 500));
    expect(fanSpinPeriod({'percentage': 0}), const Duration(milliseconds: 2200));
    expect(fanSpinPeriod({'percentage': 50}), const Duration(milliseconds: 1350));
    expect(fanSpinPeriod({}), const Duration(milliseconds: 1400));
    expect(fanSpinPeriod({'percentage': 33}).inMilliseconds, greaterThan(fanSpinPeriod({'percentage': 66}).inMilliseconds));
  });

  testWidgets('the icon turns while the fan is on, faster at a higher speed, and stands still when it is off', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeFan(attrs: {'percentage': 100})));
      await tester.pump();
      final start = turns(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(turnedSince(tester, start).abs(), greaterThan(0.01), reason: 'turning at $size');
      expect(tester.takeException(), isNull);
    }

    // A faster fan has turned further in the same time.
    Future<double> after(int pct) async {
      await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(attrs: {'percentage': pct})));
      await tester.pump();
      final t0 = turns(tester);
      await tester.pump(const Duration(milliseconds: 200));
      return turnedSince(tester, t0);
    }

    expect(await after(100), greaterThan(await after(33)));

    // Off: no animation at all, so the screen can go quiet.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(state: 'off')));
    await tester.pump();
    expect(spinner, findsNothing);
    expect(find.byKey(const Key('fan_icon')), findsOneWidget);

    // Switching a fan off stops the animation; switching it on starts it again.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan()));
    await tester.pump();
    expect(spinner, findsOneWidget);
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(state: 'off')));
    await tester.pump();
    expect(spinner, findsNothing);
  });

  testWidgets('with no icon from Home Assistant the pinwheel turns instead; the popup turns too', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(iconSvg: '')));
    await tester.pump();
    expect(find.byIcon(Icons.toys), findsOneWidget);
    expect(spinner, findsOneWidget);

    await tester.pumpWidget(popupHost(makeFan(attrs: full)));
    await settle(tester);
    expect(spinner, findsOneWidget);
    await tester.pump(const Duration(seconds: 13));

    await tester.pumpWidget(popupHost(makeFan(state: 'off', attrs: full)));
    await settle(tester);
    expect(spinner, findsNothing);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('1u, 2u and 3u render a fan without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeFan(attrs: full)));
      await tester.pump();
      expect(find.byKey(const Key('fan_card')), findsOneWidget);
      expect(find.text('Living room fan'), findsOneWidget);
      expect(find.text('66%'), findsOneWidget);
      expect(find.byKey(const Key('fan_speed_bar')), findsNothing, reason: 'the cards have no bar: the tags take its place');
      if (size == WidgetSize.small) {
        expect(find.byKey(const Key('fan_card_preset')), findsNothing);
        expect(find.byKey(const Key('fan_card_tags')), findsNothing);
      } else {
        expect(find.text('Auto'), findsOneWidget, reason: 'the preset sits under the speed');
        expect(find.byKey(const Key('fan_card_tags')), findsOneWidget);
        expect(find.text(t('fan.reverse')), findsOneWidget);
        expect(find.text(t('fan.oscillating')), findsOneWidget);
      }
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });

  testWidgets('the direction tag is always there when reported, oscillating only when on; none when off or neither', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(attrs: const {'percentage': 33, 'direction': 'forward', 'oscillating': false})));
    await tester.pump();
    expect(find.text(t('fan.forward')), findsOneWidget);
    expect(find.text(t('fan.oscillating')), findsNothing);

    await tester.pumpWidget(cardHost(WidgetSize.large, makeFan(attrs: const {'percentage': 33, 'oscillating': true})));
    await tester.pump();
    expect(find.text(t('fan.oscillating')), findsOneWidget);
    expect(find.text(t('fan.forward')), findsNothing, reason: 'this fan reports no direction');

    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(attrs: const {'percentage': 33})));
    await tester.pump();
    expect(find.byKey(const Key('fan_card_tags')), findsNothing);

    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(state: 'off', attrs: full)));
    await tester.pump();
    expect(find.byKey(const Key('fan_card_tags')), findsNothing, reason: 'a fan that is off shows no tags');
    expect(tester.takeException(), isNull);
  });

  testWidgets('two tags are stacked and large: about 14 px on 3u and 11 px on 2u; one tag stays alone on its line', (tester) async {
    double fontOf(String label) => tester.widget<Text>(find.text(label)).style!.fontSize!;

    await tester.pumpWidget(cardHost(WidgetSize.large, makeFan(attrs: full)));
    await tester.pump();
    expect(fontOf(t('fan.reverse')), 14);
    expect(fontOf(t('fan.oscillating')), 14);
    expect(tester.getCenter(find.text(t('fan.oscillating'))).dy, greaterThan(tester.getCenter(find.text(t('fan.reverse'))).dy + 10),
        reason: 'one under the other');
    expect(tester.getSize(find.byKey(const Key('fan_card_tags'))).width, lessThanOrEqualTo(170));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(attrs: full)));
    await tester.pump();
    expect(fontOf(t('fan.reverse')), 11);
    expect(tester.getCenter(find.text(t('fan.oscillating'))).dy, greaterThan(tester.getCenter(find.text(t('fan.reverse'))).dy + 8));
    expect(tester.takeException(), isNull);

    // A single tag: no stacking, the same size.
    await tester.pumpWidget(cardHost(WidgetSize.large, makeFan(attrs: const {'percentage': 50, 'oscillating': true})));
    await tester.pump();
    expect(fontOf(t('fan.oscillating')), 14);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the turning icon does not repaint what is around it', (tester) async {
    final surroundings = _CountingPainter();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomPaint(
            painter: surroundings,
            child: LayoutBuilder(
              builder: (context, box) => const Center(
                child: FanIcon(iconSvgPath: square, state: 'on', attrs: {}, color: Colors.white, size: 40),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final start = turns(tester);
    final paints = surroundings.paints;

    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(turnedSince(tester, start), greaterThan(0.1));
    expect(surroundings.paints, paints);
  });

  testWidgets('a reversed fan turns the other way', (tester) async {
    Future<double> movedIn100ms(String direction) async {
      await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(attrs: {'percentage': 50, 'direction': direction})));
      await tester.pump();
      final before = turns(tester);
      await tester.pump(const Duration(milliseconds: 100));
      return turnedSince(tester, before);
    }

    expect(await movedIn100ms('forward'), greaterThan(0), reason: 'clockwise: the angle grows');
    expect(await movedIn100ms('reverse'), lessThan(0), reason: 'counter-clockwise: the angle shrinks');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fan that is off, one with only a preset, and one that is just on', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(state: 'off', attrs: const {'percentage': null})));
    await tester.pump();
    expect(find.text('Off'), findsOneWidget);
    expect(find.byKey(const Key('fan_speed_bar')), findsNothing);

    // Preset only: no speed, so the preset is the headline and is not repeated underneath.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(attrs: const {'preset_mode': 'auto'})));
    await tester.pump();
    expect(find.text('Auto'), findsOneWidget);
    expect(find.byKey(const Key('fan_card_preset')), findsNothing);

    await tester.pumpWidget(cardHost(WidgetSize.small, makeFan()));
    await tester.pump();
    expect(find.text('On'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the popup shows the speed, the preset and what is switched on', (tester) async {
    await tester.pumpWidget(popupHost(makeFan(attrs: full)));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_state')), findsNothing, reason: 'the speed already says the fan is on');
    expect(find.byKey(const Key('fan_popup_percent')), findsOneWidget);
    expect(find.text('66%'), findsOneWidget);
    expect(find.byKey(const Key('fan_speed_bar')), findsNothing, reason: 'no progress bar in the popup either');
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Speed 2 of 3'), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_preset')), findsOneWidget);
    expect(find.text(t('fan.oscillating')), findsOneWidget);
    expect(find.text(t('fan.reverse')), findsOneWidget);
    // Two tags are stacked and large, as on the 3u card.
    expect(tester.widget<Text>(find.text(t('fan.reverse'))).style!.fontSize, 13);
    expect(tester.getCenter(find.text(t('fan.oscillating'))).dy, greaterThan(tester.getCenter(find.text(t('fan.reverse'))).dy + 10));
    final box = tester.getSize(find.byKey(const Key('fan_popup_modes')));
    expect(box.width, lessThanOrEqualTo(170), reason: 'the pills never wider than the popup');
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));

    // No speed (a preset-only fan): the state is shown, since nothing else says it is on.
    await tester.pumpWidget(popupHost(makeFan(attrs: const {'preset_mode': 'auto'})));
    await settle(tester);
    expect(find.byKey(const Key('fan_popup_state')), findsOneWidget);
    expect(find.text('On'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));

    // Off: just the state, none of the details.
    await tester.pumpWidget(popupHost(makeFan(state: 'off', attrs: full)));
    await settle(tester);
    expect(find.text('Off'), findsOneWidget);
    expect(find.byKey(const Key('fan_popup_percent')), findsNothing);
    expect(find.byKey(const Key('fan_popup_preset')), findsNothing);
    expect(find.byKey(const Key('fan_popup_modes')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 13));
  });

  testWidgets('tapping a card opens the popup; swipe up and the close button close it', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeFan(attrs: full)));
    await tester.pump();
    for (final byButton in [false, true]) {
      await tester.tap(find.byKey(const Key('fan_card')));
      await settle(tester);
      expect(find.byKey(const Key('fan_details_popup')), findsOneWidget);
      if (byButton) {
        await tester.tap(find.byKey(const Key('fan_popup_close')));
      } else {
        await tester.fling(find.byKey(const Key('fan_details_popup')), const Offset(0, -300), 1500);
      }
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('fan_details_popup')), findsNothing, reason: byButton ? 'button' : 'swipe up');
    }
  });

  testWidgets('2u and 3u: speed, preset under it and both tags all sit in the card, in that order, unclipped', (tester) async {
    final variants = <String, Map<String, dynamic>>{
      'speed, preset, two tags': full,
      'a long preset name': {...full, 'preset_mode': 'Natural breeze with night sleep'},
      'speed, preset, one tag': {...full, 'direction': null},
    };
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      for (final v in variants.entries) {
        await tester.pumpWidget(cardHost(size, makeFan(attrs: v.value)));
        await tester.pump();
        final card = tester.getRect(find.byKey(const Key('fan_card')));
        final parts = [
          find.byKey(const Key('fan_icon')),
          find.byKey(const Key('fan_card_headline')),
          find.byKey(const Key('fan_card_preset')),
          find.byKey(const Key('fan_card_tags')),
        ];
        var previousBottom = card.top;
        for (final f in parts) {
          final r = tester.getRect(f);
          final why = '$size ${v.key}: ${f.describeMatch(Plurality.one)}';
          expect(r.top, greaterThanOrEqualTo(previousBottom - 0.5), reason: '$why starts below the one before');
          expect(card.contains(r.topLeft) && card.contains(r.bottomRight), isTrue, reason: '$why is inside the card');
          previousBottom = r.bottom;
        }
        // A long preset stays on one line.
        expect(tester.getSize(find.byKey(const Key('fan_card_preset'))).height, lessThan(24), reason: '${v.key} on one line');
        expect(tester.takeException(), isNull, reason: '$size ${v.key}');
      }
    }
  });

  test('how much of its power a fan runs at fills the backdrop', () {
    expect(fanFillFraction('on', {'percentage': 66}), closeTo(0.66, 1e-9));
    expect(fanFillFraction('on', {'percentage': 100}), 1);
    expect(fanFillFraction('on', {'percentage': 33}), closeTo(0.33, 1e-9));
    expect(fanFillFraction('on', {}), 0, reason: 'a fan with no speed (presets only) has no level to show');
    expect(fanFillFraction('on', {'percentage': 0}), 0);
    expect(fanFillFraction('off', {'percentage': 66}), 0, reason: 'off, whatever it last said');
    expect(fanFillFraction('unavailable', {'percentage': 66}), 0);
  });

  testWidgets('a fan with a speed fills the card as a dimmer does; one without, or off, has the plain card', (tester) async {
    CustomPaint backdrop() => tester.widget<CustomPaint>(find.byKey(const Key('fan_backdrop_paint')));
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeFan(attrs: full)));
      await tester.pump();
      expect(find.byKey(const Key('fan_backdrop_paint')), findsOneWidget, reason: '$size');
      expect(backdrop().painter.toString(), contains('_FanBackdropPainter'));
      // The value reads white over the fill (on 2u and 3u it is its own Text).
      if (size != WidgetSize.small) {
        expect(tester.widget<Text>(find.byKey(const Key('fan_card_headline'))).style!.color, Colors.white, reason: '$size');
      }
      expect(tester.takeException(), isNull);
    }
    for (final ent in [
      makeFan(state: 'off', attrs: full),
      makeFan(attrs: const {'preset_mode': 'auto'}),
      makeFan(attrs: const {}),
    ]) {
      await tester.pumpWidget(cardHost(WidgetSize.medium, ent));
      await tester.pump();
      expect(find.byKey(const Key('fan_backdrop_paint')), findsNothing, reason: '${ent.state} ${ent.attributes}');
    }
  });
}

class _CountingPainter extends CustomPainter {
  int paints = 0;

  @override
  void paint(Canvas canvas, Size size) => paints++;

  @override
  bool shouldRepaint(_CountingPainter oldDelegate) => false;
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/popup_controls.dart';

void main() {
  test('choices are listed with Off last and, for levels, the highest first', () {
    expect(orderChoices(['off', 'heat', 'cool', 'auto']), ['heat', 'cool', 'auto', 'off'], reason: 'off goes last, the rest keep their order');
    expect(orderChoices(['min', 'medium', 'high', 'max'], levels: true), ['max', 'high', 'medium', 'min']);
    expect(orderChoices(['on_low', 'on_high', 'auto_low', 'auto_high', 'off'], levels: true),
        ['auto_high', 'auto_low', 'on_high', 'on_low', 'off']);
    expect(orderChoices(['auto', '1', '2', '3', 'off'], levels: true), ['3', '2', '1', 'auto', 'off']);
    expect(orderChoices(['Off', 'a', 'None', 'b']), ['a', 'b', 'Off', 'None'], reason: 'off and none, however spelled, are last');
    expect(orderChoices(['eco', 'electric', 'off']), ['eco', 'electric', 'off']);
    expect(orderChoices(const []), isEmpty);
    expect(orderChoices(['only']), ['only']);
  });

  testWidgets('a text that is wider drawn than it measured still scrolls, instead of ending in an ellipsis', (tester) async {
    // The measure is told the text is tiny, as when a bare style measures narrower than the font the text is drawn in.
    MarqueeText.measureStyleHook = (s) => s.copyWith(fontSize: 1);
    addTearDown(() => MarqueeText.measureStyleHook = null);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 60,
            child: MarqueeText(text: 'Cleaned area and more', style: TextStyle(fontSize: 12)),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue, reason: 'it scrolls');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a text that fits stands still', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 300, child: MarqueeText(text: 'Hi', style: TextStyle(fontSize: 12))),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isFalse);
  });
}

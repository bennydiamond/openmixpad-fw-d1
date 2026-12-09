import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';

void main() {
  testWidgets('maxShrinkFactor scales down up to 20% to fit without scrolling', (tester) async {
    const text = 'Humidification';
    const baseStyle = TextStyle(fontSize: 20);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              final resolved = DefaultTextStyle.of(context).style.merge(baseStyle);
              final tp = TextPainter(
                text: TextSpan(text: text, style: resolved),
                maxLines: 1,
                textDirection: TextDirection.ltr,
              )..layout();
              return Center(
                child: SizedBox(
                  width: tp.width * 0.9,
                  child: const MarqueeText(
                    text: text,
                    style: baseStyle,
                    maxShrinkFactor: 0.8,
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(OverflowBox), findsNothing);
    final rendered = tester.widget<Text>(find.text(text));
    expect(rendered.style?.fontSize, lessThan(20.0));
    expect(rendered.style?.fontSize, greaterThanOrEqualTo(16.0));
  });

  testWidgets('maxShrinkFactor keeps base size and scrolls when >20% shrink is needed', (tester) async {
    const text = 'Very Long Localization Status String';
    const baseStyle = TextStyle(fontSize: 20);
    final minTp = TextPainter(
      text: TextSpan(text: text, style: baseStyle.copyWith(fontSize: 16)),
      maxLines: 1,
      textDirection: TextDirection.ltr,
    )..layout();
    // Even at 80% (16px), it cannot fit in half that width -> must scroll at base 20px.
    final boxWidth = minTp.width * 0.5;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: boxWidth,
              child: const MarqueeText(
                text: text,
                style: baseStyle,
                maxShrinkFactor: 0.8,
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(OverflowBox), findsOneWidget);
    final rendered = tester.widget<Text>(find.text(text));
    expect(rendered.style?.fontSize, 20.0);
  });

  testWidgets('long marquee string does not cap animation at 7500ms', (tester) async {
    final longText = 'Book the car in for its annual service and winter tyre change at the garage ' * 2;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 120,
              child: MarqueeText(
                text: longText,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Advance past 7500ms; at 36 px/s a >1000px overflow must still be scrolling
    // forward rather than having finished a capped 7500ms cycle.
    await tester.pump(const Duration(milliseconds: 5000));
    final t1 = tester.widget<Transform>(find.descendant(of: find.byType(OverflowBox), matching: find.byType(Transform)));
    await tester.pump(const Duration(milliseconds: 3000));
    final t2 = tester.widget<Transform>(find.descendant(of: find.byType(OverflowBox), matching: find.byType(Transform)));

    expect(t2.transform.getTranslation().x, lessThan(t1.transform.getTranslation().x));
  });
}

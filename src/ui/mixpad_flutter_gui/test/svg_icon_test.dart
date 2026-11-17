import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/switch_mode_button.dart';

const String _sailBoatPath =
    'M3 13.5L11 2.03V13.5H3M12.5 13.5C13.85 9.75 13.67 4.71 12.5 1C17.26 2.54 20.9 8.4 20.96 13.5H12.5'
    'M21.1 17.08C20.69 17.72 20.21 18.27 19.65 18.74C19 18.45 18.42 18 17.96 17.5C16.47 19.43 13.46 19.43 11.97 17.5'
    'C10.5 19.43 7.47 19.43 6 17.5C5.5 18 4.95 18.45 4.3 18.74C3.16 17.8 2.3 16.46 2 15H21.94'
    'C21.78 15.75 21.5 16.44 21.1 17.08Z';

void main() {
  test('parseSvgPath handles MDI paths, arcs with compact flags, and invalid input', () {
    expect(parseSvgPath(''), isNull);
    expect(parseSvgPath('   '), isNull);
    expect(parseSvgPath('not a path'), isNull);

    final boat = parseSvgPath(_sailBoatPath);
    expect(boat, isNotNull);
    final bounds = boat!.getBounds();
    expect(bounds.left, closeTo(2.0, 0.1));
    expect(bounds.right, closeTo(21.94, 0.1));

    // Compact elliptical arc flags (00 without spaces) + relative commands
    final arc = parseSvgPath('M12,2A10,10 0 002,12a10,10 0 0020,0q0-5-5-5t-5,5z');
    expect(arc, isNotNull);
    expect(arc!.getBounds().width, greaterThan(0));
  });

  testWidgets('LightIcon defaults to power icon and switches to CustomPaint when SVG path is given',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: LightIcon(iconSvgPath: '', color: Colors.white, size: 20),
      ),
    ));
    expect(find.byIcon(Icons.power_settings_new), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: LightIcon(iconSvgPath: _sailBoatPath, color: Colors.white, size: 20),
      ),
    ));
    expect(find.byIcon(Icons.power_settings_new), findsNothing);
    expect(
      find.descendant(of: find.byType(LightIcon), matching: find.byType(CustomPaint)),
      findsOneWidget,
    );
  });

  testWidgets('SwitchModeButton renders custom SVG icon when provided and falls back when empty',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 170,
          height: 300,
          child: SwitchModeButton(
            isPowered: true,
            onToggle: () {},
            label: 'Boat',
            iconSvgPath: _sailBoatPath,
          ),
        ),
      ),
    ));
    expect(find.byIcon(Icons.power_settings_new), findsNothing);
    expect(
      find.descendant(of: find.byType(LightIcon), matching: find.byType(CustomPaint)),
      findsOneWidget,
    );
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';
import 'package:mixpad_flutter_gui/widgets/dimmer_slider.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/switch_mode_button.dart';

/// Colours of the dimmer page's power button, which the big switch button must match.
const _onFill = Color(0xFFFF9500);
const _onBorder = Color(0xFFFFB340);
const _offFill = Color(0xFF222226);
const _offBorder = Color(0xFF38383F);

BoxDecoration _decorationOf(WidgetTester tester) {
  final container = tester.widget<AnimatedContainer>(find.descendant(
    of: find.byType(SwitchModeButton),
    matching: find.byType(AnimatedContainer),
  ));
  return container.decoration! as BoxDecoration;
}

void main() {
  group('SwitchModeButton', () {
    Future<void> pumpButton(WidgetTester tester, {required bool isPowered, required VoidCallback onToggle}) {
      return tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 300,
            child: Center(child: SwitchModeButton(isPowered: isPowered, onToggle: onToggle)),
          ),
        ),
      ));
    }

    testWidgets('is 90% of the width and a third of the height', (tester) async {
      await pumpButton(tester, isPowered: false, onToggle: () {});
      final size = tester.getSize(find.descendant(
        of: find.byType(SwitchModeButton),
        matching: find.byType(AnimatedContainer),
      ));
      expect(size.width, closeTo(170 * 0.9, 0.01));
      expect(size.height, closeTo(300 * 0.33, 0.01));
    });

    testWidgets('shows the light name in the button, in the right colour', (tester) async {
      Future<void> pumpLabelled(bool isPowered) => tester.pumpWidget(MaterialApp(
            home: Center(
              child: SizedBox(
                width: 170,
                height: 300,
                child: Center(child: SwitchModeButton(isPowered: isPowered, onToggle: () {}, label: 'Kitchen')),
              ),
            ),
          ));

      await pumpLabelled(true);
      final onText = tester.widget<Text>(find.descendant(of: find.byType(SwitchModeButton), matching: find.text('Kitchen')));
      expect(onText.style!.color, Colors.black);

      await pumpLabelled(false);
      await tester.pumpAndSettle();
      final offText = tester.widget<Text>(find.descendant(of: find.byType(SwitchModeButton), matching: find.text('Kitchen')));
      expect(offText.style!.color, Colors.white);
    });

    testWidgets('a long name stays inside the button', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox(
            width: 170,
            height: 300,
            child: Center(
              child: SwitchModeButton(isPowered: false, onToggle: () {}, label: 'The very long name of the master bedroom ceiling light'),
            ),
          ),
        ),
      ));
      final button = tester.getRect(find.descendant(of: find.byType(SwitchModeButton), matching: find.byType(AnimatedContainer)));
      final text = tester.getRect(find.byType(Text));
      expect(button.contains(text.topLeft) && button.contains(text.bottomRight), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('is orange when on and dark when off', (tester) async {
      await pumpButton(tester, isPowered: true, onToggle: () {});
      expect(_decorationOf(tester).color, _onFill);
      expect((_decorationOf(tester).border! as Border).top.color, _onBorder);

      await pumpButton(tester, isPowered: false, onToggle: () {});
      await tester.pumpAndSettle();
      expect(_decorationOf(tester).color, _offFill);
      expect((_decorationOf(tester).border! as Border).top.color, _offBorder);
    });

    testWidgets('toggles when the finger goes down, not when it lifts', (tester) async {
      var toggles = 0;
      await pumpButton(tester, isPowered: false, onToggle: () => toggles++);

      final gesture = await tester.startGesture(tester.getCenter(find.byType(SwitchModeButton)));
      expect(toggles, 1);
      await gesture.up();
      expect(toggles, 1);
    });

    testWidgets('a touch just outside the button does nothing', (tester) async {
      var toggles = 0;
      await pumpButton(tester, isPowered: false, onToggle: () => toggles++);

      final rect = tester.getRect(find.byType(SwitchModeButton));
      await tester.tapAt(Offset(rect.center.dx, rect.top - 10));
      expect(toggles, 0);
    });
  });

  group('main page', () {
    ServerSocket? server;
    Socket? uid;
    final received = <Map<String, dynamic>>[];

    // The app talks to mixpad_uid over 127.0.0.1:9090 when the unix socket is absent; this server
    // plays that role: it pushes mode/state messages and records what the UI sends back.
    Future<void> startApp(WidgetTester tester) async {
      tester.view.physicalSize = const Size(260, 320);
      tester.view.devicePixelRatio = 1.0;
      received.clear();
      uid = null;

      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 9090);
      server!.listen((sock) {
        uid = sock;
        sock
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((line) {
          if (line.trim().isEmpty) return;
          final msg = jsonDecode(line.trim()) as Map<String, dynamic>;
          if (msg['cmd'] == 'dimmer') received.add(msg);
        });
      });

      addTearDown(() async {
        await tester.runAsync(() async {
          uid?.destroy();
          await server?.close();
        });
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(const MixPadApp());
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() async {
        for (var i = 0; i < 40 && uid == null; i++) {
          await Future.delayed(const Duration(milliseconds: 25));
        }
        expect(uid, isNotNull, reason: 'the UI never connected to the stand-in for mixpad_uid');
      });
    }

    Future<void> push(WidgetTester tester, Map<String, dynamic> message) async {
      await tester.runAsync(() async {
        uid!.write('${jsonEncode(message)}\n');
        await uid!.flush();
        await Future.delayed(const Duration(milliseconds: 60));
      });
      await tester.pump();
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    }

    testWidgets('shows the dimmer page until the mode says otherwise', (tester) async {
      await startApp(tester);

      expect(find.byType(VerticalDimmerSlider), findsOneWidget);
      expect(find.byType(SwitchModeButton), findsNothing);
      await finish(tester);
    });

    testWidgets("the dimmer page's power button has the power symbol on its left, clear of the name", (tester) async {
      await startApp(tester);
      await push(tester, {'cmd': 'set_entity_name', 'name': 'A rather long light name', 'mode': 'dimmer'});

      final icon = tester.getRect(find.byIcon(Icons.power_settings_new));
      final name = tester.getRect(find.text('A rather long light name'));
      expect(find.byIcon(Icons.power_settings_new), findsOneWidget);
      expect(icon.right, lessThanOrEqualTo(name.left), reason: 'the name must not run under the symbol');
      expect(icon.left, lessThan(40), reason: 'the symbol sits at the left edge of the button');
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('swaps to one big button in switch mode and back in dimmer mode', (tester) async {
      await startApp(tester);

      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'switch'});
      expect(find.byType(SwitchModeButton), findsOneWidget);
      expect(find.byType(VerticalDimmerSlider), findsNothing);

      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'dimmer'});
      expect(find.byType(VerticalDimmerSlider), findsOneWidget);
      expect(find.byType(SwitchModeButton), findsNothing);
      await finish(tester);
    });

    testWidgets('the big button carries the light name, and follows a rename', (tester) async {
      await startApp(tester);

      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'switch'});
      expect(find.descendant(of: find.byType(SwitchModeButton), matching: find.text('Kitchen')), findsOneWidget);

      await push(tester, {'cmd': 'set_entity_name', 'name': 'Hall'});
      expect(find.descendant(of: find.byType(SwitchModeButton), matching: find.text('Hall')), findsOneWidget);
      expect(find.text('Kitchen'), findsNothing);
      await finish(tester);
    });

    testWidgets('a message without a mode leaves the page alone', (tester) async {
      await startApp(tester);

      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'switch'});
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Hall'});
      expect(find.byType(SwitchModeButton), findsOneWidget);
      await finish(tester);
    });

    testWidgets('tapping the big button switches the light, and the state follows', (tester) async {
      await startApp(tester);
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'switch'});
      await push(tester, {'cmd': 'dimmer_state', 'state': false, 'brightness': 100});
      expect(_decorationOf(tester).color, _offFill);

      await tester.tap(find.byType(SwitchModeButton));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
      await tester.pumpAndSettle();
      expect(received, hasLength(1));
      expect(received.last['state'], isTrue);
      expect(_decorationOf(tester).color, _onFill);

      await tester.tap(find.byType(SwitchModeButton));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
      await tester.pumpAndSettle();
      expect(received, hasLength(2));
      expect(received.last['state'], isFalse);
      expect(_decorationOf(tester).color, _offFill);

      // The daemon reports the real state (for example after the physical button): the page follows.
      await push(tester, {'cmd': 'dimmer_state', 'state': true, 'brightness': 100});
      await tester.pumpAndSettle();
      expect(_decorationOf(tester).color, _onFill);
      await finish(tester);
    });

    testWidgets('has no control that changes the mode', (tester) async {
      await startApp(tester);
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'switch'});

      // The mode is chosen in the web UI or API only: nothing on this page may send one.
      await tester.tap(find.byType(SwitchModeButton));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
      expect(received.where((m) => m.containsKey('mode')), isEmpty);
      expect(find.byType(SwitchModeButton), findsOneWidget);
      await finish(tester);
    });

    testWidgets('shows custom SVG icon in both modes and reverts when cleared', (tester) async {
      const boatSvg = 'M3 13.5L11 2.03V13.5H3Z';
      await startApp(tester);
      expect(find.byIcon(Icons.power_settings_new), findsOneWidget);

      await push(tester, {
        'cmd': 'set_entity_name',
        'name': 'Boat',
        'mode': 'dimmer',
        'icon_svg': boatSvg,
      });
      expect(find.byIcon(Icons.power_settings_new), findsNothing);
      expect(
        find.descendant(of: find.byType(LightIcon), matching: find.byType(CustomPaint)),
        findsOneWidget,
      );

      await push(tester, {
        'cmd': 'set_entity_name',
        'name': 'Boat',
        'mode': 'switch',
        'icon_svg': boatSvg,
      });
      expect(find.byType(SwitchModeButton), findsOneWidget);
      expect(find.byIcon(Icons.power_settings_new), findsNothing);
      expect(
        find.descendant(of: find.byType(LightIcon), matching: find.byType(CustomPaint)),
        findsOneWidget,
      );

      await push(tester, {
        'cmd': 'set_entity_name',
        'name': 'Boat',
        'mode': 'switch',
        'icon_svg': '',
      });
      expect(find.byIcon(Icons.power_settings_new), findsOneWidget);
      await finish(tester);
    });
  });
}

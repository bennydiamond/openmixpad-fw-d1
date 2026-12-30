import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/main.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/card_layout.dart';
import 'package:mixpad_flutter_gui/widgets/moment_format.dart';
import 'package:mixpad_flutter_gui/widgets/dimmer_slider.dart';
import 'package:mixpad_flutter_gui/widgets/media_player_widget.dart';
import 'package:mixpad_flutter_gui/widgets/svg_icon.dart';
import 'package:mixpad_flutter_gui/widgets/switch_mode_button.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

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

    testWidgets('has the layouts of a card when one is chosen, and is the plain button otherwise', (tester) async {
      Future<void> pumpCard(WidgetSize size, CardLayout layout, {String label = 'Kitchen', bool isPowered = true}) =>
          tester.pumpWidget(MaterialApp(
            home: Center(
              child: SizedBox(
                width: 162,
                height: const {WidgetSize.small: 91.0, WidgetSize.medium: 194.0, WidgetSize.large: 287.0}[size],
                child: CardLayoutScope(
                  layout: layout,
                  child: SwitchModeButton(isPowered: isPowered, onToggle: () {}, label: label, fillParent: true, size: size),
                ),
              ),
            ),
          ));

      for (final size in WidgetSize.values) {
        await pumpCard(size, CardLayout.automatic);
        expect(find.text('On'), findsNothing, reason: '$size');
        for (final layout in CardLayout.ofSize[size]!) {
          await pumpCard(size, layout);
          expect(find.text('Kitchen'), findsOneWidget, reason: '$size $layout');
          expect(tester.widget<Text>(find.text('On')).style!.color, Colors.black, reason: '$size $layout');
          await pumpCard(size, layout, label: 'The very long name of the master bedroom ceiling light', isPowered: false);
          expect(find.text('Off'), findsOneWidget, reason: '$size $layout');
          expect(tester.takeException(), isNull, reason: '$size $layout');
          await pumpCard(size, layout, label: '');
          expect(tester.takeException(), isNull, reason: '$size $layout without a name');
        }
      }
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

    testWidgets('toggles on tap release and ignores horizontal swipes', (tester) async {
      var toggles = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageView(
              children: [
                Center(child: SwitchModeButton(isPowered: false, onToggle: () => toggles++)),
                const SizedBox.expand(),
              ],
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(SwitchModeButton));
      final swipe = await tester.startGesture(center);
      expect(toggles, 0);
      await swipe.moveBy(const Offset(-120, 0));
      await swipe.up();
      await tester.pumpAndSettle();
      expect(toggles, 0);

      await pumpButton(tester, isPowered: false, onToggle: () => toggles++);
      final tap = await tester.startGesture(tester.getCenter(find.byType(SwitchModeButton)));
      expect(toggles, 0);
      await tap.up();
      await tester.pump();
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

    testWidgets('a press of the physical button shows the slider, and every press or touch keeps it up', (tester) async {
      await startApp(tester);
      final popup = find.byKey(const Key('dimmer_popup'));
      Future<void> button(String gesture, {int timeoutSec = 10}) =>
          push(tester, {'cmd': 'button_activity', 'gesture': gesture, 'timeout_sec': timeoutSec});
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'dimmer'});
      await push(tester, {'cmd': 'dimmer_state', 'state': true, 'brightness': 50});
      expect(popup, findsNothing);

      // It closes once the time given has passed since the last gesture.
      await button('press');
      expect(popup, findsOneWidget);
      await tester.pump(const Duration(seconds: 8));
      await button('single_click');
      await tester.pump(const Duration(seconds: 8));
      expect(popup, findsOneWidget, reason: 'the second gesture restarted the countdown');
      await tester.pump(const Duration(seconds: 3));
      expect(popup, findsNothing);

      // A touch restarts it too, with the time the button gave.
      await button('hold_start', timeoutSec: 20);
      await tester.pump(const Duration(seconds: 18));
      await tester.tap(find.descendant(of: popup, matching: find.byType(VerticalDimmerSlider)));
      await tester.pump(const Duration(seconds: 18));
      expect(popup, findsOneWidget, reason: 'the touch restarted the countdown');
      await tester.pump(const Duration(seconds: 3));
      expect(popup, findsNothing);

      // A finger resting on the slider keeps it open.
      await button('press', timeoutSec: 2);
      final finger = await tester.startGesture(
          tester.getCenter(find.descendant(of: popup, matching: find.byType(VerticalDimmerSlider))));
      await tester.pump(const Duration(seconds: 5));
      expect(popup, findsOneWidget);
      await finger.up();
      await tester.pump(const Duration(seconds: 3));
      expect(popup, findsNothing);

      // It comes up over whatever is on the screen: another popup (a route), or the settings drawer.
      final close = find.byKey(const Key('dimmer_popup_close'));
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(MaterialPageRoute<void>(builder: (_) => const ColoredBox(color: Colors.blue)));
      await tester.pumpAndSettle();
      await button('double_click');
      expect(close.hitTestable(), findsOneWidget);
      await tester.tap(close);
      await tester.pump();
      expect(popup, findsNothing);
      expect(navigator.canPop(), isTrue, reason: 'what was open is still there');
      navigator.pop();
      await tester.pumpAndSettle();
      await push(tester, {'cmd': 'settings_show'});
      await tester.pumpAndSettle();
      await button('press');
      await tester.pumpAndSettle();
      expect(close.hitTestable(), findsOneWidget);

      // Never over a dark screen, and it is there when the press wakes the screen.
      await push(tester, {'cmd': 'display_state', 'asleep': true, 'brightness_pct': 0, 'night_active': true});
      expect(popup, findsNothing);
      await push(tester, {'cmd': 'display_state', 'asleep': false, 'brightness_pct': 20, 'night_active': true});
      expect(popup, findsOneWidget);

      // The time to go back to page 0 does not cut a longer popup short.
      await push(tester, {'cmd': 'display_settings', 'auto_home_enabled': true, 'auto_home_timeout_sec': 3});
      await button('press');
      await tester.pump(const Duration(seconds: 8));
      expect(popup, findsOneWidget);
      await push(tester, {'cmd': 'display_settings', 'auto_home_enabled': false, 'auto_home_timeout_sec': 30});

      // Switch mode has no slider.
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'switch'});
      expect(popup, findsNothing);
      await button('press');
      expect(popup, findsNothing);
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

    testWidgets('speaks the language the daemon sends, and goes back to English', (tester) async {
      addTearDown(() {
        setStrings(const {});
        setUiLocale('en');
      });
      await startApp(tester);
      await push(tester, {
        'cmd': 'set_main_page',
        'main_page': {'id': 'page_0', 'title': '', 'layout': 'widgets', 'justify': 'top', 'slots': <Object>[]},
      });
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Light', 'mode': 'switch'});
      expect(find.text('Empty Page\nAdd widgets in Web UI'), findsOneWidget);

      await push(tester, {
        'cmd': 'set_strings',
        'language': 'fr',
        'strings': {'page.empty': 'Page vide\nAjoutez des widgets dans l\u2019interface web'},
      });
      expect(find.text('Empty Page\nAdd widgets in Web UI'), findsNothing);
      expect(find.text('Page vide\nAjoutez des widgets dans l\u2019interface web'), findsOneWidget);
      expect(uiLanguageCode, 'fr', reason: 'dates and weekdays follow the language too');

      // a table that lacks a key leaves that key in English; a message with no strings changes nothing
      await push(tester, {'cmd': 'set_strings', 'language': 'en', 'strings': <String, String>{}});
      expect(find.text('Empty Page\nAdd widgets in Web UI'), findsOneWidget);
      expect(uiLanguageCode, 'en');
      await push(tester, {'cmd': 'set_strings', 'language': 'fr'});
      expect(uiLanguageCode, 'en');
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

    testWidgets('page 0 is always main light, wraps infinitely like pacman, and follows live layout edits',
        (tester) async {
      await startApp(tester);
      // Page 0 starts on Main Light (VerticalDimmerSlider visible)
      expect(find.byType(VerticalDimmerSlider), findsOneWidget);

      // Push a 2-page custom layout (Page 0 = Main Light, Page 1 = Alpha, Page 2 = Beta)
      await push(tester, {
        'cmd': 'set_layout',
        'pages': [
          {'id': 'a', 'title': 'Alpha', 'layout': 'full_1', 'slots': []},
          {'id': 'b', 'title': 'Beta', 'layout': 'full_1', 'slots': []},
        ],
      });
      await tester.pumpAndSettle();
      expect(find.byType(VerticalDimmerSlider), findsOneWidget);

      // Pacman wrap: prev from Page 0 lands smoothly on last page (Beta)
      await push(tester, {'cmd': 'prev'});
      await tester.pumpAndSettle();
      expect(find.text('Beta'), findsOneWidget);

      // Next from last page (Beta) wraps smoothly back to Page 0 (Main Light)
      await push(tester, {'cmd': 'next'});
      await tester.pumpAndSettle();
      expect(find.byType(VerticalDimmerSlider), findsOneWidget);

      // Next from Page 0 goes to Alpha
      await push(tester, {'cmd': 'next'});
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);

      // Delete all extra pages live -> snaps back to Page 0 with only 1 page
      await push(tester, {'cmd': 'set_layout', 'pages': []});
      await tester.pumpAndSettle();
      expect(find.byType(VerticalDimmerSlider), findsOneWidget);
      expect(find.byType(TileSlotPage), findsNothing);

      // Push a page with sensor + control widgets in small + medium formats
      await push(tester, {
        'cmd': 'set_layout',
        'pages': [
          {
            'id': 'w1',
            'title': 'Room',
            'layout': 'widgets',
            'slots': [
              {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'medium', 'title': 'Lamp'},
              {'widget_type': 'ha_sensor', 'size': 'small', 'title': 'Temp'},
            ],
          },
        ],
      });
      await push(tester, {'cmd': 'next'});
      await tester.pumpAndSettle();
      expect(find.text('Room'), findsOneWidget);
      // A control widget is the device's own light, working like the main light tile: not an inert card.
      expect(find.byKey(const Key('compact_dimmer_tile')), findsOneWidget);
      expect(find.text(t('sensor.badge_control')), findsNothing);
      expect(find.text('Temp'), findsOneWidget);
      expect(find.text(t('sensor.chip_sensor')), findsOneWidget);

      // Page with no name omits the header and gives full height to widgets
      await push(tester, {
        'cmd': 'set_layout',
        'pages': [
          {
            'id': 'w2',
            'title': '',
            'layout': 'widgets',
            'slots': [
              {'widget_type': 'ha_sensor', 'size': 'large', 'title': 'Full Card'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();
      expect(find.text('Full Card'), findsOneWidget);
      final cardHeight = tester.getSize(find.ancestor(
        of: find.text('Full Card'),
        matching: find.byType(Container),
      ).first).height;
      expect(cardHeight, greaterThan(300));

      // Nameless widget does not render a default "Control"/"Sensor" title
      await push(tester, {
        'cmd': 'set_layout',
        'pages': [
          {
            'id': 'w3',
            'title': 'No Names',
            'layout': 'widgets',
            'slots': [
              {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'large', 'title': ''},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();
      // A large device light on an extra page is the full dimmer, and prints no default "Control" title.
      expect(find.byType(VerticalDimmerSlider), findsOneWidget);
      expect(find.text('Control'), findsNothing);

      // justify: split with two 1u widgets puts 1st at top and 2nd at bottom
      await push(tester, {
        'cmd': 'set_layout',
        'pages': [
          {
            'id': 'w4',
            'title': '',
            'layout': 'widgets',
            'justify': 'split',
            'slots': [
              {'widget_type': 'ha_sensor', 'size': 'small', 'title': 'TopOne'},
              {'widget_type': 'ha_sensor', 'size': 'small', 'title': 'BottomOne'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();
      final topY = tester.getTopLeft(find.text('TopOne')).dy;
      final botY = tester.getTopLeft(find.text('BottomOne')).dy;
      expect(botY - topY, greaterThan(170));

      // set_main_page in switch mode renders SwitchModeButton alongside extra widgets
      await push(tester, {'cmd': 'home'});
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'switch'});
      await push(tester, {
        'cmd': 'set_main_page',
        'main_page': {
          'id': 'page_0',
          'title': '',
          'layout': 'widgets',
          'justify': 'split',
          'slots': [
            {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'small', 'title': ''},
            {'widget_type': 'ha_sensor', 'size': 'small', 'title': 'Hall Temp'},
          ],
        },
      });
      await tester.pumpAndSettle();
      expect(find.byType(SwitchModeButton), findsOneWidget);
      expect(find.text('Hall Temp'), findsOneWidget);

      // Switching to dimmer mode keeps the same Page 0 layout and swaps to compact_dimmer_tile
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'dimmer'});
      await push(tester, {'cmd': 'dimmer_state', 'state': false, 'brightness': 60});
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('compact_dimmer_tile')), findsOneWidget);
      expect(find.text('Hall Temp'), findsOneWidget);
      expect(find.byType(VerticalDimmerSlider), findsNothing);

      // Page 0 is not special: it can hold any widgets, no local light at all, or several of them.
      Future<void> mainPage(List<Map<String, dynamic>> slots) async {
        await push(tester, {
          'cmd': 'set_main_page',
          'main_page': {'id': 'page_0', 'title': '', 'layout': 'widgets', 'justify': 'top', 'slots': slots},
        });
        await tester.pumpAndSettle();
      }

      // A lone large widget that is not the light is not the full-screen dimmer.
      await mainPage([
        {'widget_type': 'ha_sensor', 'size': 'large', 'title': 'Only Sensor'},
      ]);
      expect(find.text('Only Sensor'), findsOneWidget);
      expect(find.byType(VerticalDimmerSlider), findsNothing);
      expect(find.byKey(const Key('compact_dimmer_tile')), findsNothing);
      // No widget at all is fine too.
      await mainPage([]);
      expect(find.byType(VerticalDimmerSlider), findsNothing);
      expect(find.byKey(const Key('compact_dimmer_tile')), findsNothing);
      expect(tester.takeException(), isNull);
      // Two local lights, each its own tile.
      await mainPage([
        {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'medium', 'title': ''},
        {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'small', 'title': ''},
      ]);
      expect(find.byKey(const Key('compact_dimmer_tile')), findsNWidgets(2));
      // And back to the layout the rest of this test uses.
      await mainPage([
        {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'small', 'title': ''},
        {'widget_type': 'ha_sensor', 'size': 'small', 'title': 'Hall Temp'},
      ]);
      expect(find.byKey(const Key('compact_dimmer_tile')), findsOneWidget);

      // Long press opens the full 3u dimmer popup; Close dismisses it
      await tester.longPress(find.byKey(const Key('compact_dimmer_tile')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsOneWidget);
      expect(find.byType(VerticalDimmerSlider), findsOneWidget);

      await tester.tap(find.byKey(const Key('dimmer_popup_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsNothing);

      // Swipe from side closes dimmer popup
      await tester.longPress(find.byKey(const Key('compact_dimmer_tile')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsOneWidget);
      await tester.dragFrom(const Offset(10, 160), const Offset(60, 0));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsNothing);

      // Dimmer popup auto-closes after 6 seconds untouched
      await tester.longPress(find.byKey(const Key('compact_dimmer_tile')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsNothing);

      // At 1% ON, compact dimmer tile still shows 1% and an active orange fill + border
      await push(tester, {'cmd': 'dimmer_state', 'state': true, 'brightness': 1});
      await tester.pumpAndSettle();
      expect(find.text('1%'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('compact_dimmer_tile')),
          matching: find.byType(CustomPaint),
        ),
        findsWidgets,
      );

      // Single tap toggles power directly without opening the popup
      final beforeCmds = received.length;
      await tester.tap(find.byKey(const Key('compact_dimmer_tile')));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsNothing);
      expect(received.length, greaterThan(beforeCmds));
      expect(received.last['state'], isFalse);

      // Double tap when OFF turns ON to configured double_press_brightness (default 100%, or 75% when set)
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Kitchen', 'mode': 'dimmer', 'double_press_brightness': 75});
      await push(tester, {'cmd': 'dimmer_state', 'state': false, 'brightness': 40});
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('compact_dimmer_tile')));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const Key('compact_dimmer_tile')));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dimmer_popup')), findsNothing);
      expect(received.last['cmd'], equals('dimmer'));
      expect(received.last['brightness'], equals(75));

      // Live dimmer actual_level updates (e.g. during fade-out) drive the compact tile immediately
      await push(tester, {'cmd': 'dimmer_state', 'state': false, 'brightness': 80, 'actual_level': 0.50});
      await tester.pumpAndSettle();
      expect(find.text('50%'), findsOneWidget);
      await push(tester, {'cmd': 'dimmer_state', 'state': false, 'brightness': 80, 'actual_level': 0.0});
      await tester.pumpAndSettle();
      expect(find.text('Off'), findsOneWidget);

      // Long name in 2u format wraps cleanly without overflowing, in both modes
      await push(tester, {
        'cmd': 'set_main_page',
        'main_page': {
          'id': 'page_0',
          'title': '',
          'layout': 'widgets',
          'justify': 'top',
          'slots': [
            {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'medium', 'title': ''},
          ],
        },
      });
      await push(tester, {'cmd': 'set_entity_name', 'name': 'Master Bedroom Ceiling Light', 'mode': 'dimmer'});
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // 170 wide, less the page's margin (4) and the card's padding (8) on both sides.
      final dimmerTitle = find.descendant(
        of: find.byKey(const Key('compact_dimmer_tile')),
        matching: find.text('Master Bedroom Ceiling Light'),
      );
      expect(tester.getSize(dimmerTitle).width, greaterThan(120));

      await push(tester, {'cmd': 'set_entity_name', 'name': 'Master Bedroom Ceiling Light', 'mode': 'switch'});
      await tester.pumpAndSettle();
      expect(find.byType(SwitchModeButton), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Custom accent color applies to SwitchModeButton & compact_dimmer_tile with readable contrast
      await push(tester, {
        'cmd': 'set_main_page',
        'main_page': {
          'id': 'page_0',
          'title': '',
          'layout': 'widgets',
          'justify': 'top',
          'slots': [
            {'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'medium', 'title': '', 'accent': 'violet'},
          ],
        },
      });
      await push(tester, {'cmd': 'dimmer_state', 'state': true, 'brightness': 80});
      await tester.pumpAndSettle();
      final switchText = tester.widget<Text>(find.descendant(
        of: find.byType(SwitchModeButton),
        matching: find.text('Master Bedroom Ceiling Light'),
      ));
      expect(switchText.style?.color, equals(Colors.white));

      await push(tester, {'cmd': 'set_entity_name', 'name': 'Master Bedroom Ceiling Light', 'mode': 'dimmer'});
      await tester.pumpAndSettle();
      final dimmerText = tester.widget<Text>(find.descendant(
        of: find.byKey(const Key('compact_dimmer_tile')),
        matching: find.text('Master Bedroom Ceiling Light'),
      ));
      expect(dimmerText.style?.color, equals(Colors.white));

      // A widget preview: the draft is drawn offscreen and written as a PNG; nothing appears on the screen.
      final previewDir = Directory.systemTemp.createTempSync('mixpad_preview_test');
      addTearDown(() => previewDir.deleteSync(recursive: true));
      widgetPreviewPath = '${previewDir.path}/preview.png';
      final previewFile = File(widgetPreviewPath);
      Future<void> preview(Map<String, dynamic> slot) async {
        if (previewFile.existsSync()) previewFile.deleteSync();
        await push(tester, {'cmd': 'preview_widget', 'slot': slot});
        // The drawing and the file writes finish in real time, but their continuations run in the test's fake zone, which
        // only advances when pumped.
        for (var i = 0; i < 100 && !previewFile.existsSync(); i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump();
        }
      }

      void expectPng() {
        expect(previewFile.existsSync(), isTrue, reason: 'the preview picture was not written');
        final bytes = previewFile.readAsBytesSync();
        expect(bytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
        final header = ByteData.sublistView(bytes);
        expect(header.getUint32(16), 340, reason: 'width: the page width at 2x');
        expect(header.getUint32(20), 640, reason: 'height: the page height at 2x');
      }

      await preview({'widget_type': 'ha_sensor', 'size': 'medium', 'title': 'Draft', 'accent': 'sky'});
      expectPng();
      expect(find.text('Draft'), findsNothing, reason: 'a preview must not appear on the screen');
      expect(find.byKey(const Key('widget_preview')), findsNothing);

      // A light draft is drawn like the real light tile, and drawing it sends nothing to the dimmer.
      final cmdsBeforeLight = received.length;
      await preview({'entity_id': 'openmixpad.light', 'widget_type': 'local_control', 'size': 'small'});
      expectPng();
      expect(find.byKey(const Key('compact_dimmer_tile')), findsOneWidget, reason: 'only the saved tile is on the screen');
      expect(received.length, cmdsBeforeLight);

      // A clear removes the picture.
      await push(tester, {'cmd': 'preview_clear'});
      await tester.pump();
      expect(previewFile.existsSync(), isFalse);

      await finish(tester);
    });

    testWidgets('notification drawer shows active media button that opens local media popup', (tester) async {
      await startApp(tester);

      // When idle, the notification drawer does not show the media button.
      await tester.dragFrom(const Offset(130, 8), const Offset(0, 60));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('notif_media_player_btn')), findsNothing);

      // Push a playing media_state frame from mixpad_uid.
      await push(tester, {
        'cmd': 'media_state',
        'state': 'playing',
        'volume_pct': 60,
        'muted': false,
        'media_title': 'Morning Jazz',
        'media_artist': 'Miles',
      });
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('notif_media_player_btn'));
      expect(btn, findsOneWidget);
      expect(find.descendant(of: btn, matching: find.text('Morning Jazz')), findsOneWidget);
      expect(find.descendant(of: btn, matching: find.text('Miles')), findsOneWidget);

      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(find.byType(MediaPlayerDetailsPopup), findsOneWidget);

      await finish(tester);
    });
  });
}

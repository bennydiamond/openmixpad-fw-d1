import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';
import 'package:mixpad_flutter_gui/widgets/dimmer_slider.dart';

void main() {
  testWidgets('dragging slider while light is OFF previews level and turns ON only on release',
      (WidgetTester tester) async {
    tester.binding.window.physicalSizeTestValue = const Size(260, 320);
    tester.binding.window.devicePixelRatioTestValue = 1.0;

    ServerSocket? server;
    Socket? clientSock;
    final receivedCmds = <Map<String, dynamic>>[];

    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 9090);
    server.listen((sock) {
      clientSock = sock;
      sock
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) return;
        final msg = jsonDecode(trimmed) as Map<String, dynamic>;
        if (msg['cmd'] == 'dimmer') {
          receivedCmds.add(msg);
        }
      });
    });

    addTearDown(() async {
      await tester.runAsync(() async {
        clientSock?.destroy();
        await server?.close();
      });
      tester.binding.window.clearPhysicalSizeTestValue();
      tester.binding.window.clearDevicePixelRatioTestValue();
    });

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 100));

    // Seed initial state: light OFF at 100% brightness.
    await tester.runAsync(() async {
      for (var i = 0; i < 20 && clientSock == null; i++) {
        await Future.delayed(const Duration(milliseconds: 25));
      }
      expect(clientSock, isNotNull);
      clientSock!.write('${jsonEncode({'cmd': 'dimmer_state', 'state': false, 'brightness': 100})}\n');
      await clientSock!.flush();
      await Future.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('OFF'), findsOneWidget);

    // Press slider near top and drag down while holding finger down.
    final sliderBox = tester.getRect(find.byType(VerticalDimmerSlider));
    final gesture = await tester.startGesture(Offset(sliderBox.center.dx, sliderBox.top + 20));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveTo(Offset(sliderBox.center.dx, sliderBox.bottom - 50));
    await tester.pump(const Duration(milliseconds: 150));

    // Wait past the 100ms hardware debounce window while still holding down.
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 150)));
    await tester.pump();

    // Must still show OFF preview and must NOT have sent any dimmer commands yet.
    expect(find.textContaining('OFF · '), findsOneWidget);
    expect(receivedCmds, isEmpty);

    // Release finger: now a single brightness command should be sent to turn ON at target level.
    await gesture.up();
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
    await tester.pump();

    expect(find.textContaining('OFF'), findsNothing);
    expect(receivedCmds.length, 1);
    expect(receivedCmds.single.containsKey('state'), isFalse);
    final sentPct = receivedCmds.single['brightness'] as int;
    expect(sentPct, lessThan(40));
    expect(sentPct, greaterThanOrEqualTo(1));

    // Now that the light is ON, dragging updates hardware live before release.
    receivedCmds.clear();
    final gestureOn = await tester.startGesture(Offset(sliderBox.center.dx, sliderBox.bottom - 50));
    await tester.pump(const Duration(milliseconds: 20));
    await gestureOn.moveTo(Offset(sliderBox.center.dx, sliderBox.top + 40));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    await gestureOn.up();

    expect(receivedCmds, isNotEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}


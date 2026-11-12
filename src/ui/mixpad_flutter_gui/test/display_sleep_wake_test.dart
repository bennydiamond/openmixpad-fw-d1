import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';

void main() {
  testWidgets('asleep screen absorbs first wake tap without toggling dimmer, then allows normal taps',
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
        receivedCmds.add(jsonDecode(trimmed) as Map<String, dynamic>);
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

    await tester.runAsync(() async {
      for (var i = 0; i < 20 && clientSock == null; i++) {
        await Future.delayed(const Duration(milliseconds: 25));
      }
      expect(clientSock, isNotNull);
      clientSock!.write('${jsonEncode({'cmd': 'dimmer_state', 'state': false, 'brightness': 50})}\n');
      clientSock!.write('${jsonEncode({'cmd': 'display_state', 'asleep': true, 'brightness_pct': 0, 'night_active': true})}\n');
      await clientSock!.flush();
    });
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
      if (find.byKey(const Key('display_sleep_veil')).evaluate().isNotEmpty) break;
    }
    expect(find.byKey(const Key('display_sleep_veil')), findsOneWidget);

    // Tapping the power button while asleep must only send wake_display and NOT toggle dimmer.
    final offBtn = find.text('OFF');
    expect(offBtn, findsOneWidget);
    await tester.tap(offBtn, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));

    expect(receivedCmds.any((m) => m['cmd'] == 'wake_display'), isTrue, reason: 'cmds=$receivedCmds');
    expect(receivedCmds.any((m) => m['cmd'] == 'dimmer'), isFalse, reason: 'cmds=$receivedCmds');

    // Next tap after wake absorb window expires should toggle the dimmer ON.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('OFF'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));

    expect(receivedCmds.any((m) => m['cmd'] == 'dimmer' && m['state'] == true), isTrue, reason: 'cmds=$receivedCmds');
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';

/// The "BLE proxy:" line of the Quick Settings sheet, against a fake `mixpad_uid`: absent until the proxy's state is
/// known, then under the HA line, following the state.
void main() {
  testWidgets('the BLE proxy line appears with the first state and follows it', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(260, 320);
    tester.view.devicePixelRatio = 1.0;

    Socket? clientSock;
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 9090);
    server.listen((sock) {
      clientSock = sock;
      sock.listen((_) {});
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        clientSock?.destroy();
        await server.close();
      });
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Future<void> send(Map<String, dynamic> m) async {
      await tester.runAsync(() async {
        clientSock!.write('${jsonEncode(m)}\n');
        await clientSock!.flush();
        await Future.delayed(const Duration(milliseconds: 40));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    String lineText() => tester.widget<Text>(
          find.descendant(of: find.byKey(const Key('ble_proxy_text')), matching: find.byType(Text)).first,
        ).data!;

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() async {
      for (var i = 0; i < 50 && clientSock == null; i++) {
        await Future.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(clientSock, isNotNull, reason: 'the app connects to mixpad_uid');

    // Open Quick Settings.
    await tester.dragFrom(const Offset(130, 312), const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ha_status_text')), findsOneWidget);
    expect(find.byKey(const Key('ble_proxy_text')), findsNothing, reason: 'no line before mixpad_btd is heard');

    await send({'cmd': 'ble_proxy_status', 'state': 'off', 'ha_clients': 0, 'connections': 0, 'scan_failed': false});
    expect(find.byKey(const Key('ble_proxy_text')), findsOneWidget);
    expect(find.text('BLE proxy: '), findsOneWidget);
    expect(lineText(), 'Off');

    await send({'cmd': 'ble_proxy_status', 'state': 'running', 'ha_clients': 1, 'connections': 1, 'scan_failed': false});
    expect(lineText(), 'Scanning · 1 connected');
    expect(tester.takeException(), isNull, reason: 'the sheet still fits with the extra line');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';

/// The Wi-Fi setup in the real app, against a fake `mixpad_uid` (docs/architecture/wifi_recovery_and_provisioning.md, section 6):
/// the Wi-Fi page joins the page ring to the left of page 0 without touching page 0 or the page on screen, goes when the Wi-Fi
/// is back, the icon on page 0 of a device with no Wi-Fi, the buttons, and the notification drawer.
void main() {
  testWidgets('the Wi-Fi page, its icon, its buttons and the drawer row follow what the supervisor reports',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(260, 320);
    tester.view.devicePixelRatio = 1.0;

    Socket? clientSock;
    final received = <Map<String, dynamic>>[];
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 9090);
    server.listen((sock) {
      clientSock = sock;
      sock.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (line.trim().isNotEmpty) received.add(jsonDecode(line.trim()) as Map<String, dynamic>);
      });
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

    Map<String, dynamic> wifi(String mode, {bool page = true, bool configured = true, int nextProbe = -1, int hotspotIn = -1}) => {
          'cmd': 'wifi_setup',
          'mode': mode,
          'page': page,
          'configured': configured,
          'network': configured ? 'my-wifi-iot' : '',
          'ap_ssid': 'MixPad-D1-Recovery',
          'ap_ip': '10.201.126.1',
          'next_probe': nextProbe,
          'hotspot_in': hotspotIn,
        };

    // Lets a page change finish (the ring animates for a fraction of a second).
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // What the app told mixpad_uid last: real time has to pass for the socket's data to arrive.
    Future<int> reportedPage() async {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
      return received.lastWhere((m) => m['type'] == 'state')['page'] as int;
    }
    // Page 0 is the light: recognised by its name, whether it is on or off (a swipe that starts on its slider moves it).
    bool onPage0() => find.text('Living Room').evaluate().isNotEmpty;
    bool onWifiPage() => find.byKey(const Key('wifi_setup_page')).evaluate().isNotEmpty;
    bool hasBadge() => find.byKey(const Key('wifi_setup_badge')).evaluate().isNotEmpty;
    bool sent(String cmd) => received.any((m) => m['cmd'] == cmd);
    // The drawer is always built (parked off-screen above the display), so its row has texts too: look in the page only.
    Finder onPageText(String text) => find.descendant(of: find.byKey(const Key('wifi_setup_page')), matching: find.text(text));

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() async {
      for (var i = 0; i < 20 && clientSock == null; i++) {
        await Future.delayed(const Duration(milliseconds: 25));
      }
      expect(clientSock, isNotNull);
    });
    await send({'cmd': 'dimmer_state', 'state': false, 'brightness': 50});
    await send({'cmd': 'display_state', 'asleep': false, 'brightness_pct': 80, 'night_active': false});

    // 1. A connected device: page 0 only, no Wi-Fi page, no icon.
    expect(onPage0(), isTrue);
    expect(onWifiPage(), isFalse);
    expect(hasBadge(), isFalse);
    await send(wifi('sta', page: false));
    expect(onPage0(), isTrue, reason: 'a connected device shows nothing about the Wi-Fi');

    // 2. The network is lost for 30 s: the Wi-Fi page joins the ring, and page 0 stays on screen, untouched.
    await send(wifi('lost', hotspotIn: 150));
    expect(onPage0(), isTrue, reason: 'the Wi-Fi page appearing must not change the page on screen');
    expect(onWifiPage(), isFalse);
    expect(hasBadge(), isFalse, reason: 'a configured device whose router is down gets no icon');

    // 3. A person who knows swipes right from page 0 and finds it to the left of page 0.
    await tester.drag(find.byType(PageView), const Offset(160, 0));
    await settle();
    expect(onWifiPage(), isTrue, reason: 'swiping right from page 0 reaches the Wi-Fi page');
    expect(onPage0(), isFalse);
    expect(await reportedPage(), 1, reason: 'the Wi-Fi page is the ring page just after the layout pages');
    expect(onPageText('Not connected to my-wifi-iot'), findsOneWidget);
    expect(sent('wifi_setup_full'), isFalse);

    // 4. The full setup mode asks first, then sends the trigger.
    await tester.tap(find.byKey(const Key('wifi_set_up_now')));
    await tester.pump();
    expect(sent('wifi_setup_full'), isFalse, reason: 'the button only asks');
    await tester.tap(find.byKey(const Key('wifi_confirm_cancel')));
    await tester.pump();
    expect(sent('wifi_setup_full'), isFalse);
    await tester.tap(find.byKey(const Key('wifi_set_up_now')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('wifi_confirm_go')));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    expect(sent('wifi_setup_full'), isTrue);

    // 5. The silent hotspot: the page changes in place, and Try my Wi-Fi now sends its trigger.
    await send(wifi('silent_ap', nextProbe: 120));
    expect(onWifiPage(), isTrue);
    expect(onPageText('Setup hotspot open'), findsOneWidget);
    expect(sent('wifi_try_now'), isFalse);
    await tester.tap(find.byKey(const Key('wifi_try_now')));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    expect(sent('wifi_try_now'), isTrue);
    await tester.pump();
    expect(onPageText('Trying my-wifi-iot…'), findsOneWidget, reason: 'the page shows the try at once');
    await send(wifi('silent_ap', nextProbe: 100));
    expect(onPageText('Trying my-wifi-iot…'), findsOneWidget, reason: 'a report still saying hotspot does not undo it');
    await send(wifi('probe'));

    // 6. The Wi-Fi is back while the Wi-Fi page is showing: the UI goes to page 0.
    await send(wifi('sta', page: false));
    expect(onWifiPage(), isFalse);
    expect(onPage0(), isTrue, reason: 'the Wi-Fi page left while showing: back to page 0');
    expect(await reportedPage(), 0);

    // 7. Another page is on screen while the Wi-Fi page joins and leaves: it stays on screen.
    await send({
      'cmd': 'set_layout',
      'pages': [
        {'id': 'p1', 'title': 'P1', 'layout': 'widgets', 'slots': []},
      ],
    });
    await send({'cmd': 'set_page', 'page': 1});
    await tester.pump(const Duration(milliseconds: 400));
    expect(await reportedPage(), 1);
    await send(wifi('lost', hotspotIn: 100));
    expect(await reportedPage(), 1, reason: 'the Wi-Fi page joining must not move the page on screen');
    expect(onPage0(), isFalse);
    expect(onWifiPage(), isFalse);
    await send(wifi('sta', page: false));
    expect(await reportedPage(), 1, reason: 'the Wi-Fi page leaving must not move the page on screen');
    await send({'cmd': 'set_page', 'page': 0});
    await settle();
    expect(onPage0(), isTrue);

    // 8. A new or reset device: the icon on page 0, and a tap opens the Wi-Fi page.
    await send(wifi('silent_ap', configured: false));
    expect(hasBadge(), isTrue, reason: 'a device with no Wi-Fi shows the icon on page 0');
    expect(onPage0(), isTrue, reason: 'the icon overlays page 0 without replacing it');
    await tester.tap(find.byKey(const Key('wifi_setup_badge')));
    await settle();
    expect(onWifiPage(), isTrue);
    expect(onPageText('This device has no Wi-Fi yet'), findsOneWidget);
    expect(find.byKey(const Key('wifi_try_now')), findsNothing, reason: 'no network to try');
    expect(hasBadge(), isFalse, reason: 'the icon is for page 0 only');
    await send({'cmd': 'set_page', 'page': 0});
    await settle();

    // 9. The notification drawer: the Wi-Fi row takes the place of "No new alerts", with its buttons.
    await send({'cmd': 'notifications_show'});
    await settle();
    expect(find.byKey(const Key('notif_wifi_setup_row')), findsOneWidget);
    expect(find.textContaining('No new alerts'), findsNothing);
    await send(wifi('lost', hotspotIn: 100));
    expect(find.byKey(const Key('notif_wifi_set_up')), findsOneWidget);
    await send(wifi('silent_ap', nextProbe: 60));
    expect(find.byKey(const Key('notif_wifi_try_now')), findsOneWidget);
    expect(find.byKey(const Key('notif_wifi_set_up')), findsNothing);
    await send(wifi('sta', page: false));
    expect(find.byKey(const Key('notif_wifi_setup_row')), findsNothing);
    expect(find.textContaining('No new alerts'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

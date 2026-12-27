import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/models/wifi_setup.dart';
import 'package:mixpad_flutter_gui/widgets/wifi_setup_widgets.dart';

// The wifi_setup message of mixpad_uid, as wifi_failover.sh's state makes it.
Map<String, dynamic> msg(String mode, {bool page = true, bool configured = true, int nextProbe = -1, int hotspotIn = -1}) => {
      'cmd': 'wifi_setup',
      'mode': mode,
      'page': page,
      'configured': configured,
      'network': configured ? 'my-wifi-iot' : '',
      'ap_ssid': 'MixPad-D1-Recovery',
      'improv_name': 'Kitchen',
      'ap_ip': '10.201.126.1',
      'next_probe': nextProbe,
      'hotspot_in': hotspotIn,
    };

void main() {
  group('the model', () {
    test('reads the message', () {
      final s = WifiSetup.fromMessage(msg('silent_ap', nextProbe: 135));
      expect(s.known, isTrue);
      expect(s.mode, 'silent_ap');
      expect(s.page, isTrue);
      expect(s.network, 'my-wifi-iot');
      expect(s.nextProbe, 135);
      expect(s.hotspotIn, -1);
      expect(s.hotspotOpen, isTrue);
    });

    test('nothing heard: nothing shown', () {
      expect(WifiSetup.unknown.known, isFalse);
      expect(WifiSetup.unknown.page, isFalse);
      expect(WifiSetup.unknown.showSetupIcon, isFalse);
    });

    test('the icon is for a device with no Wi-Fi configured, not for one whose router is down', () {
      expect(WifiSetup.fromMessage(msg('silent_ap', configured: false)).showSetupIcon, isTrue);
      expect(WifiSetup.fromMessage(msg('silent_ap')).showSetupIcon, isFalse);
      expect(WifiSetup.fromMessage(msg('lost')).showSetupIcon, isFalse);
      expect(WifiSetup.fromMessage(msg('sta', page: false, configured: false)).showSetupIcon, isFalse);
    });

    test('equal messages are equal, so an unchanged state changes nothing', () {
      expect(WifiSetup.fromMessage(msg('lost')), WifiSetup.fromMessage(msg('lost')));
      expect(WifiSetup.fromMessage(msg('lost')), isNot(WifiSetup.fromMessage(msg('lost', hotspotIn: 90))));
    });

    test('countdowns', () {
      expect(wifiCountdown(135), '2:15');
      expect(wifiCountdown(5), '0:05');
      expect(wifiCountdown(-3), '0:00');
      final at = DateTime(2026, 11, 30, 12);
      expect(wifiSecondsLeft(135, at, at.add(const Duration(seconds: 20))), 115);
      expect(wifiSecondsLeft(10, at, at.add(const Duration(seconds: 60))), 0);
      expect(wifiSecondsLeft(-1, at, at), -1);
    });
  });

  group('the page ring', () {
    test('page 0, the layout pages, then the Wi-Fi page: just left of page 0 in the endless ring', () {
      const ring = WifiPageRing(layoutPages: 2, wifiPage: true);
      expect(ring.total, 4);
      expect(ring.wifiIndex, 3);
      expect(ring.isWifi(3), isTrue);
      expect(ring.isWifi(0), isFalse);
      expect(ring.isWifi(2), isFalse);
      // The page before page 0 in the ring is the last one: the Wi-Fi page.
      expect((0 - 1 + ring.total) % ring.total, ring.wifiIndex);
    });

    test('without the Wi-Fi page nothing changes', () {
      const ring = WifiPageRing(layoutPages: 2, wifiPage: false);
      expect(ring.total, 3);
      expect(ring.isWifi(3), isFalse);
    });

    test('adding or removing it never changes the page on screen', () {
      const without = WifiPageRing(layoutPages: 2, wifiPage: false);
      const withWifi = WifiPageRing(layoutPages: 2, wifiPage: true);
      for (var page = 0; page < without.total; page++) {
        expect(withWifi.keep(page, without), page, reason: 'page $page when the Wi-Fi page joins');
        expect(without.keep(page, withWifi), page, reason: 'page $page when the Wi-Fi page leaves');
      }
    });

    test('the Wi-Fi page showing when it goes: back to page 0', () {
      const without = WifiPageRing(layoutPages: 2, wifiPage: false);
      const withWifi = WifiPageRing(layoutPages: 2, wifiPage: true);
      expect(without.keep(3, withWifi), 0);
    });

    test('a device with no layout pages still gets the Wi-Fi page next to page 0', () {
      const ring = WifiPageRing(layoutPages: 0, wifiPage: true);
      expect(ring.total, 2);
      expect(ring.wifiIndex, 1);
    });
  });

  group('the widgets', () {
    final at = DateTime(2026, 11, 30, 12);

    Widget host(Widget child) => MaterialApp(home: Scaffold(backgroundColor: Colors.black, body: Center(child: child)));

    testWidgets('the page while the network is lost: the countdown to the hotspot, and Set up Wi-Fi now only', (tester) async {
      var now = at;
      await tester.pumpWidget(host(WifiSetupPage(
        setup: WifiSetup.fromMessage(msg('lost', hotspotIn: 150)),
        receivedAt: at,
        onSetUpFull: () {},
        onTryNow: () {},
        now: () => now,
      )));
      expect(find.text('Not connected to my-wifi-iot'), findsOneWidget);
      expect(find.text('The setup hotspot opens by itself in 2:30'), findsOneWidget);
      expect(find.byKey(const Key('wifi_set_up_now')), findsOneWidget);
      expect(find.byKey(const Key('wifi_try_now')), findsNothing);

      now = at.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('The setup hotspot opens by itself in 2:20'), findsOneWidget);
    });

    testWidgets('the page during the silent hotspot: how to set up, the next try, and both buttons', (tester) async {
      var tried = 0;
      await tester.pumpWidget(host(WifiSetupPage(
        setup: WifiSetup.fromMessage(msg('silent_ap', nextProbe: 135)),
        receivedAt: at,
        onSetUpFull: () {},
        onTryNow: () => tried++,
        now: () => at,
      )));
      expect(find.text('Setup hotspot open'), findsOneWidget);
      expect(find.text('Join the network MixPad-D1-Recovery'), findsOneWidget);
      expect(find.text('then open 10.201.126.1'), findsOneWidget);
      expect(find.text('or use Bluetooth: Kitchen'), findsOneWidget);
      expect(find.text('Next try of my-wifi-iot in 2:15'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wifi_try_now')));
      expect(tried, 1);
      expect(find.byKey(const Key('wifi_set_up_now')), findsNothing, reason: 'already on the hotspot: no full mode button');
    });

    testWidgets('a device connected to the hotspot: the try is paused, no countdown', (tester) async {
      final m = msg('silent_ap', nextProbe: 135)..['client'] = true;
      await tester.pumpWidget(host(WifiSetupPage(
        setup: WifiSetup.fromMessage(m),
        receivedAt: at,
        onSetUpFull: () {},
        onTryNow: () {},
        now: () => at,
      )));
      expect(find.text('Next try paused: a device is connected to the hotspot'), findsOneWidget);
      expect(find.textContaining('Next try of'), findsNothing);
    });

    testWidgets('a device with no Wi-Fi: says so, never offers to try a network', (tester) async {
      await tester.pumpWidget(host(WifiSetupPage(
        setup: WifiSetup.fromMessage(msg('silent_ap', configured: false)),
        receivedAt: at,
        onSetUpFull: () {},
        onTryNow: () {},
        now: () => at,
      )));
      expect(find.text('This device has no Wi-Fi yet'), findsOneWidget);
      expect(find.byKey(const Key('wifi_try_now')), findsNothing);
      expect(find.textContaining('Next try'), findsNothing);
    });

    testWidgets('a try of the network shows it, with no buttons', (tester) async {
      await tester.pumpWidget(host(WifiSetupPage(
        setup: WifiSetup.fromMessage(msg('probe')),
        receivedAt: at,
        onSetUpFull: () {},
        onTryNow: () {},
        now: () => at,
      )));
      expect(find.text('Trying my-wifi-iot…'), findsOneWidget);
      expect(find.byKey(const Key('wifi_trying_progress')), findsOneWidget);
      expect(find.byKey(const Key('wifi_set_up_now')), findsNothing);
      expect(find.byKey(const Key('wifi_try_now')), findsNothing);
    });

    testWidgets('the full setup mode asks first: Cancel does nothing, Set up sends it', (tester) async {
      var full = 0;
      await tester.pumpWidget(host(WifiSetupPage(
        setup: WifiSetup.fromMessage(msg('lost', hotspotIn: 100)),
        receivedAt: at,
        onSetUpFull: () => full++,
        onTryNow: () {},
        now: () => at,
      )));
      await tester.tap(find.byKey(const Key('wifi_set_up_now')));
      await tester.pump();
      expect(full, 0, reason: 'a tap on the button only asks');
      expect(find.textContaining('The screen shows the setup instructions'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wifi_confirm_cancel')));
      await tester.pump();
      expect(full, 0);
      expect(find.byKey(const Key('wifi_set_up_now')), findsOneWidget);

      await tester.tap(find.byKey(const Key('wifi_set_up_now')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('wifi_confirm_go')));
      await tester.pump();
      expect(full, 1);
    });

    testWidgets('the page fits its 170 x 320 box in every mode, with the confirmation open', (tester) async {
      for (final m in ['lost', 'silent_ap', 'probe', 'full_ap']) {
        for (final configured in [true, false]) {
          await tester.pumpWidget(host(WifiSetupPage(
            setup: WifiSetup.fromMessage(msg(m, configured: configured, nextProbe: 170, hotspotIn: 170)),
            receivedAt: at,
            onSetUpFull: () {},
            onTryNow: () {},
            now: () => at,
          )));
          expect(tester.takeException(), isNull, reason: '$m, configured=$configured');
          final open = find.byKey(const Key('wifi_set_up_now'));
          if (open.evaluate().isNotEmpty) {
            await tester.tap(open);
            await tester.pump();
            expect(tester.takeException(), isNull, reason: '$m, configured=$configured, confirming');
          }
        }
      }
    });

    testWidgets('the drawer row: state, countdown, and the two buttons; Set up Wi-Fi asks first', (tester) async {
      var full = 0, tried = 0, opened = 0;
      await tester.pumpWidget(host(SizedBox(
        width: 146,
        child: WifiSetupShadeRow(
          setup: WifiSetup.fromMessage(msg('silent_ap', nextProbe: 90)),
          receivedAt: at,
          onSetUpFull: () => full++,
          onTryNow: () => tried++,
          onOpenPage: () => opened++,
          now: () => at,
        ),
      )));
      expect(find.text('Setup hotspot open'), findsOneWidget);
      expect(find.text('Next try of my-wifi-iot in 1:30'), findsOneWidget);
      await tester.tap(find.byKey(const Key('notif_wifi_try_now')));
      expect(tried, 1);
      await tester.tap(find.byKey(const Key('notif_wifi_setup_open')));
      expect(opened, 1);
      expect(find.byKey(const Key('notif_wifi_set_up')), findsNothing);
      expect(full, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the drawer row while lost: Set up Wi-Fi asks first', (tester) async {
      var full = 0;
      await tester.pumpWidget(host(SizedBox(
        width: 146,
        child: WifiSetupShadeRow(
          setup: WifiSetup.fromMessage(msg('lost', hotspotIn: 60)),
          receivedAt: at,
          onSetUpFull: () => full++,
          onTryNow: () {},
          onOpenPage: () {},
          now: () => at,
        ),
      )));
      await tester.tap(find.byKey(const Key('notif_wifi_set_up')));
      await tester.pump();
      expect(full, 0);
      await tester.tap(find.byKey(const Key('wifi_confirm_go')));
      await tester.pump();
      expect(full, 1);
    });

    testWidgets('the drawer row names the network being tried, with a progress bar', (tester) async {
      await tester.pumpWidget(host(SizedBox(
        width: 146,
        child: WifiSetupShadeRow(
          setup: WifiSetup.fromMessage(msg('probe')),
          receivedAt: at,
          onSetUpFull: () {},
          onTryNow: () {},
          onOpenPage: () {},
          now: () => at,
        ),
      )));
      expect(find.byKey(const Key('notif_wifi_trying_progress')), findsOneWidget);
      expect(find.byKey(const Key('notif_wifi_try_now')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the drawer row while lost: Wi-Fi not connected, only Set up Wi-Fi', (tester) async {
      await tester.pumpWidget(host(SizedBox(
        width: 146,
        child: WifiSetupShadeRow(
          setup: WifiSetup.fromMessage(msg('lost', hotspotIn: 60)),
          receivedAt: at,
          onSetUpFull: () {},
          onTryNow: () {},
          onOpenPage: () {},
          now: () => at,
        ),
      )));
      expect(find.text('Wi-Fi not connected'), findsOneWidget);
      expect(find.byKey(const Key('notif_wifi_try_now')), findsNothing);
      expect(find.byKey(const Key('notif_wifi_set_up')), findsOneWidget);
    });

    testWidgets('the badge taps through', (tester) async {
      var taps = 0;
      await tester.pumpWidget(host(WifiSetupBadge(onTap: () => taps++)));
      await tester.tap(find.byKey(const Key('wifi_setup_badge')));
      expect(taps, 1);
    });

    testWidgets('BleImprovIdentifyOverlay shows star, label, and dismisses on tap', (tester) async {
      var dismissed = 0;
      await tester.pumpWidget(host(BleImprovIdentifyOverlay(name: 'Kitchen', onDismiss: () => dismissed++)));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('ble_improv_identify_overlay')), findsOneWidget);
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
      expect(find.text('Kitchen'), findsOneWidget);
      await tester.tap(find.byKey(const Key('ble_improv_identify_overlay')));
      expect(dismissed, 1);
      expect(tester.takeException(), isNull);
    });
  });
}

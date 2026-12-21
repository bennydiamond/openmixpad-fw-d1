import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/widgets/voice_overlay.dart';

void main() {
  testWidgets('asleep screen absorbs first wake tap without toggling dimmer, then allows normal taps',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(260, 320);
    tester.view.devicePixelRatio = 1.0;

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
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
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

    // Asleep, the page's animations are paused (from the frame after the veil), but not the voice overlay, which is
    // meant to take over a sleeping screen.
    await tester.pump();
    final offBtn = find.text('OFF');
    expect(offBtn, findsOneWidget);
    expect(TickerMode.of(tester.element(offBtn)), isFalse, reason: 'page animations paused while asleep');
    expect(TickerMode.of(tester.element(find.byType(VoiceReactiveOverlay))), isTrue);

    // Tapping the power button while asleep must only send wake_display and NOT toggle dimmer.
    await tester.tap(offBtn, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));

    expect(receivedCmds.any((m) => m['cmd'] == 'wake_display'), isTrue, reason: 'cmds=$receivedCmds');
    expect(receivedCmds.any((m) => m['cmd'] == 'dimmer'), isFalse, reason: 'cmds=$receivedCmds');
    await tester.pump(); // the frame after the veil went
    expect(TickerMode.of(tester.element(find.text('OFF'))), isTrue, reason: 'the wake tap lets the animations go on');

    // Next tap after wake absorb window expires should toggle the dimmer ON.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('OFF'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));

    expect(receivedCmds.any((m) => m['cmd'] == 'dimmer' && m['state'] == true), isTrue, reason: 'cmds=$receivedCmds');

    // Auto-return to main page: navigate to page 1, enable 2s auto-home, and verify it returns to page 0.
    await tester.runAsync(() async {
      clientSock!.write('${jsonEncode({
        'cmd': 'set_layout',
        'pages': [
          {'id': 'p1', 'title': 'P1', 'layout': 'widgets', 'slots': []},
        ],
      })}\n');
      await clientSock!.flush();
    });
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.runAsync(() async {
      clientSock!.write('${jsonEncode({'cmd': 'set_page', 'page': 1})}\n');
      clientSock!.write('${jsonEncode({'cmd': 'display_settings', 'auto_home_enabled': true, 'auto_home_timeout_sec': 2})}\n');
      await clientSock!.flush();
    });
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 25)));
    expect(receivedCmds.any((m) => m['type'] == 'state' && m['page'] == 1), isTrue, reason: 'cmds=$receivedCmds');

    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 25)));
    expect(
      receivedCmds.lastWhere((m) => m['type'] == 'state')['page'],
      equals(0),
      reason: 'cmds=$receivedCmds',
    );
    await tester.runAsync(() async {
      clientSock!.write('${jsonEncode({'cmd': 'display_settings', 'auto_home_enabled': false, 'auto_home_timeout_sec': 30})}\n');
      await clientSock!.flush();
    });
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 25)));
    await tester.pump();

    final zoomCalls = <Map<String, dynamic>>[];
    var framesShown = 0; // what the native side reports: frames the player has presented since it started
    var resets = 0;
    const videoChan = MethodChannel('org.mixpad/video');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(videoChan, (MethodCall call) async {
      if (call.method == 'setZoom') {
        final args = call.arguments;
        if (args is Map) {
          zoomCalls.add(Map<String, dynamic>.from(args));
          return args['zoomed'] == true;
        }
        zoomCalls.add({'zoomed': args == true, 'pan_x': 0});
        return args == true;
      }
      if (call.method == 'getTextureId') {
        return 7;
      }
      if (call.method == 'resetVideo') {
        resets++;
        framesShown = 0;
        return true;
      }
      if (call.method == 'getFrames') {
        return framesShown;
      }
      return null;
    });

    // Sending media_state with video_active=true pops up video_overlay at 1.0x full view.
    await tester.runAsync(() async {
      clientSock!.write('${jsonEncode({'cmd': 'media_state', 'video_active': true, 'volume_pct': 75, 'muted': false})}\n');
      await clientSock!.flush();
    });
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
      if (find.byKey(const Key('video_overlay')).evaluate().isNotEmpty) break;
    }
    expect(find.byKey(const Key('video_overlay')), findsOneWidget);
    expect(find.byKey(const Key('video_viewport_full')), findsOneWidget);
    expect(TickerMode.of(tester.element(find.byType(PageView).first)), isFalse, reason: 'the pages under the video stop animating');

    // Until the player has shown its first frame the picture is hidden behind a spinner (the buffer still holds the
    // last session's frame), and the buffer was blanked when the overlay opened.
    await tester.pump(const Duration(milliseconds: 250));
    expect(resets, greaterThanOrEqualTo(1));
    expect(find.text(t('main.connecting')), findsOneWidget);
    expect(find.byType(Texture), findsNothing);
    framesShown = 3;
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(Texture), findsOneWidget);
    expect(find.text(t('main.connecting')), findsNothing);

    // Single tap (or double tap) on the video feed enters zoomed mode centered via hardware RGA source crop.
    await tester.tapAt(const Offset(85, 160));
    await tester.pump(const Duration(milliseconds: 80));
    // A second tap within the initial 320ms zoom-in guard (double-tap to zoom in) stays zoomed in.
    await tester.tapAt(const Offset(85, 160));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('video_viewport_zoomed')), findsOneWidget);
    expect(zoomCalls.last['zoomed'], isTrue);
    expect(zoomCalls.last['pan_x'], equals(0));

    // A single tap while zoomed does NOT exit zoom mode.
    await tester.tapAt(const Offset(85, 160));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('video_viewport_zoomed')), findsOneWidget);

    // Dragging horizontally while zoomed pans the hardware crop window without dismissing or unzooming.
    await tester.dragFrom(const Offset(110, 160), const Offset(-34, 0));
    await tester.pump();
    expect(find.byKey(const Key('video_overlay')), findsOneWidget);
    expect(find.byKey(const Key('video_viewport_zoomed')), findsOneWidget);
    expect(zoomCalls.last['zoomed'], isTrue);
    expect((zoomCalls.last['pan_x'] as int), greaterThan(200));

    // Double-tapping while zoomed exits back to full view (1.0x) and resets pan_x to 0.
    await tester.tapAt(const Offset(85, 160));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(85, 160));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('video_viewport_full')), findsOneWidget);
    expect(zoomCalls.last['zoomed'], isFalse);
    expect(zoomCalls.last['pan_x'], equals(0));

    // Top-left video_zoom_btn toggles zoom in and out with a single tap.
    await tester.tap(find.byKey(const Key('video_zoom_btn')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('video_viewport_zoomed')), findsOneWidget);
    expect(zoomCalls.last['zoomed'], isTrue);

    await tester.tap(find.byKey(const Key('video_zoom_btn')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('video_viewport_full')), findsOneWidget);
    expect(zoomCalls.last['zoomed'], isFalse);

    // Horizontal swipe in full view does NOT dismiss the video overlay.
    await tester.fling(find.byKey(const Key('video_viewport_full')), const Offset(-100, 0), 800);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('video_overlay')), findsOneWidget);

    // A vertical swipe that starts away from the bottom edge does not close it either, up or down, zoomed or not.
    await tester.dragFrom(const Offset(85, 200), const Offset(0, -150));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.dragFrom(const Offset(85, 60), const Offset(0, 150));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('video_overlay')), findsOneWidget);
    expect(receivedCmds.any((m) => m['cmd'] == 'media_stop'), isFalse);

    // A swipe up from the bottom strip closes it and sends media_stop.
    await tester.flingFrom(const Offset(85, 310), const Offset(0, -200), 1200);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    expect(find.byKey(const Key('video_overlay')), findsNothing);
    expect(receivedCmds.any((m) => m['cmd'] == 'media_stop'), isTrue, reason: 'cmds=$receivedCmds');
    expect(framesShown, 0, reason: 'closing blanks the buffer');
    expect(TickerMode.of(tester.element(find.byType(PageView).first)), isTrue, reason: 'and go on once it has closed');

    // Back in: the player reports video again, and the close button (top right) is the other way out.
    receivedCmds.clear();
    await tester.runAsync(() async {
      clientSock!.write('${jsonEncode({'cmd': 'media_state', 'video_active': false, 'volume_pct': 75, 'muted': false})}\n');
      clientSock!.write('${jsonEncode({'cmd': 'media_state', 'video_active': true, 'volume_pct': 75, 'muted': false})}\n');
      await clientSock!.flush();
    });
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
      if (find.byKey(const Key('video_overlay')).evaluate().isNotEmpty) break;
    }
    expect(find.byKey(const Key('video_overlay')), findsOneWidget);
    // The old picture is not shown again while the new stream is still opening.
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(Texture), findsNothing);
    expect(find.text(t('main.connecting')), findsOneWidget);
    await tester.tap(find.byKey(const Key('video_close_btn')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    expect(find.byKey(const Key('video_overlay')), findsNothing);
    expect(receivedCmds.any((m) => m['cmd'] == 'media_stop'), isTrue, reason: 'cmds=$receivedCmds');

    // An opened popup also stops the pages under it; they go on as soon as it starts closing.
    final page = find.byType(PageView).first;
    Navigator.of(tester.element(page)).push(PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, __, ___) => const ColoredBox(color: Colors.black),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(TickerMode.of(tester.element(page)), isFalse, reason: 'a popup that has opened hides the pages');
    Navigator.of(tester.element(page)).pop();
    await tester.pump();
    await tester.pump();
    expect(TickerMode.of(tester.element(page)), isTrue, reason: 'a closing popup shows them again');
  });
}

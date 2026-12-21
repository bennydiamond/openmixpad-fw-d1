import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/video_state.dart';
import 'package:mixpad_flutter_gui/widgets/camera_widget.dart';
import 'package:mixpad_flutter_gui/widgets/snapshot_image.dart';
import 'package:mixpad_flutter_gui/widgets/moment_format.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  final now = DateTime(2026, 11, 22, 12, 0);
  setUpAll(() => setUiLocale('en'));

  HaEntityState makeCam({String id = 'camera.door', String state = 'streaming', String? picture}) {
    return HaEntityState(entityId: id, name: 'Front door', state: state, picturePath: picture);
  }

  Widget cardHost(WidgetSize size, HaEntityState ent, {bool unlisted = false}) {
    final page = PageConfig(
      id: 'p_cam',
      title: size == WidgetSize.large ? '' : 'Cameras',
      layout: SlotLayout.widgets,
      slots: [SlotConfig(entityId: ent.entityId, widgetType: 'camera', size: size)],
    );
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 170,
            height: 320,
            child: TileSlotPage(
              pageConfig: page,
              haEntities: unlisted ? const {} : {ent.entityId: ent},
              haConnected: true,
            ),
          ),
        ),
      ),
    );
  }

  // A real picture on disk (red left half, blue right half), as `mixpad_webd` would have written it.
  Future<String> makePng(WidgetTester tester, int w, int h) async {
    late String path;
    await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      canvas.drawRect(Rect.fromLTWH(0, 0, w / 2, h.toDouble()), Paint()..color = Colors.red);
      canvas.drawRect(Rect.fromLTWH(w / 2, 0, w / 2, h.toDouble()), Paint()..color = Colors.blue);
      final img = await rec.endRecording().toImage(w, h);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      final f = File('${Directory.systemTemp.path}/mixpad_cam_test_${w}x$h.png');
      await f.writeAsBytes(data!.buffer.asUint8List());
      path = f.path;
    });
    return path;
  }

  // The snapshot is read and decoded for real (outside the test's fake clock, so in runAsync); the viewer appears once it
  // has its size, and centres itself a frame later.
  Future<void> loaded(WidgetTester tester, {Finder? until}) async {
    final done = until ?? find.byKey(const Key('camera_viewer'));
    for (var i = 0; i < 25 && done.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 100));
  }

  // A drag in small steps, as a finger moves: the pan gesture needs to be recognised before it starts moving the view.
  Future<void> dragAcross(WidgetTester tester, double dx) async {
    final g = await tester.startGesture(tester.getCenter(find.byKey(const Key('camera_viewer'))));
    for (var i = 0; i < 20; i++) {
      await g.moveBy(Offset(dx / 20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pump(const Duration(milliseconds: 300));
  }

  InteractiveViewer viewer(WidgetTester tester) => tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
  double scaleOf(WidgetTester tester) => viewer(tester).transformationController!.value.getMaxScaleOnAxis();
  double shiftOf(WidgetTester tester) => viewer(tester).transformationController!.value.getTranslation().x;

  // pumpAndSettle would never return: the marquees animate for ever in the test font.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  test('what a camera or an image says it is doing', () {
    expect(cameraStatusLabel(makeCam(state: 'streaming'), now), haWord('camera', 'streaming'));
    expect(cameraStatusLabel(makeCam(state: 'idle'), now), haWord('camera', 'idle'));
    expect(cameraStatusLabel(makeCam(state: 'recording'), now), haWord('camera', 'recording'));
    expect(cameraStatusLabel(makeCam(state: 'unavailable'), now), t('state.offline'));
    expect(cameraStatusLabel(makeCam(state: 'unknown'), now), t('state.no_value'));
    // An image's state is when it last changed.
    final img = makeCam(id: 'image.map', state: '2026-11-22 11:55:00');
    expect(cameraStatusLabel(img, now), '5 minutes ago');
    expect(cameraStatusLabel(makeCam(id: 'image.map', state: 'unknown'), now), t('camera.no_image_yet'));
    expect(cameraStatusLabel(makeCam(id: 'image.map', state: 'garbage'), now), t('camera.image'));
    expect(cameraColor(makeCam(state: 'recording')), const Color(0xFFFB7185));
    expect(cameraColor(makeCam(state: 'streaming')), const Color(0xFF38BDF8));
    expect(cameraColor(makeCam(state: 'idle')), const Color(0xFF94A3B8));
    expect(cameraColor(makeCam(state: 'unavailable')), const Color(0xFF64748B));
  });

  testWidgets('1u shows a thumbnail or the icon, the name and what it is doing', (tester) async {
    await tester.pumpWidget(cardHost(WidgetSize.small, makeCam()));
    await settle(tester);
    expect(find.byKey(const Key('camera_card')), findsOneWidget);
    expect(find.byKey(const Key('camera_picture')), findsNothing, reason: 'no snapshot yet: the icon');
    expect(find.byKey(const Key('camera_icon')), findsOneWidget);
    expect(find.text('Front door'), findsOneWidget);
    expect(find.text(haWord('camera', 'streaming')), findsOneWidget);
    await tester.pumpWidget(cardHost(WidgetSize.small, makeCam(picture: '/tmp/mixpad_pictures/camera.door-a1.jpg')));
    await settle(tester);
    expect(find.byKey(const Key('camera_picture')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a card decodes the snapshot without resizing it on the CPU, and drops the previous one when the next arrives',
      (tester) async {
    tester.view.physicalSize = const Size(170, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final first = await makePng(tester, 640, 360);
    final second = await makePng(tester, 1280, 720);
    final picture = find.byKey(const Key('camera_picture'));
    ui.Image? shown() => tester.widget<RawImage>(picture).image;
    Future<void> decoded(ui.Image? before) async {
      for (var i = 0; i < 25 && (shown() == null || identical(shown(), before)); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
    }

    debugSnapshotDecodes.clear();
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(picture: first)));
    await settle(tester);
    await decoded(null);
    expect(debugSnapshotDecodes, hasLength(1), reason: 'one decode per snapshot');
    final box = tester.getSize(picture);
    final a = shown()!;
    // A 16:9 frame covering the card: the file's own 640x360 when half of it would not cover the card, else half of it.
    final half = box.width <= 320 && box.height <= 180 ? 2 : 1;
    printOnFailure('card box: $box');
    expect((a.width, a.height), (640 ~/ half, 360 ~/ half));

    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(picture: second)));
    await settle(tester);
    await decoded(a);
    final b = shown()!;
    // A rebuild with the same snapshot (another entity changed) decodes nothing.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(picture: second, state: 'idle')));
    await settle(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(debugSnapshotDecodes, hasLength(2), reason: 'the next snapshot is one more decode; a rebuild without one is none');
    expect(identical(a, b), isFalse);
    expect(a.debugDisposed, isTrue, reason: 'the previous snapshot is released, not kept in a cache');
    expect((b.width, b.height), (1280 ~/ (2 * half), 720 ~/ (2 * half)), reason: 'twice as big a file: one more halving');
    expect(PaintingBinding.instance.imageCache.currentSize, 0, reason: 'snapshots never enter the image cache');
  });

  testWidgets('the shared gradient backdrop is drawn where no picture covers it: the 1u card, and a larger card with no picture yet', (tester) async {
    BoxDecoration backdrop() => (tester.widget<Container>(find.byKey(const Key('camera_card'))).decoration! as BoxDecoration);
    for (final c in [
      (WidgetSize.small, makeCam(), true),
      (WidgetSize.small, makeCam(picture: '/tmp/mixpad_pictures/camera.door-a1.jpg'), true),
      (WidgetSize.medium, makeCam(), true),
      (WidgetSize.large, makeCam(picture: '/tmp/mixpad_pictures/camera.door-a1.jpg'), false),
    ]) {
      await tester.pumpWidget(cardHost(c.$1, c.$2));
      await settle(tester);
      expect(backdrop().gradient != null, c.$3, reason: '${c.$1} picture ${c.$2.picturePath}');
    }
  });

  testWidgets('2u and 3u fill the card with the snapshot, the name and status at the bottom', (tester) async {
    for (final size in [WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeCam(picture: '/tmp/mixpad_pictures/camera.door-a1.jpg')));
      await settle(tester);
      expect(find.byKey(const Key('camera_picture')), findsOneWidget, reason: '$size');
      expect(find.text('Front door'), findsOneWidget, reason: '$size');
      expect(find.text(haWord('camera', 'streaming')), findsOneWidget, reason: '$size');
      final card = tester.getRect(find.byKey(const Key('camera_card')));
      final name = tester.getCenter(find.byKey(const Key('camera_card_name')));
      expect(name.dy, greaterThan(card.center.dy), reason: 'the labels sit at the bottom of the card at $size');

      await tester.pumpWidget(cardHost(size, makeCam()));
      await settle(tester);
      expect(find.byKey(const Key('camera_icon')), findsOneWidget, reason: 'no snapshot: the icon at $size');
      expect(tester.takeException(), isNull, reason: 'no overflow at $size');
    }
  });

  testWidgets('an image entity says how long ago it changed; an unlisted one says it is not allowed', (tester) async {
    final recent = DateTime.now().subtract(const Duration(minutes: 5)).toUtc().toIso8601String();
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(id: 'image.map', state: recent)));
    await settle(tester);
    expect(find.text('5 minutes ago'), findsOneWidget);
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(), unlisted: true));
    await settle(tester);
    expect(find.text(t('card.not_in_allowlist')), findsOneWidget);
  });

  testWidgets('tapping the card opens the snapshot as a viewport; it closes with the button, a swipe up or after 12 s',
      (tester) async {
    final png = await makePng(tester, 640, 360);
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      await tester.pumpWidget(cardHost(size, makeCam(picture: png)));
      await settle(tester);
      await tester.tap(find.byKey(const Key('camera_card')));
      await settle(tester);
      await loaded(tester);
      expect(find.byKey(const Key('camera_details_popup')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('camera_popup_status')), findsOneWidget);
      expect(find.byKey(const Key('camera_viewer')), findsOneWidget, reason: 'the viewport at $size');
      expect(tester.takeException(), isNull, reason: 'no overflow in the popup at $size');
      await tester.tap(find.byKey(const Key('camera_popup_close')));
      await settle(tester);
      expect(find.byKey(const Key('camera_details_popup')), findsNothing, reason: '$size');
    }

    // A snapshot that cannot be read shows the icon, and a swipe up still closes the popup.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(picture: '/tmp/mixpad_pictures/missing.jpg')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    await loaded(tester);
    expect(find.byKey(const Key('camera_viewer')), findsNothing);
    expect(find.byKey(const Key('camera_icon')), findsNothing);
    expect(find.byKey(const Key('camera_details_popup')), findsOneWidget);
    await tester.fling(find.byKey(const Key('camera_details_popup')), const Offset(0, -300), 1000);
    await settle(tester);
    expect(find.byKey(const Key('camera_details_popup')), findsNothing, reason: 'swipe up closes');

    // With no touch it closes by itself after 12 s.
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam()));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    await tester.pump(const Duration(seconds: 13));
    await settle(tester);
    expect(find.byKey(const Key('camera_details_popup')), findsNothing, reason: 'closes by itself after 12 s');
  });

  testWidgets('the popup shows the snapshot at the full height; drag pans, double-tap zooms to 2x and back',
      (tester) async {
    // The popup fills the screen, so give the test the device's 170x320.
    tester.view.physicalSize = const Size(170, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final png = await makePng(tester, 640, 360);
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(picture: png)));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    await loaded(tester);

    // A 16:9 frame at the box's height is wider than the box: it starts on its middle, and the view can move.
    final box = tester.getRect(find.byKey(const Key('camera_viewer')));
    final picture = tester.getSize(
        find.descendant(of: find.byKey(const Key('camera_viewer')), matching: find.byKey(const Key('camera_picture'))));
    expect(picture.height, closeTo(box.height, 0.5), reason: 'scaled to the full height');
    expect(picture.width, greaterThan(box.width * 1.5), reason: 'wider than the screen: it can be panned');
    expect(scaleOf(tester), closeTo(1.0, 0.001));
    final home = shiftOf(tester);
    expect(home, closeTo(-(picture.width - box.width) / 2, 1.0), reason: 'it starts on the middle of the frame');

    await dragAcross(tester, 90);
    expect(shiftOf(tester), greaterThan(home + 30), reason: 'dragging right shows more of the left side');
    await dragAcross(tester, -400);
    expect(shiftOf(tester), closeTo(-(picture.width - box.width), 1.0), reason: 'it stops at the right edge');

    // Double-tap zooms in on the spot, double-tap again goes back to the middle at normal size.
    final at = box.center;
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(scaleOf(tester), closeTo(2.0, 0.01), reason: 'double-tap zooms to 2x');
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(scaleOf(tester), closeTo(1.0, 0.001), reason: 'double-tap again returns to normal');
    expect(shiftOf(tester), closeTo(home, 1.0), reason: 'and to the middle of the frame');

    // Swiping up closes the popup at normal size, but not while zoomed (the drag then moves the view).
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.fling(find.byKey(const Key('camera_viewer')), const Offset(0, -150), 1500);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('camera_details_popup')), findsOneWidget, reason: 'zoomed: the swipe pans');
    expect(scaleOf(tester), closeTo(2.0, 0.01), reason: 'and the view is still zoomed');
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(scaleOf(tester), closeTo(1.0, 0.001));
    await tester.fling(find.byKey(const Key('camera_viewer')), const Offset(0, -300), 1500);
    await settle(tester);
    expect(find.byKey(const Key('camera_details_popup')), findsNothing, reason: 'normal size: swipe up closes');
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a camera asks for its stream; an image has none', (tester) async {
    final asked = <String>[];
    cameraStreamRequester = asked.add;
    addTearDown(() => cameraStreamRequester = (id) {});

    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam()));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    expect(asked, ['camera.door'], reason: 'the stream is asked for at once, when the card is tapped');
    expect(find.text(t('camera.starting_video')), findsOneWidget);

    await tester.tap(find.byKey(const Key('camera_popup_close')));
    await settle(tester);
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(id: 'image.map', state: '2026-11-22 11:55:00')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    expect(asked, ['camera.door'], reason: 'an image has no stream to ask for');
    expect(find.text(t('camera.starting_video')), findsNothing);
    expect(find.byKey(const Key('camera_details_popup')), findsOneWidget, reason: 'the snapshot popup opens');
  });

  testWidgets('the popup says the video is starting, then shows the state if no video comes', (tester) async {
    cameraStreamRequester = (id) {};
    addTearDown(() => cameraStreamRequester = (id) {});
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam()));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    expect(find.byKey(const Key('camera_popup_status')), findsOneWidget);
    expect(find.text(t('camera.starting_video')), findsOneWidget);
    await tester.pump(const Duration(seconds: kCameraStreamWaitSeconds - 1));
    expect(find.text(t('camera.starting_video')), findsOneWidget, reason: 'still waiting just before the limit');
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(t('camera.starting_video')), findsNothing, reason: 'no video came: the snapshot stays');
    expect(find.descendant(of: find.byKey(const Key('camera_details_popup')), matching: find.text(haWord('camera', 'streaming'))), findsOneWidget);
    expect(find.byKey(const Key('camera_details_popup')), findsOneWidget);
  });

  testWidgets('the popup closes when the video player takes the screen', (tester) async {
    cameraStreamRequester = (id) {};
    addTearDown(() {
      cameraStreamRequester = (id) {};
      videoActiveNotifier.value = false;
    });
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam()));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    expect(find.byKey(const Key('camera_details_popup')), findsOneWidget);
    videoActiveNotifier.value = true;
    await settle(tester);
    expect(find.byKey(const Key('camera_details_popup')), findsNothing, reason: 'the video started: the popup is done');

    // An image popup has no video to wait for, so a video starting for another reason leaves it alone.
    videoActiveNotifier.value = false;
    await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(id: 'image.map', state: '2026-11-22 11:55:00')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('camera_card')));
    await settle(tester);
    videoActiveNotifier.value = true;
    await settle(tester);
    expect(find.byKey(const Key('camera_details_popup')), findsOneWidget);
  });

  testWidgets('tapping an offline or unknown camera does not open popup or request stream', (tester) async {
    final requested = <String>[];
    cameraStreamRequester = requested.add;
    addTearDown(() => cameraStreamRequester = (id) {});

    for (final state in ['unavailable', 'unknown', '']) {
      await tester.pumpWidget(cardHost(WidgetSize.medium, makeCam(state: state)));
      await settle(tester);
      expect(find.byIcon(Icons.info_outline), findsNothing, reason: 'state "$state"');
      await tester.tap(find.byKey(const Key('camera_card')));
      await settle(tester);
      expect(find.byKey(const Key('camera_details_popup')), findsNothing, reason: 'state "$state"');
      expect(requested, isEmpty, reason: 'state "$state"');
    }
  });
}

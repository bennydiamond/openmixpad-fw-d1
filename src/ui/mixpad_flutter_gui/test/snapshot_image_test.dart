import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/widgets/snapshot_image.dart';

void main() {
  test('decode sizes are the picture\'s own, or the 1/2, 1/4 or 1/8 of it that libjpeg-turbo decodes to directly', () {
    final cover = coverDecodeSize(640, 360, 170, 150);
    expect((cover.width, cover.height), (320, 180), reason: 'half still covers 170x150; a quarter would not');
    final eighth = coverDecodeSize(1280, 720, 100, 60);
    expect((eighth.width, eighth.height), (160, 90), reason: 'never below 1/8');
    final odd = coverDecodeSize(641, 361, 100, 60);
    expect((odd.width, odd.height), (161, 91), reason: 'rounded up, as libjpeg-turbo does');
    final contain = containDecodeSize(1280, 720, 640, 640);
    expect((contain.width, contain.height), (640, 360));
    final portrait = containDecodeSize(720, 1280, 640, 640);
    expect((portrait.width, portrait.height), (360, 640));
    for (final s in [
      coverDecodeSize(640, 360, 332, 187), // half would not cover: the GPU scales the full size down
      containDecodeSize(1000, 562, 640, 640), // half would not fill the box
      coverDecodeSize(100, 50, 170, 150), // smaller than the box
      containDecodeSize(640, 360, 640, 640), // already fits
      coverDecodeSize(640, 360, double.infinity, 150), // box not known
      coverDecodeSize(640, 360, 0, 0),
    ]) {
      expect((s.width, s.height), (null, null), reason: 'decoded at its own size');
    }
  });

  testWidgets('the loader keeps the last good picture when a newer file cannot be read', (tester) async {
    late String path;
    await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 64, 32), Paint()..color = Colors.green);
      final img = await rec.endRecording().toImage(64, 32);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      final f = File('${Directory.systemTemp.path}/mixpad_snapshot_loader_test.png');
      await f.writeAsBytes(data!.buffer.asUint8List());
      path = f.path;
    });
    var changes = 0;
    final loader = SnapshotLoader(() => changes++);
    addTearDown(loader.dispose);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 25 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
    }

    loader.load(path, 1, (w, h) => const ui.TargetImageSize(width: 32, height: 16));
    await until(() => loader.image != null);
    final first = loader.image!;
    expect((first.width, first.height), (32, 16));
    loader.load(path, 1, (w, h) => const ui.TargetImageSize());
    expect(identical(loader.image, first), isTrue, reason: 'same file and size key: nothing to do');

    loader.load('${Directory.systemTemp.path}/mixpad_snapshot_missing.jpg', 1, (w, h) => const ui.TargetImageSize());
    final before = changes;
    await until(() => changes > before);
    expect(identical(loader.image, first), isTrue, reason: 'a file webd already replaced leaves the picture on show');
    expect(loader.failed, isFalse);
    expect(first.debugDisposed, isFalse);
  });
}

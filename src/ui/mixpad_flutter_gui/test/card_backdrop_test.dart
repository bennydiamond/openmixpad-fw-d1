import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/widgets/card_backdrop.dart';
import 'package:mixpad_flutter_gui/widgets/light_widget.dart';

void main() {
  const size = Size(100, 60);
  const fill = Color(0xFF00FF00);

  void paint(Canvas canvas, {bool horizontal = true, bool fromTop = false}) => paintProportionalBackdrop(
        canvas,
        size,
        isActive: true,
        fillFraction: 0.5,
        fillColor: fill,
        borderColor: Colors.white,
        horizontal: horizontal,
        fromTop: fromTop,
      );

  test('the proportional fill uses no rounded clip', () {
    expect(paint, isNot(paints..clipRRect()));
    expect(paint, paints..clipRect(rect: const Rect.fromLTWH(0, 0, 50, 60)));
  });

  test('the brightness of a light card uses no rounded clip', () {
    void card(Canvas canvas) =>
        const RemoteLightBackdropPainter(isPowered: true, fillFraction: 0.5, tintColor: fill).paint(canvas, size);
    expect(card, isNot(paints..clipRRect()));
    expect(card, paints..clipRect(rect: const Rect.fromLTWH(0, 30, 100, 30)));
  });

  testWidgets('the proportional fill covers its part of the card and stays inside the corners', (tester) async {
    Future<int Function(int, int, int)> render({bool horizontal = true, bool fromTop = false}) async {
      final recorder = ui.PictureRecorder();
      paint(Canvas(recorder), horizontal: horizontal, fromTop: fromTop);
      final image = await recorder.endRecording().toImage(100, 60);
      final data = (await image.toByteData())!;
      image.dispose();
      return (int x, int y, int channel) => data.getUint8((y * 100 + x) * 4 + channel);
    }

    await tester.runAsync(() async {
      const green = 1, alpha = 3;
      final left = await render();
      expect(left(40, 30, green), greaterThan(left(60, 30, green) + 40));
      expect(left(0, 0, alpha), 0, reason: 'outside the rounded corner');
      final bottom = await render(horizontal: false);
      expect(bottom(50, 40, green), greaterThan(bottom(50, 20, green) + 40));
      final top = await render(horizontal: false, fromTop: true);
      expect(top(50, 20, green), greaterThan(top(50, 40, green) + 40));
    });
  });
}

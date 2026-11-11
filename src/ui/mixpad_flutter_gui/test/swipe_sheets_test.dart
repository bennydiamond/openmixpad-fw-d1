import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';

void main() {
  testWidgets('swipe up opens Quick Settings and swipe down closes it', (WidgetTester tester) async {
    tester.binding.window.physicalSizeTestValue = const Size(260, 320);
    tester.binding.window.devicePixelRatioTestValue = 1.0;
    addTearDown(() {
      tester.binding.window.clearPhysicalSizeTestValue();
      tester.binding.window.clearDevicePixelRatioTestValue();
    });

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 50));

    // Bottom sheet starts off-screen (bottom: -320).
    expect(tester.getTopLeft(find.text('Quick Settings')).dy, greaterThan(320));

    // Swipe up from bottom edge (y = 312 -> 262) to open Quick Settings.
    await tester.dragFrom(const Offset(130, 312), const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Quick Settings')).dy, lessThan(40));

    // Swipe down anywhere on Quick Settings (y = 100 -> 180) to dismiss it.
    await tester.dragFrom(const Offset(130, 100), const Offset(0, 80));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Quick Settings')).dy, greaterThan(320));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('swipe down opens Notifications and swipe up closes it', (WidgetTester tester) async {
    tester.binding.window.physicalSizeTestValue = const Size(260, 320);
    tester.binding.window.devicePixelRatioTestValue = 1.0;
    addTearDown(() {
      tester.binding.window.clearPhysicalSizeTestValue();
      tester.binding.window.clearDevicePixelRatioTestValue();
    });

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 50));

    // Top shade starts off-screen (top: -320).
    expect(tester.getBottomLeft(find.text('Notifications')).dy, lessThan(0));

    // Swipe down from top edge (y = 8 -> 68) to open Notifications.
    await tester.dragFrom(const Offset(130, 8), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('Notifications')).dy, greaterThan(0));

    // Swipe up anywhere on Notifications (y = 200 -> 120) to dismiss it.
    await tester.dragFrom(const Offset(130, 200), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('Notifications')).dy, lessThan(0));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}

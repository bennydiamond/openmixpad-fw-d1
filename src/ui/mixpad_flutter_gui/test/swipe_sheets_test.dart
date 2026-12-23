import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/main.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

void main() {
  testWidgets('swipe up opens Quick Settings and swipe down closes it', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(260, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 50));

    // Bottom sheet starts off-screen (bottom: -320).
    expect(tester.getTopLeft(find.text(t('main.quick_settings'))).dy, greaterThan(320));
    bool sheetTicks() => TickerMode.of(tester.element(find.text(t('main.quick_settings'))));
    expect(sheetTicks(), isFalse, reason: 'a closed sheet does not animate');

    // Swipe up from bottom edge (y = 312 -> 262) to open Quick Settings.
    await tester.dragFrom(const Offset(130, 312), const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text(t('main.quick_settings'))).dy, lessThan(40));
    expect(sheetTicks(), isTrue, reason: 'an open sheet animates');

    // Swipe down anywhere on Quick Settings (y = 100 -> 180) to dismiss it.
    await tester.dragFrom(const Offset(130, 100), const Offset(0, 80));
    await tester.pump(const Duration(milliseconds: 100));
    expect(sheetTicks(), isTrue, reason: 'it animates while it slides out');
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text(t('main.quick_settings'))).dy, greaterThan(320));
    await tester.pump(const Duration(milliseconds: 300));
    expect(sheetTicks(), isFalse, reason: 'and stops once it is closed');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('swipe down opens Notifications and swipe up closes it', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(260, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 50));

    // Top shade starts off-screen (top: -320).
    expect(tester.getBottomLeft(find.text(t('main.notifications'))).dy, lessThan(0));
    bool shadeTicks() => TickerMode.of(tester.element(find.text(t('main.notifications'))));
    expect(shadeTicks(), isFalse, reason: 'a closed shade does not animate');

    // Swipe down from top edge (y = 8 -> 68) to open Notifications.
    await tester.dragFrom(const Offset(130, 8), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text(t('main.notifications'))).dy, greaterThan(0));
    expect(find.byKey(const Key('notif_ha_status_icon')), findsOneWidget);
    expect(find.byKey(const Key('notif_wifi_status_icon')), findsOneWidget);
    expect(shadeTicks(), isTrue, reason: 'an open shade animates');

    // Swipe up anywhere on Notifications (y = 200 -> 120) to dismiss it.
    await tester.dragFrom(const Offset(130, 200), const Offset(0, -80));
    await tester.pump(const Duration(milliseconds: 100));
    expect(shadeTicks(), isTrue, reason: 'it animates while it slides out');
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text(t('main.notifications'))).dy, lessThan(0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(shadeTicks(), isFalse, reason: 'and stops once it is closed');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Quick Settings shows HA text, omits Display line, and opens Up/Down/Off Backlight popup',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(260, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MixPadApp());
    await tester.pump(const Duration(milliseconds: 50));

    await tester.dragFrom(const Offset(130, 312), const Offset(0, -50));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ha_status_icon')), findsNothing);
    expect(find.byKey(const Key('ha_status_text')), findsOneWidget);
    expect(find.textContaining('Display:'), findsNothing);
    expect(find.textContaining('RSSI:'), findsOneWidget);
    expect(find.textContaining('SoC:'), findsOneWidget);
    expect(find.text(t('main.disconnected')), findsOneWidget);
    expect(find.text('LCD'), findsOneWidget);
    expect(find.byKey(const Key('quick_volume_btn')), findsOneWidget);

    await tester.tap(find.text('LCD'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('backlight_level_text')), findsOneWidget);
    expect(find.byKey(const Key('backlight_up_btn')), findsOneWidget);
    expect(find.byKey(const Key('backlight_down_btn')), findsOneWidget);
    expect(find.byKey(const Key('backlight_off_btn')), findsOneWidget);

    await tester.tap(find.byKey(const Key('backlight_up_btn')));
    await tester.pumpAndSettle();
    expect(find.text('88%'), findsOneWidget);

    await tester.tap(find.byKey(const Key('backlight_down_btn')));
    await tester.pumpAndSettle();
    expect(find.text('75%'), findsOneWidget);

    await tester.tap(find.text(t('main.done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('backlight_off_btn')), findsNothing);

    // Backlight popup auto-closes after 6 seconds untouched
    await tester.tap(find.text('LCD'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('backlight_off_btn')), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('backlight_off_btn')), findsNothing);

    // Speaker Volume popup opens from Quick Settings, adjusts volume/mute, and auto-closes after 6s
    await tester.tap(find.byKey(const Key('quick_volume_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('volume_popup')), findsOneWidget);
    expect(find.byKey(const Key('volume_level_text')), findsOneWidget);

    await tester.tap(find.byKey(const Key('volume_up_btn')));
    await tester.pumpAndSettle();
    expect(find.text('85%'), findsNWidgets(2)); // Quick button + popup

    await tester.tap(find.byKey(const Key('volume_down_btn')));
    await tester.pumpAndSettle();
    expect(find.text('80%'), findsNWidgets(2));

    await tester.tap(find.byKey(const Key('volume_mute_btn')));
    await tester.pumpAndSettle();
    expect(find.text(t('main.muted_upper')), findsOneWidget);

    // Pressing a volume arrow while muted should unmute
    await tester.tap(find.byKey(const Key('volume_up_btn')));
    await tester.pumpAndSettle();
    expect(find.text(t('main.muted_upper')), findsNothing);
    expect(find.text('85%'), findsNWidgets(2));

    // Mute again, let popup auto-close, then verify mute icon appears in Notifications drawer
    await tester.tap(find.byKey(const Key('volume_mute_btn')));
    await tester.pumpAndSettle();
    expect(find.text(t('main.muted_upper')), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('volume_popup')), findsNothing);

    await tester.dragFrom(const Offset(240, 200), const Offset(0, 200));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(240, 20), const Offset(0, 220));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('notif_mute_status_icon')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}

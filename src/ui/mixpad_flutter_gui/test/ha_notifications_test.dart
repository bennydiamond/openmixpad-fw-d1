import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/ha_notification.dart';
import 'package:mixpad_flutter_gui/services/popup_navigation.dart';
import 'package:mixpad_flutter_gui/widgets/ha_notification_popup.dart';

void main() {
  test('HaNotificationTiers separates unack critical, ack critical, normal, and silent', () {
    final tiers = HaNotificationTiers.fromList([
      const HaNotification(id: 'n1', title: 'S', message: 'Silent', severity: HaNotificationSeverity.silent),
      const HaNotification(id: 'n2', title: 'N', message: 'Normal', severity: HaNotificationSeverity.normal),
      const HaNotification(id: 'n2b', title: 'B', message: 'Background', severity: HaNotificationSeverity.background),
      const HaNotification(id: 'n3', title: 'C1', message: 'AckCrit', severity: HaNotificationSeverity.critical, acknowledged: true),
      const HaNotification(id: 'n4', title: 'C2', message: 'UnackCrit', severity: HaNotificationSeverity.critical, acknowledged: false),
    ]);
    expect(tiers.unackCritical.map((e) => e.id).toList(), ['n4']);
    expect(tiers.ackCritical.map((e) => e.id).toList(), ['n3']);
    expect(tiers.normal.map((e) => e.id).toList(), ['n2', 'n2b']);
    expect(tiers.silent.map((e) => e.id).toList(), ['n1']);
  });

  testWidgets('the update notice names Home Assistant only while it is connected', (tester) async {
    tester.view.physicalSize = const Size(170, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const notice = HaNotification(id: 'update', title: '', message: '', updateVersion: '2026.12.3');
    Widget popup(bool connected) => MaterialApp(
      home: HaNotificationPopup(notification: notice, onMinimize: () {}, onDismiss: () {}, haConnected: connected),
    );
    final text = find.textContaining('Home Assistant');

    await tester.pumpWidget(popup(true));
    expect(text, findsOneWidget);
    await tester.pumpWidget(popup(false));
    expect(text, findsNothing);
    expect(find.textContaining('web console'), findsOneWidget);
  });

  testWidgets('HaNotificationPopup renders title/message, minimizes, dismisses, and answers swipes', (tester) async {
    tester.view.physicalSize = const Size(170, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var minimized = 0;
    var dismissed = 0;
    var notifications = 0;
    PopupNavigation.openNotifications = () => notifications++;
    addTearDown(() => PopupNavigation.openNotifications = null);

    await tester.pumpWidget(
      MaterialApp(
        home: HaNotificationPopup(
          notification: const HaNotification(
            id: 'n_1',
            title: 'Doorbell',
            message: 'Someone is at the front door',
            severity: HaNotificationSeverity.critical,
          ),
          onMinimize: () => minimized++,
          onDismiss: () => dismissed++,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Critical'), findsNothing);
    expect(find.text('Doorbell'), findsOneWidget);
    expect(find.text('Someone is at the front door'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('ha_notification_minimize_btn')));
    expect(minimized, 1);

    await tester.tap(find.byKey(const Key('ha_notification_dismiss_btn')));
    expect(dismissed, 1);

    await tester.flingFrom(const Offset(85, 290), const Offset(0, -150), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(minimized, 2);

    await tester.flingFrom(const Offset(85, 40), const Offset(0, 150), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(notifications, 1);
  });

  testWidgets('HaNotificationDrawerRow renders title/message and triggers onTap', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 146,
            child: HaNotificationDrawerRow(
              notification: const HaNotification(
                id: 'n_2',
                title: 'Laundry',
                message: 'Washer finished',
                severity: HaNotificationSeverity.normal,
              ),
              onTap: () => tapped++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Laundry'), findsOneWidget);
    expect(find.text('Washer finished'), findsOneWidget);
    await tester.tap(find.byKey(const Key('notif_row_n_2')));
    expect(tapped, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('HaNotificationDrawerRow swipes away non-critical only', (tester) async {
    var dismissed = 0;
    var critDismissed = 0;
    var showNorm = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 146,
            child: StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  if (showNorm)
                    HaNotificationDrawerRow(
                      notification: const HaNotification(
                        id: 'n_norm',
                        title: 'Info',
                        message: 'Swipe me',
                        severity: HaNotificationSeverity.normal,
                      ),
                      onTap: () {},
                      onDismiss: () {
                        dismissed++;
                        setState(() => showNorm = false);
                      },
                    ),
                  HaNotificationDrawerRow(
                    notification: const HaNotification(
                      id: 'n_crit',
                      title: 'Alert',
                      message: 'Stay put',
                      severity: HaNotificationSeverity.critical,
                    ),
                    onTap: () {},
                    onDismiss: () => critDismissed++,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.fling(find.byKey(const Key('notif_row_n_crit')), const Offset(200, 0), 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(critDismissed, 0);

    await tester.fling(find.byKey(const Key('notif_row_n_norm')), const Offset(-200, 0), 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(dismissed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('HaNotificationPopup renders custom action buttons and fires onAction', (tester) async {
    tester.view.physicalSize = const Size(170, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    String? firedAction;
    await tester.pumpWidget(
      MaterialApp(
        home: HaNotificationPopup(
          notification: const HaNotification(
            id: 'n_act',
            title: 'Front Door',
            message: 'Left unlocked',
            actions: [
              HaNotificationAction(id: 'lock', title: 'Lock'),
              HaNotificationAction(id: 'ignore', title: 'Ignore'),
            ],
          ),
          onMinimize: () {},
          onDismiss: () {},
          onAction: (id) => firedAction = id,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('ha_notification_action_btn_lock')), findsOneWidget);
    expect(find.byKey(const Key('ha_notification_action_btn_ignore')), findsOneWidget);
    await tester.tap(find.byKey(const Key('ha_notification_action_btn_lock')));
    expect(firedAction, 'lock');
    expect(tester.takeException(), isNull);
  });

  testWidgets('HaNotificationDrawerRow swipes left/right for 1-2 non-critical actions', (tester) async {
    tester.view.physicalSize = const Size(240, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final fired = <String>[];
    int tapped = 0;
    int dismissed = 0;
    final openQuickActionId = ValueNotifier<String?>(null);
    addTearDown(openQuickActionId.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              HaNotificationDrawerRow(
                notification: const HaNotification(
                  id: 'n_two',
                  title: 'Door',
                  message: 'Unlocked',
                  severity: HaNotificationSeverity.normal,
                  actions: [
                    HaNotificationAction(id: 'lock', title: 'Lock'),
                    HaNotificationAction(id: 'ignore', title: 'Ignore'),
                  ],
                ),
                onTap: () => tapped++,
                onDismiss: () => dismissed++,
                onAction: (id) => fired.add(id),
                openQuickActionId: openQuickActionId,
              ),
              HaNotificationDrawerRow(
                notification: const HaNotification(
                  id: 'n_one',
                  title: 'Laundry',
                  message: 'Done',
                  severity: HaNotificationSeverity.silent,
                  actions: [HaNotificationAction(id: 'ack', title: 'OK')],
                ),
                onTap: () {},
                onDismiss: () => dismissed++,
                onAction: (id) => fired.add(id),
                openQuickActionId: openQuickActionId,
              ),
              HaNotificationDrawerRow(
                notification: const HaNotification(
                  id: 'n_three',
                  title: 'Garage',
                  message: 'Open',
                  severity: HaNotificationSeverity.normal,
                  actions: [
                    HaNotificationAction(id: 'a1', title: 'A1'),
                    HaNotificationAction(id: 'a2', title: 'A2'),
                    HaNotificationAction(id: 'a3', title: 'A3'),
                  ],
                ),
                onTap: () {},
                onDismiss: () => dismissed++,
                onAction: (id) => fired.add(id),
                openQuickActionId: openQuickActionId,
              ),
              HaNotificationDrawerRow(
                notification: const HaNotification(
                  id: 'n_crit_act',
                  title: 'Leak',
                  message: 'Sink',
                  severity: HaNotificationSeverity.critical,
                  actions: [HaNotificationAction(id: 'shutoff', title: 'Shut off')],
                ),
                onTap: () {},
                onDismiss: () => dismissed++,
                onAction: (id) => fired.add(id),
                openQuickActionId: openQuickActionId,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    // Tapping closed row opens popup.
    await tester.tap(find.byKey(const Key('notif_row_n_two')));
    expect(tapped, 1);

    // Swipe left-to-right reveals action 1 ('lock') and tapping confirm fires it.
    await tester.drag(find.byKey(const Key('notif_row_n_two')), const Offset(90, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_two')), findsOneWidget);
    await tester.tap(find.byKey(const Key('notif_quick_action_0_n_two')));
    expect(fired, ['lock']);

    // Swipe right-to-left reveals action 2 ('ignore') and tapping confirm fires it.
    await tester.drag(find.byKey(const Key('notif_row_n_two')), const Offset(-180, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_1_n_two')), findsOneWidget);
    await tester.tap(find.byKey(const Key('notif_quick_action_1_n_two')));
    expect(fired, ['lock', 'ignore']);

    // Re-open n_two right side, then swipe n_one right-to-left:
    // n_two resets, and 1-action n_one reveals Dismiss on the right.
    await tester.drag(find.byKey(const Key('notif_row_n_two')), const Offset(90, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_two')), findsOneWidget);

    await tester.drag(find.byKey(const Key('notif_row_n_one')), const Offset(-90, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_two')), findsNothing);
    expect(find.byKey(const Key('notif_quick_dismiss_n_one')), findsOneWidget);
    await tester.tap(find.byKey(const Key('notif_quick_dismiss_n_one')));
    expect(dismissed, 1);

    // 3-action row and critical row: neither swipe-dismiss nor quick-actions.
    await tester.drag(find.byKey(const Key('notif_row_n_three')), const Offset(120, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_three')), findsNothing);

    await tester.drag(find.byKey(const Key('notif_row_n_crit_act')), const Offset(120, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_crit_act')), findsNothing);
    expect(dismissed, 1);

    // Quick-action row auto-resets after 15 s of inactivity.
    await tester.drag(find.byKey(const Key('notif_row_n_two')), const Offset(90, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_two')), findsOneWidget);
    await tester.pump(const Duration(seconds: 15));
    expect(find.byKey(const Key('notif_quick_action_0_n_two')), findsNothing);

    // Opening any popup notification (clearing openQuickActionId) resets any open row.
    await tester.drag(find.byKey(const Key('notif_row_n_two')), const Offset(90, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_two')), findsOneWidget);
    openQuickActionId.value = null;
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_action_0_n_two')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Phase 3c filters deep-link actions against local haEntities allowlist', (tester) async {
    tester.view.physicalSize = const Size(240, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const notif = HaNotification(
      id: 'n_link',
      title: 'Motion',
      message: 'Front door',
      actions: [
        HaNotificationAction(id: 'cam', title: 'Camera', entityId: 'camera.front_door'),
        HaNotificationAction(id: 'hidden', title: 'Secret', entityId: 'camera.backyard'),
        HaNotificationAction(id: 'ack', title: 'OK'),
      ],
    );

    const allowed = {'camera.front_door': Object()};
    await tester.pumpWidget(
      MaterialApp(
        home: HaNotificationPopup(
          notification: notif,
          onMinimize: () {},
          onDismiss: () {},
          onAction: (_) {},
          haEntities: allowed,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('ha_notification_action_btn_cam')), findsOneWidget);
    expect(find.byKey(const Key('ha_notification_action_btn_hidden')), findsNothing);
    expect(find.byKey(const Key('ha_notification_action_btn_ack')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Phase 5 parses image_file and renders image preview in popup', (tester) async {
    tester.view.physicalSize = const Size(240, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final notif = HaNotification.fromJson({
      'id': 'n_img',
      'title': 'Front Door',
      'message': 'Snapshot',
      'severity': 'normal',
      'image_file': '/tmp/nonexistent_notify_preview.jpg',
    });
    expect(notif.imageFile, '/tmp/nonexistent_notify_preview.jpg');

    await tester.pumpWidget(
      MaterialApp(
        home: HaNotificationPopup(
          notification: notif,
          onMinimize: () {},
          onDismiss: () {},
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('ha_notification_popup_image')), findsOneWidget);
    expect(find.byKey(const Key('ha_notification_popup_message')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sticky notifications hide Dismiss in popup and disable swipe-dismiss in drawer', (tester) async {
    tester.view.physicalSize = const Size(240, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    int dismissed = 0;
    const stickyZero = HaNotification(
      id: 'n_s0',
      title: 'Garage',
      message: 'Still open',
      severity: HaNotificationSeverity.normal,
      sticky: true,
    );
    const stickyOne = HaNotification(
      id: 'n_s1',
      title: 'Washer',
      message: 'Running',
      severity: HaNotificationSeverity.normal,
      sticky: true,
      actions: [HaNotificationAction(id: 'pause', title: 'Pause')],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: HaNotificationPopup(
          notification: stickyZero,
          onMinimize: () {},
          onDismiss: () => dismissed++,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('ha_notification_minimize_btn')), findsOneWidget);
    expect(find.byKey(const Key('ha_notification_dismiss_btn')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              HaNotificationDrawerRow(
                notification: stickyZero,
                onTap: () {},
                onDismiss: () => dismissed++,
              ),
              HaNotificationDrawerRow(
                notification: stickyOne,
                onTap: () {},
                onDismiss: () => dismissed++,
                onAction: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.fling(find.byKey(const Key('notif_row_n_s0')), const Offset(-200, 0), 1000);
    await tester.pump(const Duration(milliseconds: 500));
    expect(dismissed, 0);

    await tester.drag(find.byKey(const Key('notif_row_n_s1')), const Offset(-90, 0));
    await tester.pump();
    expect(find.byKey(const Key('notif_quick_dismiss_n_s1')), findsNothing);

    // When HA link is severed, sticky becomes dismissable and actions are disabled.
    int actionFired = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: HaNotificationPopup(
          notification: stickyOne,
          onMinimize: () {},
          onDismiss: () => dismissed++,
          onAction: (_) => actionFired++,
          haConnected: false,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('ha_notification_dismiss_btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('ha_notification_action_btn_pause')));
    expect(actionFired, 0);
    await tester.tap(find.byKey(const Key('ha_notification_dismiss_btn')));
    expect(dismissed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('holdToConfirm requires press-and-hold on Dismiss and blocks drawer swipe', (tester) async {
    int dismissed = 0;
    const holdNotif = HaNotification(
      id: 'n_hold',
      title: 'Alarm',
      message: 'Hold to clear',
      holdToConfirm: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: HaNotificationPopup(
          notification: holdNotif,
          onMinimize: () {},
          onDismiss: () => dismissed++,
        ),
      ),
    );
    await tester.pump();

    // Quick tap does not dismiss.
    await tester.tap(find.byKey(const Key('ha_notification_dismiss_btn')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(dismissed, 0);

    // Press-and-hold for >800ms after long-press recognition triggers dismiss.
    final center = tester.getCenter(find.byKey(const Key('ha_notification_dismiss_btn')));
    final gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 550));
    expect(dismissed, 0);
    await tester.pump(const Duration(milliseconds: 850));
    await gesture.up();
    await tester.pump();
    expect(dismissed, 1);

    // 0-action drawer row disables horizontal swipe-to-dismiss when holdToConfirm is set.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HaNotificationDrawerRow(
            notification: holdNotif,
            onTap: () {},
            onDismiss: () => dismissed++,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.fling(find.byKey(const Key('notif_row_n_hold')), const Offset(-200, 0), 1000);
    await tester.pump(const Duration(milliseconds: 500));
    expect(dismissed, 1);
    expect(tester.takeException(), isNull);
  });
}

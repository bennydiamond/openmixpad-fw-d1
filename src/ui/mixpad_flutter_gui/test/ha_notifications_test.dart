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
}

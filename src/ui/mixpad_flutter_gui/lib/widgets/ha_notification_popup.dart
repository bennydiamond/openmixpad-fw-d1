import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/ha_notification.dart';
import 'marquee_text.dart';
import 'popup_swipe.dart';

Color notificationSeverityColor(HaNotificationSeverity severity) {
  switch (severity) {
    case HaNotificationSeverity.critical:
      return const Color(0xFFFB7185);
    case HaNotificationSeverity.normal:
    case HaNotificationSeverity.background:
      return const Color(0xFF38BDF8);
    case HaNotificationSeverity.silent:
      return const Color(0xFF94A3B8);
  }
}

String notificationSeverityLabel(HaNotificationSeverity severity) {
  switch (severity) {
    case HaNotificationSeverity.critical:
      return t('notify.critical');
    case HaNotificationSeverity.normal:
      return t('notify.normal');
    case HaNotificationSeverity.background:
      return t('notify.background');
    case HaNotificationSeverity.silent:
      return t('notify.silent');
  }
}

Color notificationAccentColor(HaNotification notification) {
  final hex = notification.colorHex;
  if (hex != null && hex.length == 7 && hex.startsWith('#')) {
    final value = int.tryParse(hex.substring(1), radix: 16);
    if (value != null) {
      return Color(0xFF000000 | value);
    }
  }
  return notificationSeverityColor(notification.severity);
}

/// Drawer row for a queued HA notification (48+ px touch target).
class HaNotificationDrawerRow extends StatelessWidget {
  final HaNotification notification;
  final VoidCallback onTap;
  final VoidCallback? onDismiss;

  const HaNotificationDrawerRow({
    super.key,
    required this.notification,
    required this.onTap,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final color = notificationAccentColor(notification);
    final hasTitle = notification.title.trim().isNotEmpty;
    final row = GestureDetector(
      key: Key('notif_row_${notification.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: notification.severity == HaNotificationSeverity.critical ? 0.16 : 0.10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasTitle)
                    MarqueeText(
                      text: notification.title,
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  MarqueeText(
                    text: notification.message,
                    style: TextStyle(
                      color: hasTitle ? Colors.white70 : Colors.white,
                      fontSize: hasTitle ? 11 : 12,
                      fontWeight: hasTitle ? FontWeight.w400 : FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, color: Colors.white54, size: 16),
          ],
        ),
      ),
    );
    final dismiss = onDismiss;
    if (dismiss == null || notification.severity == HaNotificationSeverity.critical) {
      return row;
    }
    return Dismissible(
      key: Key('notif_dismiss_${notification.id}'),
      direction: DismissDirection.horizontal,
      onDismissed: (_) => dismiss(),
      child: row,
    );
  }
}

/// Overlaid foreground notification popup (no 12 s auto-close; minimizes back to the drawer or dismisses).
class HaNotificationPopup extends StatelessWidget {
  final HaNotification notification;
  final VoidCallback onMinimize;
  final VoidCallback onDismiss;
  final void Function(String actionId)? onAction;

  const HaNotificationPopup({
    super.key,
    required this.notification,
    required this.onMinimize,
    required this.onDismiss,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final color = notificationAccentColor(notification);
    final title = notification.title.trim().isNotEmpty
        ? notification.title.trim()
        : notificationSeverityLabel(notification.severity);

    return PopupSwipe(
      key: const Key('ha_notification_popup'),
      onClose: onMinimize,
      horizontalPages: false,
      child: Material(
        color: const Color(0xF20A0A0E),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: MarqueeText(
                        key: const Key('ha_notification_popup_title'),
                        text: title,
                        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: 4),
                    GestureDetector(
                      key: const Key('ha_notification_minimize_icon'),
                      behavior: HitTestBehavior.opaque,
                      onTap: onMinimize,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.keyboard_arrow_down, color: Colors.white70, size: 18),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [color.withValues(alpha: 0.16), const Color(0xFF141418)],
                      ),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: color.withValues(alpha: 0.45)),
                    ),
                    child: SingleChildScrollView(
                      child: Text(
                        notification.message,
                        key: const Key('ha_notification_popup_message'),
                        style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.35),
                      ),
                    ),
                  ),
                ),
                if (notification.actions.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int i = 0; i < notification.actions.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        SizedBox(
                          height: 40,
                          child: GestureDetector(
                            key: Key('ha_notification_action_btn_${notification.actions[i].id}'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () => onAction?.call(notification.actions[i].id),
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.20),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: color.withValues(alpha: 0.65)),
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  notification.actions[i].title,
                                  maxLines: 1,
                                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: SizedBox(
                        height: 44,
                        child: GestureDetector(
                          key: const Key('ha_notification_minimize_btn'),
                          behavior: HitTestBehavior.opaque,
                          onTap: onMinimize,
                          child: Container(
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                t('notify.minimize'),
                                maxLines: 1,
                                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: SizedBox(
                        height: 44,
                        child: GestureDetector(
                          key: const Key('ha_notification_dismiss_btn'),
                          behavior: HitTestBehavior.opaque,
                          onTap: onDismiss,
                          child: Container(
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: color.withValues(alpha: 0.7)),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                t('notify.dismiss'),
                                maxLines: 1,
                                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:io';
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
class HaNotificationDrawerRow extends StatefulWidget {
  final HaNotification notification;
  final VoidCallback onTap;
  final VoidCallback? onDismiss;
  final void Function(String actionId)? onAction;
  final ValueNotifier<String?>? openQuickActionId;
  final Map<String, Object?> haEntities;
  final bool haConnected;

  const HaNotificationDrawerRow({
    super.key,
    required this.notification,
    required this.onTap,
    this.onDismiss,
    this.onAction,
    this.openQuickActionId,
    this.haEntities = const {},
    this.haConnected = true,
  });

  @override
  State<HaNotificationDrawerRow> createState() => _HaNotificationDrawerRowState();
}

class _HaNotificationDrawerRowState extends State<HaNotificationDrawerRow> {
  static const double _actionRevealWidth = 88.0;
  static const Duration _quickActionAutoReset = Duration(seconds: 15);
  double _offsetX = 0.0;
  Timer? _autoResetTimer;

  @override
  void initState() {
    super.initState();
    widget.openQuickActionId?.addListener(_onOpenQuickActionChanged);
  }

  @override
  void didUpdateWidget(covariant HaNotificationDrawerRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.openQuickActionId != widget.openQuickActionId) {
      oldWidget.openQuickActionId?.removeListener(_onOpenQuickActionChanged);
      widget.openQuickActionId?.addListener(_onOpenQuickActionChanged);
    }
  }

  @override
  void dispose() {
    _autoResetTimer?.cancel();
    widget.openQuickActionId?.removeListener(_onOpenQuickActionChanged);
    super.dispose();
  }

  void _resetQuickAction() {
    _autoResetTimer?.cancel();
    if (widget.openQuickActionId?.value == widget.notification.id) {
      widget.openQuickActionId!.value = null;
    }
    if (_offsetX != 0.0 && mounted) {
      setState(() => _offsetX = 0.0);
    }
  }

  void _onOpenQuickActionChanged() {
    if (widget.openQuickActionId?.value != widget.notification.id && _offsetX != 0.0 && mounted) {
      _autoResetTimer?.cancel();
      setState(() => _offsetX = 0.0);
    }
  }

  List<HaNotificationAction> get _visibleActions =>
      visibleNotificationActions(widget.notification.actions, widget.haEntities);

  bool get _hasQuickActions {
    final actions = _visibleActions;
    return widget.onAction != null &&
        widget.notification.severity != HaNotificationSeverity.critical &&
        (actions.length == 1 || actions.length == 2);
  }

  bool get _effectiveSticky => widget.notification.sticky && widget.haConnected;

  bool get _hasRightAction =>
      _visibleActions.length == 2 || (!_effectiveSticky && widget.onDismiss != null);

  void _handleDragUpdate(DragUpdateDetails details) {
    _autoResetTimer?.cancel();
    final minOffset = _hasRightAction ? -_actionRevealWidth : 0.0;
    final tracker = widget.openQuickActionId;
    if (tracker != null && tracker.value != widget.notification.id) {
      tracker.value = widget.notification.id;
    }
    setState(() {
      _offsetX = (_offsetX + details.delta.dx).clamp(minOffset, _actionRevealWidth);
    });
  }

  void _handleDragEnd(DragEndDetails details) {
    _autoResetTimer?.cancel();
    final vx = details.velocity.pixelsPerSecond.dx;
    double target = 0.0;
    if (vx > 200 || _offsetX > _actionRevealWidth * 0.45) {
      target = _actionRevealWidth;
    } else if (_hasRightAction && (vx < -200 || _offsetX < -_actionRevealWidth * 0.45)) {
      target = -_actionRevealWidth;
    }
    final tracker = widget.openQuickActionId;
    if (tracker != null) {
      if (target != 0.0) {
        tracker.value = widget.notification.id;
      } else if (tracker.value == widget.notification.id) {
        tracker.value = null;
      }
    }
    if (target != 0.0) {
      _autoResetTimer = Timer(_quickActionAutoReset, _resetQuickAction);
    }
    setState(() {
      _offsetX = target;
    });
  }

  Widget _buildQuickActionButton({
    required Key key,
    required String label,
    required Color color,
    required Alignment alignment,
    required VoidCallback? onPressed,
    bool enabled = true,
  }) {
    return Align(
      alignment: alignment,
      child: SizedBox(
        width: _actionRevealWidth,
        height: double.infinity,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onPressed : null,
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: enabled ? color.withValues(alpha: 0.34) : Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: enabled ? color.withValues(alpha: 0.8) : Colors.white24),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  color: enabled ? Colors.white : Colors.white38,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final notification = widget.notification;
    final color = notificationAccentColor(notification);
    final hasTitle = notification.title.trim().isNotEmpty;
    final quickActions = _hasQuickActions;

    final card = Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          color.withValues(alpha: notification.severity == HaNotificationSeverity.critical ? 0.16 : 0.10),
          const Color(0xFF141418),
        ),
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
                  text: notification.messageFor(haConnected: widget.haConnected),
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
    );

    if (quickActions) {
      final actions = _visibleActions;
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(
            children: [
              Positioned.fill(
                child: Stack(
                  children: [
                    if (_offsetX > 0)
                      _buildQuickActionButton(
                        key: Key('notif_quick_action_0_${notification.id}'),
                        label: actions[0].title,
                        color: color,
                        alignment: Alignment.centerLeft,
                        enabled: widget.haConnected,
                        onPressed: () {
                          if (widget.openQuickActionId?.value == notification.id) {
                            widget.openQuickActionId!.value = null;
                          }
                          widget.onAction?.call(actions[0].id);
                        },
                      ),
                    if (_offsetX < 0 && actions.length == 2)
                      _buildQuickActionButton(
                        key: Key('notif_quick_action_1_${notification.id}'),
                        label: actions[1].title,
                        color: color,
                        alignment: Alignment.centerRight,
                        enabled: widget.haConnected,
                        onPressed: () {
                          if (widget.openQuickActionId?.value == notification.id) {
                            widget.openQuickActionId!.value = null;
                          }
                          widget.onAction?.call(actions[1].id);
                        },
                      )
                    else if (_offsetX < 0 &&
                        actions.length == 1 &&
                        !_effectiveSticky &&
                        widget.onDismiss != null)
                      notification.holdToConfirm
                          ? Align(
                              alignment: Alignment.centerRight,
                              child: SizedBox(
                                width: _actionRevealWidth,
                                height: double.infinity,
                                child: _HoldDismissButton(
                                  key: Key('notif_quick_dismiss_${notification.id}'),
                                  label: t('notify.hold_to_dismiss'),
                                  color: color,
                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                  onConfirm: () {
                                    if (widget.openQuickActionId?.value == notification.id) {
                                      widget.openQuickActionId!.value = null;
                                    }
                                    widget.onDismiss?.call();
                                  },
                                ),
                              ),
                            )
                          : _buildQuickActionButton(
                              key: Key('notif_quick_dismiss_${notification.id}'),
                              label: t('notify.dismiss'),
                              color: color,
                              alignment: Alignment.centerRight,
                              onPressed: () {
                                if (widget.openQuickActionId?.value == notification.id) {
                                  widget.openQuickActionId!.value = null;
                                }
                                widget.onDismiss?.call();
                              },
                            ),
                  ],
                ),
              ),
              Transform.translate(
                offset: Offset(_offsetX, 0),
                child: GestureDetector(
                  key: Key('notif_row_${notification.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_offsetX != 0) {
                      if (widget.openQuickActionId?.value == notification.id) {
                        widget.openQuickActionId!.value = null;
                      }
                      setState(() => _offsetX = 0.0);
                    } else {
                      widget.openQuickActionId?.value = null;
                      widget.onTap();
                    }
                  },
                  onHorizontalDragUpdate: _handleDragUpdate,
                  onHorizontalDragEnd: _handleDragEnd,
                  child: card,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final row = Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: GestureDetector(
        key: Key('notif_row_${notification.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: card,
      ),
    );
    final dismiss = widget.onDismiss;
    if (dismiss == null ||
        _effectiveSticky ||
        notification.holdToConfirm ||
        notification.severity == HaNotificationSeverity.critical ||
        _visibleActions.isNotEmpty) {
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
  final Map<String, Object?> haEntities;
  final bool haConnected;

  const HaNotificationPopup({
    super.key,
    required this.notification,
    required this.onMinimize,
    required this.onDismiss,
    this.onAction,
    this.haEntities = const {},
    this.haConnected = true,
  });

  @override
  Widget build(BuildContext context) {
    final color = notificationAccentColor(notification);
    final title = notification.title.trim().isNotEmpty
        ? notification.title.trim()
        : notificationSeverityLabel(notification.severity);

    final visibleActions = visibleNotificationActions(notification.actions, haEntities);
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
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if ((notification.imageFile ?? '').isNotEmpty) ...[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxHeight: 112),
                                child: Image.file(
                                  File(notification.imageFile!),
                                  key: const Key('ha_notification_popup_image'),
                                  width: double.infinity,
                                  fit: BoxFit.cover,
                                  // A box at most 112 px high: a landscape picture covers it at about 200 px wide. The
                                  // file can be up to 1280 px (webd keeps a JPEG that size as it came).
                                  cacheWidth: 320,
                                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          Text(
                            notification.messageFor(haConnected: haConnected),
                            key: const Key('ha_notification_popup_message'),
                            style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.35),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (visibleActions.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int i = 0; i < visibleActions.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        SizedBox(
                          height: 40,
                          child: GestureDetector(
                            key: Key('ha_notification_action_btn_${visibleActions[i].id}'),
                            behavior: HitTestBehavior.opaque,
                            onTap: haConnected ? () => onAction?.call(visibleActions[i].id) : null,
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              decoration: BoxDecoration(
                                color: haConnected ? color.withValues(alpha: 0.20) : Colors.white.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: haConnected ? color.withValues(alpha: 0.65) : Colors.white24,
                                ),
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  visibleActions[i].title,
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: haConnected ? Colors.white : Colors.white38,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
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
                    if (!(notification.sticky && haConnected)) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 3,
                        child: SizedBox(
                          height: 44,
                          child: notification.holdToConfirm
                              ? _HoldDismissButton(
                                  key: const Key('ha_notification_dismiss_btn'),
                                  label: t('notify.hold_to_dismiss'),
                                  color: color,
                                  onConfirm: onDismiss,
                                )
                              : GestureDetector(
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
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ],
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

class _HoldDismissButton extends StatefulWidget {
  final String label;
  final Color color;
  final VoidCallback onConfirm;
  final EdgeInsetsGeometry padding;

  const _HoldDismissButton({
    super.key,
    required this.label,
    required this.color,
    required this.onConfirm,
    this.padding = const EdgeInsets.symmetric(horizontal: 6),
  });

  @override
  State<_HoldDismissButton> createState() => _HoldDismissButtonState();
}

class _HoldDismissButtonState extends State<_HoldDismissButton> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );
  bool _holding = false;

  @override
  void initState() {
    super.initState();
    _hold.addStatusListener((status) {
      if (status == AnimationStatus.completed && _holding) {
        _holding = false;
        _hold.reset();
        widget.onConfirm();
      }
    });
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  void _start() {
    setState(() => _holding = true);
    _hold.forward(from: 0);
  }

  void _cancel() {
    if (!_holding && _hold.value == 0) return;
    setState(() => _holding = false);
    _hold.reset();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (_) => _start(),
      onLongPressEnd: (_) => _cancel(),
      onLongPressCancel: _cancel,
      child: AnimatedBuilder(
        animation: _hold,
        builder: (context, child) {
          return Container(
            decoration: BoxDecoration(
              color: widget.color.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: widget.color.withValues(alpha: _holding ? 0.95 : 0.7),
                width: _holding ? 2 : 1,
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_hold.value > 0)
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: _hold.value,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: widget.color.withValues(alpha: 0.48),
                        borderRadius: BorderRadius.horizontal(
                          left: const Radius.circular(9),
                          right: Radius.circular(_hold.value >= 0.98 ? 9 : 0),
                        ),
                      ),
                    ),
                  ),
                child!,
              ],
            ),
          );
        },
        child: Container(
          alignment: Alignment.center,
          padding: widget.padding,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              widget.label,
              maxLines: 1,
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
    );
  }
}

enum HaNotificationSeverity { critical, normal, silent }

/// A volatile (RAM-only) Home Assistant notification queued by `mixpad_uid`.
class HaNotification {
  final String id;
  final String title;
  final String message;
  final HaNotificationSeverity severity;
  final bool showPopup;
  final bool minimized;
  final bool acknowledged;
  final int createdAt;

  const HaNotification({
    required this.id,
    required this.title,
    required this.message,
    this.severity = HaNotificationSeverity.normal,
    this.showPopup = true,
    this.minimized = false,
    this.acknowledged = false,
    this.createdAt = 0,
  });

  static HaNotificationSeverity parseSeverity(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'critical':
        return HaNotificationSeverity.critical;
      case 'silent':
        return HaNotificationSeverity.silent;
      default:
        return HaNotificationSeverity.normal;
    }
  }

  factory HaNotification.fromJson(Map<String, dynamic> json) {
    return HaNotification(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      message: (json['message'] ?? '').toString(),
      severity: parseSeverity(json['severity']?.toString()),
      showPopup: json['show_popup'] != false,
      minimized: json['minimized'] == true,
      acknowledged: json['acknowledged'] == true,
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The four notification tiers around the Command Center in the notification drawer.
class HaNotificationTiers {
  final List<HaNotification> unackCritical;
  final List<HaNotification> ackCritical;
  final List<HaNotification> normal;
  final List<HaNotification> silent;

  const HaNotificationTiers({
    this.unackCritical = const [],
    this.ackCritical = const [],
    this.normal = const [],
    this.silent = const [],
  });

  bool get isEmpty => unackCritical.isEmpty && ackCritical.isEmpty && normal.isEmpty && silent.isEmpty;

  factory HaNotificationTiers.fromList(List<HaNotification> items) {
    final unackCrit = <HaNotification>[];
    final ackCrit = <HaNotification>[];
    final norm = <HaNotification>[];
    final sil = <HaNotification>[];
    for (final n in items) {
      switch (n.severity) {
        case HaNotificationSeverity.critical:
          if (n.acknowledged) {
            ackCrit.add(n);
          } else {
            unackCrit.add(n);
          }
        case HaNotificationSeverity.normal:
          norm.add(n);
        case HaNotificationSeverity.silent:
          sil.add(n);
      }
    }
    return HaNotificationTiers(
      unackCritical: unackCrit,
      ackCritical: ackCrit,
      normal: norm,
      silent: sil,
    );
  }
}

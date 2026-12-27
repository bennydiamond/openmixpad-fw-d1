import '../l10n/strings.dart';

enum HaNotificationSeverity { critical, normal, background, silent }

/// A custom action button attached to a Home Assistant notification.
class HaNotificationAction {
  final String id;
  final String title;
  final String? entityId;

  const HaNotificationAction({required this.id, required this.title, this.entityId});

  factory HaNotificationAction.fromJson(Map<String, dynamic> json) {
    final eid = (json['entity_id'] ?? '').toString().trim();
    return HaNotificationAction(
      id: (json['id'] ?? '').toString().trim(),
      title: (json['title'] ?? '').toString().trim(),
      entityId: eid.isEmpty ? null : eid,
    );
  }
}

/// Filters [actions] against the local [haEntities] allowlist: actions without an
/// `entity_id` are always kept; deep-link actions are kept only if their target
/// `entity_id` is exposed to this MixPad.
List<HaNotificationAction> visibleNotificationActions(
  List<HaNotificationAction> actions,
  Map<String, Object?> haEntities,
) {
  return actions.where((a) => a.entityId == null || haEntities.containsKey(a.entityId)).toList();
}

/// A volatile (RAM-only) Home Assistant notification queued by `mixpad_uid`.
class HaNotification {
  final String id;
  final String tag;
  final String _title;
  final String _message;

  /// Set only on the device's own notice of a new release, whose words are written here, in the device's language.
  final String updateVersion;
  final HaNotificationSeverity severity;
  final String? colorHex;
  final String? imageFile;
  final List<HaNotificationAction> actions;
  final bool showPopup;
  final bool minimized;
  final bool acknowledged;
  final bool sticky;
  final bool holdToConfirm;
  final int createdAt;
  final int expiresAt;

  const HaNotification({
    required this.id,
    this.tag = '',
    required String title,
    required String message,
    this.updateVersion = '',
    this.severity = HaNotificationSeverity.normal,
    this.colorHex,
    this.imageFile,
    this.actions = const [],
    this.showPopup = true,
    this.minimized = false,
    this.acknowledged = false,
    this.sticky = false,
    this.holdToConfirm = false,
    this.createdAt = 0,
    this.expiresAt = 0,
  }) : _title = title,
       _message = message;

  String get title => updateVersion.isEmpty ? _title : t('update.notice_title');
  String get message => messageFor(haConnected: false);

  /// The message to show: the update notice offers Home Assistant only while it is connected.
  String messageFor({required bool haConnected}) => updateVersion.isEmpty
      ? _message
      : t(haConnected ? 'update.notice_message_ha' : 'update.notice_message', {'version': updateVersion});

  static HaNotificationSeverity parseSeverity(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'critical':
        return HaNotificationSeverity.critical;
      case 'background':
        return HaNotificationSeverity.background;
      case 'silent':
        return HaNotificationSeverity.silent;
      default:
        return HaNotificationSeverity.normal;
    }
  }

  factory HaNotification.fromJson(Map<String, dynamic> json) {
    final rawImage = (json['image_file'] ?? '').toString().trim();
    return HaNotification(
      id: (json['id'] ?? '').toString(),
      tag: (json['tag'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      message: (json['message'] ?? '').toString(),
      updateVersion: (json['update_version'] ?? '').toString(),
      severity: parseSeverity(json['severity']?.toString()),
      colorHex: _parseColorHex(json['color']?.toString()),
      imageFile: rawImage.isEmpty ? null : rawImage,
      actions: _parseActions(json['actions']),
      showPopup: json['show_popup'] != false,
      minimized: json['minimized'] == true,
      acknowledged: json['acknowledged'] == true,
      sticky: json['sticky'] == true,
      holdToConfirm: json['hold_to_confirm'] == true,
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      expiresAt: (json['expires_at'] as num?)?.toInt() ?? 0,
    );
  }

  static List<HaNotificationAction> _parseActions(dynamic raw) {
    if (raw is! List) return const [];
    final out = <HaNotificationAction>[];
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        final act = HaNotificationAction.fromJson(item);
        if (act.id.isNotEmpty && act.title.isNotEmpty) {
          out.add(act);
        }
      }
    }
    return out;
  }

  static String? _parseColorHex(String? raw) {
    final s = (raw ?? '').trim().toLowerCase();
    if (s.length == 7 && s.startsWith('#') && RegExp(r'^#[0-9a-f]{6}$').hasMatch(s)) {
      return s;
    }
    return null;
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
        case HaNotificationSeverity.background:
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

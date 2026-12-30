import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'card_backdrop.dart';
import 'lock_control.dart';
import 'minute_ticker.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'card_frame.dart';
import 'tall_card.dart';
import 'small_card.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String lockStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('lock.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (state.trim().toLowerCase()) {
    default:
      return rawStateWord(state);
  }
}

IconMotion? lockIconMotion(String state) {
  switch (state.trim().toLowerCase()) {
    case 'locking':
    case 'unlocking':
      return IconMotion.pulse;
    case 'jammed':
      return IconMotion.alert;
    default:
      return null;
  }
}

Color lockStatusColor(String state) {
  switch (state.trim().toLowerCase()) {
    case 'locked':
      return const Color(0xFF34D399);
    case 'unlocked':
    case 'open':
    case 'jammed':
      return const Color(0xFFFB7185);
    case 'locking':
    case 'unlocking':
    case 'opening':
      return const Color(0xFF38BDF8);
    default:
      return const Color(0xFF94A3B8);
  }
}

IconData lockStatusIcon(String state) {
  switch (state.trim().toLowerCase()) {
    case 'locked':
      return Icons.lock;
    case 'unlocked':
    case 'open':
      return Icons.lock_open;
    case 'locking':
    case 'unlocking':
    case 'opening':
      return Icons.lock_clock;
    case 'jammed':
      return Icons.warning_amber_rounded;
    default:
      return Icons.lock_outline;
  }
}

/// 1u/2u/3u card for Home Assistant `lock.*` entities. With [controls] (remote control
/// allowed), tapping opens [LockControlPopup]; tapping never acts directly.
class LockCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final LockControls? controls;

  const LockCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
  }) : super(key: key);

  bool get _interactive => controls != null && controls!.capabilities.hasAnyInteractive;

  static String relativeTime(String iso) {
    if (iso.isEmpty) return '';
    final dt = DateTime.tryParse(iso);
    if (dt == null) return '';
    final diff = DateTime.now().toUtc().difference(dt.toUtc());
    if (diff.isNegative || diff.inSeconds < 60) return t('lock.just_now');
    if (diff.inMinutes < 60) return t('lock.minutes_ago', {'n': diff.inMinutes});
    if (diff.inHours < 24) return t('lock.hours_ago', {'n': diff.inHours});
    return t('lock.days_ago', {'n': diff.inDays});
  }

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : lockStatusColor(rawState));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.lock'));

    if (isUnlisted || entity == null) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.10) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(
            color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.72) : const Color(0xFF26262A),
          ),
        ),
        padding: cardPadding(slot.size),
        child: CardNotice(
          size: slot.size,
          icon: isUnlisted ? Icons.lock_outline : Icons.lock_person_outlined,
          color: statusColor,
          title: title,
          isUnlisted: isUnlisted,
        ),
      );
    }

    final attrs = entity!.attributes;
    final statusLabel = lockStatusLabel(rawState, wordsOf(entity));
    final icon = lockStatusIcon(rawState);
    final changedBy = (attrs['changed_by'] ?? '').toString().trim();
    final rawBatt = attrs['battery_level'] ?? attrs['battery'];
    final battStr = rawBatt is num ? '${rawBatt.round()}%' : '';
    final doorState = (attrs['door_state'] ?? '').toString().trim();

    Widget buildContent(BuildContext _) => _buildBody(
          hasBadge: _interactive,
          title: title,
          statusLabel: statusLabel,
          statusColor: statusColor,
          icon: icon,
          iconSvg: entity!.iconSvg,
          changedBy: changedBy,
          ago: relativeTime(entity!.lastChanged),
          battStr: battStr,
          doorState: doorState,
        );

    final card = Container(
      key: const Key('lock_card'),
      width: double.infinity,
      decoration: cardBackdrop(statusColor, strong: hasCustomAccent),
      padding: cardPadding(slot.size),
      child: withPopupCornerBadge(
        show: _interactive,
        isSmall: slot.size == WidgetSize.small,
        icon: Icons.tune,
        badgeKey: _interactive ? const Key('lock_card_more_icon') : null,
        child: entity!.lastChanged.isNotEmpty
            ? MinuteTicker(builder: buildContent)
            : buildContent(context),
      ),
    );
    if (!_interactive) return card;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openControlPopup(context),
      child: card,
    );
  }

  void _openControlPopup(BuildContext context) {
    final ent = entity;
    if (ent == null || controls == null) return;
    final title = slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name;
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => LockControlPopup(
          title: title,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
          controls: controls!,
        ),
    );
  }

  Widget _buildBody({
    required bool hasBadge,
    required String title,
    required String statusLabel,
    required Color statusColor,
    required IconData icon,
    required String iconSvg,
    required String changedBy,
    required String ago,
    required String battStr,
    required String doorState,
  }) {
    if (slot.size == WidgetSize.small) {
      final sub = changedBy.isNotEmpty ? changedBy : ago;
      return SmallCardBody(
        icon: (size) => StatusIconAnimator(
          motion: lockIconMotion(entity!.state),
          child: LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: statusColor, size: size),
        ),
        trailing: sub.isEmpty
            ? null
            : Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w500),
              ),
        hasBadge: hasBadge,
        title: title,
        value: SmallCardValue(statusLabel, color: statusColor),
      );
    }

    final facts = [
      if (changedBy.isNotEmpty) (Icons.person_outline, changedBy, t('card.by')),
      if (ago.isNotEmpty) (Icons.schedule, ago, t('card.changed')),
      if (battStr.isNotEmpty) (Icons.battery_std, battStr, t('person.battery')),
      if (doorState.isNotEmpty) (Icons.sensor_door_outlined, doorState, t('card.door')),
    ];
    final lines = [
      for (final (icon, value, label) in facts) TallCardDetail(value, icon: icon, iconColor: statusColor, label: label),
    ];
    // Beside the icon on 2u; the larger icon of 3u leaves no room there, but the card has room for a line each.
    final bool isLarge = slot.size == WidgetSize.large;
    return TallCardBody(
      size: slot.size,
      icon: (size) => StatusIconAnimator(
        motion: lockIconMotion(entity!.state),
        child: LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: statusColor, size: size),
      ),
      trailing: isLarge
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [for (final (icon, value, _) in facts) _fact(icon, value, statusColor)],
            ),
      hasBadge: hasBadge,
      title: title,
      value: TallCardValue(statusLabel, color: statusColor),
      trailingDetails: isLarge ? const [] : lines,
      details: isLarge ? lines : const [],
    );
  }

  /// One fact beside the icon of a 2u card.
  Widget _fact(IconData icon, String value, Color statusColor) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: statusColor),
        const SizedBox(width: 3),
        Flexible(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600, height: 1.25),
          ),
        ),
      ],
    );
  }
}

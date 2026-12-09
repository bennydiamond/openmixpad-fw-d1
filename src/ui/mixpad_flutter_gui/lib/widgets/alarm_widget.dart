import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'alarm_control.dart';
import 'card_backdrop.dart';
import 'lock_widget.dart';
import 'marquee_text.dart';
import 'minute_ticker.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String alarmStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('alarm_control_panel.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (state.trim().toLowerCase()) {
    default:
      return rawStateWord(state);
  }
}

IconMotion? alarmIconMotion(String state) {
  switch (state.trim().toLowerCase()) {
    case 'arming':
    case 'pending':
      return IconMotion.pulse;
    case 'triggered':
      return IconMotion.alert;
    default:
      return null;
  }
}

Color alarmStatusColor(String state) {
  switch (state.trim().toLowerCase()) {
    case 'disarmed':
      return const Color(0xFF34D399);
    case 'triggered':
      return const Color(0xFFFB7185);
    case 'arming':
    case 'pending':
      return const Color(0xFF38BDF8);
    case 'armed_home':
    case 'armed_away':
    case 'armed_night':
    case 'armed_vacation':
    case 'armed_custom_bypass':
      return const Color(0xFFFF9500);
    default:
      return const Color(0xFF94A3B8);
  }
}

IconData alarmStatusIcon(String state) {
  switch (state.trim().toLowerCase()) {
    case 'disarmed':
      return Icons.shield_outlined;
    case 'armed_home':
      return Icons.home;
    case 'armed_away':
    case 'armed_custom_bypass':
      return Icons.shield;
    case 'armed_night':
      return Icons.nightlight_round;
    case 'armed_vacation':
      return Icons.flight;
    case 'arming':
      return Icons.hourglass_top;
    case 'pending':
      return Icons.warning_amber_rounded;
    case 'triggered':
      return Icons.notifications_active;
    default:
      return Icons.shield_outlined;
  }
}

/// 1u/2u/3u card for Home Assistant `alarm_control_panel.*` entities. With [controls]
/// (remote control allowed), tapping opens [AlarmControlPopup]; tapping never acts directly.
class AlarmCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final AlarmControls? controls;

  const AlarmCard({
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

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final normalized = rawState.trim().toLowerCase();
    final isAlert = isUnlisted || normalized == 'triggered';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : alarmStatusColor(rawState));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.alarm'));

    final Color bgColor = isAlert ? statusColor.withValues(alpha: 0.14) : const Color(0xFF161616);
    final Color borderColor =
        isAlert ? statusColor.withValues(alpha: 0.72) : const Color(0xFF26262A);

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('alarm_card'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(color: borderColor),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.shield_outlined, color: statusColor, size: 24),
            const SizedBox(height: 4),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
              style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    final statusLabel = alarmStatusLabel(rawState, wordsOf(entity));
    final icon = alarmStatusIcon(rawState);
    final changedBy = entity!.attributes['changed_by']?.toString().trim() ?? '';

    Widget buildContent(BuildContext _) => _buildBody(
          title: title,
          icon: icon,
          iconSvg: entity!.iconSvg,
          statusColor: statusColor,
          statusLabel: statusLabel,
          changedBy: changedBy,
          ago: LockCard.relativeTime(entity!.lastChanged),
        );

    final card = Container(
      key: const Key('alarm_card'),
      width: double.infinity,
      decoration: cardBackdrop(isAlert ? statusColor : null, strong: isAlert),
      padding: EdgeInsets.symmetric(
        horizontal: 10.0,
        vertical: slot.size == WidgetSize.small ? 6.0 : 10.0,
      ),
      child: withPopupCornerBadge(
        show: _interactive,
        isSmall: slot.size == WidgetSize.small,
        icon: Icons.tune,
        badgeKey: _interactive ? const Key('alarm_card_more_icon') : null,
        child: slot.size != WidgetSize.small && entity!.lastChanged.isNotEmpty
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
      builder: (_) => AlarmControlPopup(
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
    required String title,
    required IconData icon,
    required String iconSvg,
    required Color statusColor,
    required String statusLabel,
    required String changedBy,
    required String ago,
  }) {
    if (slot.size == WidgetSize.small) {
      return Row(
        children: [
          StatusIconAnimator(
            motion: alarmIconMotion(entity!.state),
            child: LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: statusColor, size: 26),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                MarqueeText(
                  text: statusLabel,
                  style: TextStyle(color: statusColor, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final double iconSize = slot.size == WidgetSize.large ? 64 : 46;
    final double valueFont = slot.size == WidgetSize.large ? 22 : 18;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        StatusIconAnimator(
          motion: alarmIconMotion(entity!.state),
          child: LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: statusColor, size: iconSize),
        ),
        const SizedBox(height: 6),
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        MarqueeText(
          text: statusLabel,
          textAlign: TextAlign.center,
          style: TextStyle(color: statusColor, fontSize: valueFont, fontWeight: FontWeight.w700),
        ),
        if (changedBy.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            'By $changedBy',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w500),
          ),
        ],
        if (ago.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.schedule, size: 13, color: statusColor),
                const SizedBox(width: 4),
                Text(
                  ago,
                  key: const Key('alarm_card_ago'),
                  maxLines: 1,
                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

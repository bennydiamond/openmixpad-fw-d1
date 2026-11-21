import 'package:flutter/material.dart';
import '../models/layout_config.dart';

String lockStatusLabel(String state) {
  switch (state.trim().toLowerCase()) {
    case 'locked':
      return 'Locked';
    case 'unlocked':
      return 'Unlocked';
    case 'locking':
      return 'Locking';
    case 'unlocking':
      return 'Unlocking';
    case 'jammed':
      return 'Jammed';
    case 'open':
      return 'Open';
    case 'opening':
      return 'Opening';
    default:
      return state.isEmpty ? 'Unknown' : state;
  }
}

Color lockStatusColor(String state) {
  switch (state.trim().toLowerCase()) {
    case 'locked':
      return const Color(0xFF34D399);
    case 'unlocked':
    case 'open':
      return const Color(0xFFFF9500);
    case 'locking':
    case 'unlocking':
    case 'opening':
      return const Color(0xFF38BDF8);
    case 'jammed':
      return const Color(0xFFFB7185);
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

/// Read-only 1u/2u/3u card for Home Assistant `lock.*` entities.
class LockCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;

  const LockCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
  }) : super(key: key);

  static String relativeTime(String iso) {
    if (iso.isEmpty) return '';
    final dt = DateTime.tryParse(iso);
    if (dt == null) return '';
    final diff = DateTime.now().toUtc().difference(dt.toUtc());
    if (diff.isNegative || diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : lockStatusColor(rawState));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : 'Lock');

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
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(isUnlisted ? Icons.lock_outline : Icons.lock_person_outlined, color: statusColor, size: 24),
            const SizedBox(height: 4),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              isUnlisted ? 'Not in HA allowlist' : 'Waiting for HA...',
              style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    final attrs = entity!.attributes;
    final statusLabel = lockStatusLabel(rawState);
    final icon = lockStatusIcon(rawState);
    final changedBy = (attrs['changed_by'] ?? '').toString().trim();
    final ago = relativeTime(entity!.lastChanged);
    final rawBatt = attrs['battery_level'] ?? attrs['battery'];
    final battStr = rawBatt is num ? '${rawBatt.round()}%' : '';
    final doorState = (attrs['door_state'] ?? '').toString().trim();

    return Container(
      key: const Key('lock_card'),
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            statusColor.withValues(alpha: 0.16),
            const Color(0xFF141418),
          ],
        ),
        borderRadius: BorderRadius.circular(14.0),
        border: Border.all(
          color: statusColor.withValues(alpha: hasCustomAccent ? 0.72 : 0.42),
          width: hasCustomAccent ? 1.5 : 1.0,
        ),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: 10.0,
        vertical: slot.size == WidgetSize.small ? 6.0 : 10.0,
      ),
      child: _buildBody(
        title: title,
        statusLabel: statusLabel,
        statusColor: statusColor,
        icon: icon,
        changedBy: changedBy,
        ago: ago,
        battStr: battStr,
        doorState: doorState,
      ),
    );
  }

  Widget _buildBody({
    required String title,
    required String statusLabel,
    required Color statusColor,
    required IconData icon,
    required String changedBy,
    required String ago,
    required String battStr,
    required String doorState,
  }) {
    if (slot.size == WidgetSize.small) {
      final sub = changedBy.isNotEmpty ? changedBy : ago;
      return Row(
        children: [
          Icon(icon, color: statusColor, size: 28),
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
                Row(
                  children: [
                    Text(
                      statusLabel,
                      style: TextStyle(color: statusColor, fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                    if (sub.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: const TextStyle(color: Colors.white60, fontSize: 10, fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    }

    final pills = <Widget>[];
    if (changedBy.isNotEmpty) {
      pills.add(_pill(Icons.person_outline, changedBy, statusColor));
    }
    if (ago.isNotEmpty) {
      pills.add(_pill(Icons.schedule, ago, statusColor));
    }
    if (battStr.isNotEmpty) {
      pills.add(_pill(Icons.battery_std, battStr, statusColor));
    }
    if (doorState.isNotEmpty) {
      pills.add(_pill(Icons.sensor_door_outlined, doorState, statusColor));
    }

    final double iconSize = slot.size == WidgetSize.large ? 64 : 48;
    final double statusFont = slot.size == WidgetSize.large ? 24 : 20;

    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: statusColor, size: iconSize),
              const SizedBox(height: 6),
              Text(
                statusLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: statusColor, fontSize: statusFont, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
        if (pills.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              for (int i = 0; i < pills.take(2).length; i++) ...[
                if (i > 0) const SizedBox(width: 4),
                Expanded(child: pills[i]),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _pill(IconData icon, String value, Color statusColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: statusColor),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              maxLines: 1,
              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

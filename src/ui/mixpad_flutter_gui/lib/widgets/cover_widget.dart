import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'tile_slot_view.dart';

/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String coverStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  switch (state.trim().toLowerCase()) {
    case 'open':
      return 'Open';
    case 'closed':
      return 'Closed';
    case 'opening':
      return 'Opening';
    case 'closing':
      return 'Closing';
    default:
      return state.isEmpty ? 'Unknown' : state;
  }
}

bool coverIsHorizontal(String deviceClass) {
  switch (deviceClass.trim().toLowerCase()) {
    case 'curtain':
    case 'door':
    case 'gate':
      return true;
    default:
      return false;
  }
}

/// All covers invert the fill (`1 - openFraction`) to represent the covered/closed
/// portion: left-to-right for horizontal covers, top-to-bottom for vertical covers.
double coverFillFraction(double openFraction, [String deviceClass = '']) {
  return 1.0 - openFraction.clamp(0.0, 1.0);
}

Color coverStatusColor(String state, String deviceClass) {
  switch (state.trim().toLowerCase()) {
    case 'closed':
      return const Color(0xFF34D399);
    case 'opening':
    case 'closing':
      return const Color(0xFF38BDF8);
    case 'open':
      final dc = deviceClass.trim().toLowerCase();
      if (dc == 'garage' || dc == 'gate' || dc == 'door') {
        return const Color(0xFFFB7185);
      }
      return const Color(0xFFFF9500);
    default:
      return const Color(0xFF94A3B8);
  }
}

IconData coverStatusIcon(String state, String deviceClass) {
  final isClosed = state.trim().toLowerCase() == 'closed';
  switch (deviceClass.trim().toLowerCase()) {
    case 'garage':
      return isClosed ? Icons.garage : Icons.garage_outlined;
    case 'curtain':
      return isClosed ? Icons.curtains_closed : Icons.curtains;
    case 'blind':
    case 'shade':
    case 'shutter':
      return isClosed ? Icons.blinds_closed : Icons.blinds;
    case 'door':
    case 'gate':
      return isClosed ? Icons.door_front_door : Icons.meeting_room;
    case 'window':
      return Icons.window;
    default:
      return isClosed ? Icons.roller_shades_closed : Icons.roller_shades;
  }
}

/// Read-only 1u/2u/3u card for Home Assistant `cover.*` entities with dimmer-style position fill.
class CoverCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;

  const CoverCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final dc = entity?.deviceClass ?? '';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : coverStatusColor(rawState, dc));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : 'Cover');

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
            Icon(isUnlisted ? Icons.lock_outline : Icons.blinds_closed, color: statusColor, size: 24),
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
    final rawPos = attrs['current_position'];
    final int? posPct = rawPos is num ? rawPos.round().clamp(0, 100) : null;
    final double openFraction = posPct != null
        ? posPct / 100.0
        : (rawState.trim().toLowerCase() == 'open'
            ? 1.0
            : (rawState.trim().toLowerCase() == 'closed' ? 0.0 : 0.5));
    final bool isHorizontal = coverIsHorizontal(dc);
    final double fillFraction = coverFillFraction(openFraction, dc);
    final bool hasFill = fillFraction > 0.0;
    final bool isActive = hasFill || openFraction > 0.0;
    final Color activeBorder = Color.lerp(statusColor, Colors.white, 0.25) ?? statusColor;
    final Color activeContrastFg = TileSlotPage.contrastForegroundFor(statusColor);
    final bool lightFg = !hasFill || fillFraction < 0.48;
    final Color fg = lightFg ? Colors.white : activeContrastFg;
    final Color subFg = lightFg ? Colors.white70 : activeContrastFg;

    final rawTilt = attrs['current_tilt_position'];
    final String tiltStr = rawTilt is num ? 'Tilt ${rawTilt.round().clamp(0, 100)}%' : '';
    final String statusLabel = coverStatusLabel(rawState, wordsOf(entity));
    final String valueLabel = posPct != null ? '$statusLabel • $posPct%' : statusLabel;
    final IconData icon = coverStatusIcon(rawState, dc);

    return CustomPaint(
      key: const Key('cover_card'),
      painter: _CoverBackdropPainter(
        isActive: isActive,
        fillFraction: fillFraction,
        fillColor: statusColor,
        borderColor: isActive ? activeBorder : const Color(0xFF38383F),
        horizontal: isHorizontal,
      ),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          horizontal: 10.0,
          vertical: slot.size == WidgetSize.small ? 6.0 : 10.0,
        ),
        child: _buildBody(
          title: title,
          icon: icon,
          fg: fg,
          subFg: subFg,
          valueLabel: valueLabel,
          tiltStr: tiltStr,
        ),
      ),
    );
  }

  Widget _buildBody({
    required String title,
    required IconData icon,
    required Color fg,
    required Color subFg,
    required String valueLabel,
    required String tiltStr,
  }) {
    if (slot.size == WidgetSize.small) {
      return Row(
        children: [
          Icon(icon, color: fg, size: 26),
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
                  style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                Text(
                  valueLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: subFg, fontSize: 13, fontWeight: FontWeight.w700),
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
        Icon(icon, color: fg, size: iconSize),
        const SizedBox(height: 6),
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          valueLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: subFg, fontSize: valueFont, fontWeight: FontWeight.w700),
        ),
        if (tiltStr.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            tiltStr,
            maxLines: 1,
            style: TextStyle(color: subFg, fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ],
    );
  }
}

class _CoverBackdropPainter extends CustomPainter {
  final bool isActive;
  final double fillFraction;
  final Color fillColor;
  final Color borderColor;
  final bool horizontal;

  const _CoverBackdropPainter({
    required this.isActive,
    required this.fillFraction,
    required this.fillColor,
    required this.borderColor,
    required this.horizontal,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(14.0));

    canvas.drawRRect(rrect, Paint()..color = const Color(0xFF222226));

    if (fillFraction > 0) {
      final frac = fillFraction.clamp(0.0, 1.0);
      canvas.save();
      canvas.clipRRect(rrect, doAntiAlias: false);
      if (horizontal) {
        final w = (size.width * frac).clamp(0.0, size.width);
        canvas.drawRect(Rect.fromLTWH(0, 0, w, size.height), Paint()..color = fillColor);
      } else {
        final h = (size.height * frac).clamp(0.0, size.height);
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, h), Paint()..color = fillColor);
      }
      canvas.restore();
    }

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isActive ? 2.0 : 1.5,
    );
  }

  @override
  bool shouldRepaint(_CoverBackdropPainter oldDelegate) {
    return oldDelegate.isActive != isActive ||
        oldDelegate.fillFraction != fillFraction ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.borderColor != borderColor ||
        oldDelegate.horizontal != horizontal;
  }
}

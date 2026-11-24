import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

const Color _kOpen = Color(0xFF38BDF8);
const Color _kOpenGas = Color(0xFFFF9500);
const Color _kClosed = Color(0xFF34D399);
const Color _kMoving = Color(0xFF2DD4BF);
const Color _kOther = Color(0xFF94A3B8);

String _norm(String state) => state.trim().toLowerCase();

/// `Open`, `Closed`, `Opening`, `Closing`; `Offline` when Home Assistant cannot reach it and `No value` when it has
/// not reported yet.
/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String valveStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('valve.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (_norm(state)) {
    case 'unavailable':
      return t('state.offline');
    case '':
    case 'unknown':
      return t('state.no_value');
    default:
      return state.trim();
  }
}

/// How far open it is, 0-100, for a valve that reports a position (`current_position`). Null for one that only opens
/// and closes (it has no percentage to show), and when Home Assistant has no state for it.
int? valvePosition(String state, Map<String, dynamic> attrs) {
  final s = _norm(state);
  if (s == 'unavailable' || s == 'unknown' || s.isEmpty) return null;
  final raw = attrs['current_position'];
  return raw is num ? raw.round().clamp(0, 100) : null;
}

/// Closed is green (nothing flows), open is blue (amber for a gas valve), on the move teal, anything else gray.
Color valveColor(String state, String deviceClass) {
  switch (_norm(state)) {
    case 'closed':
      return _kClosed;
    case 'opening':
    case 'closing':
      return _kMoving;
    case 'open':
      return _norm(deviceClass) == 'gas' ? _kOpenGas : _kOpen;
    default:
      return _kOther;
  }
}

IconData valveFallbackIcon(String state, String deviceClass) {
  if (_norm(deviceClass) == 'gas') return Icons.local_fire_department;
  return _norm(state) == 'closed' ? Icons.water_drop_outlined : Icons.water_drop;
}

/// Read-only 1u/2u/3u card for Home Assistant `valve.*` entities: its state, and how far open it is when it reports a
/// position (a valve that only opens and closes has no percentage). The icon is Home Assistant's own (`mdi:valve-open`, `mdi:valve-closed`, `mdi:meter-gas`).
class ValveCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;

  const ValveCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final state = entity?.state ?? '';
    final dc = entity?.deviceClass ?? '';
    final attrs = entity?.attributes ?? const <String, dynamic>{};
    final color = isUnlisted ? const Color(0xFFFB7185) : (hasCustomAccent ? accentColor : valveColor(state, dc));
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.valve'));

    if (isUnlisted || entity == null) {
      return Container(
        key: const Key('valve_card'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: isUnlisted ? color.withValues(alpha: 0.14) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(color: isUnlisted ? color.withValues(alpha: 0.72) : const Color(0xFF26262A)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.water_drop_outlined, color: color, size: 24),
            const SizedBox(height: 4),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
              style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    return Container(
      key: const Key('valve_card'),
      width: double.infinity,
      decoration: cardBackdrop(null),
      padding: slot.size == WidgetSize.small
          ? const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0)
          : const EdgeInsets.fromLTRB(10.0, 6.0, 10.0, 10.0),
      child: _buildBody(name: name, state: state, dc: dc, attrs: attrs, color: color),
    );
  }

  Widget _buildBody({
    required String name,
    required String state,
    required String dc,
    required Map<String, dynamic> attrs,
    required Color color,
  }) {
    final icon = LightIcon(
      key: const Key('valve_icon'),
      iconSvgPath: entity!.iconSvg,
      color: color,
      size: slot.size == WidgetSize.large ? 64 : (slot.size == WidgetSize.medium ? 44 : 26),
      fallbackIcon: valveFallbackIcon(state, dc),
    );
    if (slot.size == WidgetSize.small) {
      final pos = valvePosition(state, attrs);
      return Row(
        children: [
          icon,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The name has the whole width; the state and the percentage share the line under it.
                MarqueeText(
                  text: name,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                Row(
                  children: [
                    Expanded(
                      child: MarqueeText(
                        key: const Key('valve_card_line'),
                        text: valveStatusLabel(state, wordsOf(entity)),
                        style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                    // The percentage is its own piece, so it is always whole and never scrolls away.
                    if (pos != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        '$pos%',
                        key: const Key('valve_card_percent'),
                        maxLines: 1,
                        style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700),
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

    final large = slot.size == WidgetSize.large;
    final pos = valvePosition(state, attrs);
    // The position is the big number, with the status under it; with no position (offline, moving without one) the
    // status is the headline.
    final headline = pos != null ? '$pos%' : valveStatusLabel(state, wordsOf(entity));
    final showStatus = pos != null;
    return LayoutBuilder(
      builder: (context, box) => Align(
        alignment: const Alignment(0, -0.2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: box.maxWidth,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(height: 6),
                MarqueeText(
                  text: name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  headline,
                  key: const Key('valve_card_headline'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: large ? 28 : 22, fontWeight: FontWeight.w700),
                ),
                if (showStatus) ...[
                  const SizedBox(height: 2),
                  Text(
                    valveStatusLabel(state, wordsOf(entity)),
                    key: const Key('valve_card_status'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white70, fontSize: large ? 14 : 12, fontWeight: FontWeight.w600),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

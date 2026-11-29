import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

/// `home` -> Home, `not_home` -> Away, a zone name stays as sent.
/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String personStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('person.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  final s = state.trim();
  switch (s.toLowerCase()) {
    case '':
    case 'unknown':
    case 'unavailable':
      return t('state.unknown');
    default:
      return s;
  }
}

bool _isUnknown(String state) {
  final s = state.trim().toLowerCase();
  return s.isEmpty || s == 'unknown' || s == 'unavailable';
}

Color personStatusColor(String state) {
  final s = state.trim().toLowerCase();
  if (s == 'home') return const Color(0xFF34D399);
  if (s == 'not_home') return const Color(0xFF94A3B8);
  if (_isUnknown(s)) return const Color(0xFF64748B);
  return const Color(0xFF38BDF8); // any other zone
}

IconData personStatusIcon(String state) {
  final s = state.trim().toLowerCase();
  if (s == 'home') return Icons.person;
  if (s == 'not_home') return Icons.person_outline;
  if (_isUnknown(s)) return Icons.person_off_outlined;
  return Icons.place_outlined; // any other zone
}

/// How long ago [iso] was, as `now`, `12 min`, `3 h` or `2 d`; empty when [iso] cannot be parsed.
String personSinceLabel(String iso, DateTime now) {
  final at = DateTime.tryParse(iso);
  if (at == null) return '';
  final d = now.difference(at);
  if (d.isNegative || d.inMinutes < 1) return 'now';
  if (d.inMinutes < 60) return t('person.minutes', {'n': d.inMinutes});
  if (d.inHours < 24) return t('person.hours', {'n': d.inHours});
  return t('person.days', {'n': d.inDays});
}

/// Battery percentage (0-100) from the `battery_level` attribute that trackers can carry, or null when absent.
int? personBatteryPercent(Map<String, dynamic> attrs) {
  final raw = attrs['battery_level'];
  final num? n = raw is num ? raw : num.tryParse(raw?.toString() ?? '');
  if (n == null) return null;
  return n.round().clamp(0, 100);
}

/// Red at or below this percentage.
const int kLowBattery = 15;

/// The person's picture in a ring of the status colour, or Home Assistant's icon ([iconSvg], else [icon]) when there is no
/// picture (or it cannot be decoded).
class PersonAvatar extends StatelessWidget {
  final String? picturePath;
  final IconData icon;
  final String iconSvg;
  final Color color;
  final double size;

  const PersonAvatar({
    Key? key,
    required this.picturePath,
    required this.icon,
    this.iconSvg = '',
    required this.color,
    required this.size,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final path = picturePath;
    if (path == null) return LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: color, size: size);
    return Container(
      key: const Key('person_avatar'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 2),
      ),
      child: ClipOval(
        child: Image.file(
          File(path),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) =>
              LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: color, size: size * 0.8),
        ),
      ),
    );
  }
}

/// Read-only 1u/2u/3u card for Home Assistant `person.*` and `device_tracker.*` entities.
/// Shows the zone name only: the integration never sends coordinates to the device.
class PersonCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final DateTime Function() clock;

  const PersonCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.clock = DateTime.now,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : personStatusColor(rawState));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.person'));

    if (isUnlisted || entity == null) {
      final Color bgColor =
          isUnlisted ? statusColor.withValues(alpha: 0.14) : const Color(0xFF161616);
      final Color borderColor =
          isUnlisted ? statusColor.withValues(alpha: 0.72) : const Color(0xFF26262A);
      return Container(
        key: const Key('person_card'),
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
            Icon(Icons.person_outline, color: statusColor, size: 24),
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

    final since = personSinceLabel(entity!.lastChanged, clock());
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('person_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: EdgeInsets.symmetric(
          horizontal: 10.0,
          vertical: slot.size == WidgetSize.small ? 6.0 : 10.0,
        ),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          child: _buildBody(
            title: title,
            icon: personStatusIcon(rawState),
            iconSvg: entity!.iconSvg,
            statusColor: statusColor,
            statusLabel: personStatusLabel(rawState, wordsOf(entity)),
            since: since,
            picturePath: entity!.picturePath,
            battery: personBatteryPercent(entity!.attributes),
          ),
        ),
      ),
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, __, ___) => PersonDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
          clock: clock,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Widget _buildBody({
    required String title,
    required IconData icon,
    required String iconSvg,
    required Color statusColor,
    required String statusLabel,
    required String since,
    required String? picturePath,
    required int? battery,
  }) {
    if (slot.size == WidgetSize.small) {
      return Row(
        children: [
          PersonAvatar(
            picturePath: picturePath,
            icon: icon,
            iconSvg: iconSvg,
            color: statusColor,
            size: picturePath != null ? 46 : 26,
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
                Text(
                  statusLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: statusColor, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final double valueFont = slot.size == WidgetSize.large ? 22 : 18;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (picturePath != null)
          // The picture takes whatever room the text below leaves, as the biggest circle that fits.
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final double side = box.maxWidth < box.maxHeight ? box.maxWidth : box.maxHeight;
                return Center(
                  child: PersonAvatar(
                    picturePath: picturePath,
                    icon: icon,
                    iconSvg: iconSvg,
                    color: statusColor,
                    size: side.isFinite && side > 0 ? side : 52,
                  ),
                );
              },
            ),
          )
        else
          LightIcon(
            iconSvgPath: iconSvg,
            fallbackIcon: icon,
            color: statusColor,
            size: slot.size == WidgetSize.large ? 64 : 46,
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
        Text(
          statusLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: statusColor, fontSize: valueFont, fontWeight: FontWeight.w700),
        ),
        if (since.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            since == 'now' ? t('person.just_now') : t('person.for_since', {'since': since}),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w500),
          ),
        ],
        if (battery != null) ...[
          const SizedBox(height: 2),
          Text(
            t('person.battery_value', {'pct': battery}),
            key: const Key('person_card_battery'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: battery <= kLowBattery ? const Color(0xFFFB7185) : Colors.white60,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ],
    );
  }
}

/// Read-only detail popup for a person. Closes on swipe up, the close button, or 12 s of inactivity.
class PersonDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final DateTime Function() clock;

  const PersonDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
    this.clock = DateTime.now,
  }) : super(key: key);

  @override
  State<PersonDetailsPopup> createState() => _PersonDetailsPopupState();
}

class _PersonDetailsPopupState extends State<PersonDetailsPopup> {
  Timer? _inactivityTimer;

  @override
  void initState() {
    super.initState();
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    super.dispose();
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), _close);
  }

  void _close() {
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.entityListenable;
    if (listenable == null) return _buildWithEntity(widget.entity);
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (context, map, _) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }

  Widget _row(String label, String value, String keyName, {bool scroll = false, Color valueColor = Colors.white}) {
    final style = TextStyle(color: valueColor, fontSize: 13, fontWeight: FontWeight.w700);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          const SizedBox(width: 8),
          Expanded(
            child: scroll
                ? MarqueeText(key: Key(keyName), text: value, textAlign: TextAlign.right, style: style)
                : Text(
                    value,
                    key: Key(keyName),
                    textAlign: TextAlign.right,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final attrs = ent.attributes;
    final statusColor = widget.hasCustomAccent ? widget.accentColor : personStatusColor(ent.state);
    final since = personSinceLabel(ent.lastChanged, widget.clock());
    final sourceName = (attrs['source_name'] ?? '').toString().trim();
    final sourceId = (attrs['source'] ?? '').toString().trim();
    final source = sourceName.isNotEmpty ? sourceName : sourceId;
    final acc = attrs['gps_accuracy'];
    final accuracy = acc is num ? '${acc.round()} m' : '';
    final battery = personBatteryPercent(attrs);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('person_details_popup'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) < -250) _close();
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('person_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.person'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('person_popup_close'),
                        onTap: _close,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Icons.close, color: Colors.white70, size: 16),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [statusColor.withValues(alpha: 0.18), const Color(0xFF141418)],
                        ),
                        borderRadius: BorderRadius.circular(14.0),
                        border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                      ),
                      padding: const EdgeInsets.all(10),
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            PersonAvatar(
                              picturePath: ent.picturePath,
                              icon: personStatusIcon(ent.state),
                              iconSvg: ent.iconSvg,
                              color: statusColor,
                              size: 128,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              personStatusLabel(ent.state, ent.labels),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: statusColor, fontSize: 20, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 12),
                            if (since.isNotEmpty)
                              _row(t('person.since'), since == 'now' ? t('person.just_now') : t('person.since_ago', {'since': since}), 'person_popup_since'),
                            if (battery != null)
                              _row(t('person.battery'), '$battery%', 'person_popup_battery',
                                  valueColor: battery <= kLowBattery ? const Color(0xFFFB7185) : Colors.white),
                            if (source.isNotEmpty) _row(t('person.source'), source, 'person_popup_source', scroll: true),
                            if (accuracy.isNotEmpty) _row(t('person.gps_accuracy'), accuracy, 'person_popup_accuracy'),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

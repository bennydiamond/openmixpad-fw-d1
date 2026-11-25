import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'card_backdrop.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String mediaPlayerStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('media_player.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (state.trim().toLowerCase()) {
    case '':
    case 'unknown':
    case 'unavailable':
      return t('state.unavailable');
    default:
      return state;
  }
}

Color mediaPlayerStatusColor(String state) {
  switch (state.trim().toLowerCase()) {
    case 'playing':
      return const Color(0xFF34D399);
    case 'paused':
      return const Color(0xFFFF9500);
    case 'buffering':
      return const Color(0xFF38BDF8);
    case 'idle':
    case 'standby':
    case 'on':
      return const Color(0xFF94A3B8);
    default:
      return const Color(0xFF64748B); // off, unavailable, unknown
  }
}

IconData mediaPlayerStatusIcon(String state, {String deviceClass = '', String contentType = ''}) {
  final tv = deviceClass.trim().toLowerCase() == 'tv';
  switch (state.trim().toLowerCase()) {
    case 'playing':
      if (tv) return Icons.tv;
      switch (contentType.trim().toLowerCase()) {
        case 'movie':
        case 'tvshow':
        case 'video':
          return Icons.movie_outlined;
      }
      return Icons.music_note;
    case 'paused':
      return Icons.pause_circle_outline;
    case 'buffering':
      return Icons.hourglass_top;
    case 'off':
      return Icons.power_settings_new;
    default:
      return tv ? Icons.tv : Icons.speaker_outlined;
  }
}

/// True while something is loaded, so the title and artist mean something.
bool mediaPlayerIsActive(String state) {
  final s = state.trim().toLowerCase();
  return s == 'playing' || s == 'paused' || s == 'buffering';
}

/// Volume as "NN%", "Muted" when muted, or '' when the player does not say.
String mediaPlayerVolumeText(Map<String, dynamic> attrs) {
  if (attrs['is_volume_muted'] == true) return t('media.muted');
  final v = attrs['volume_level'];
  if (v is! num) return '';
  return '${(v * 100).round().clamp(0, 100)}%';
}

/// The playback modes that are switched on: shuffle, and repeat (all or one). Nothing when both are off, or when the
/// player does not report them. Home Assistant sends `shuffle` as a bool and `repeat` as `off`, `all` or `one`.
List<({IconData icon, String label})> mediaPlayerModes(Map<String, dynamic> attrs) {
  final out = <({IconData icon, String label})>[];
  if (attrs['shuffle'] == true) out.add((icon: Icons.shuffle, label: t('media.shuffle')));
  final repeat = (attrs['repeat'] ?? '').toString().trim().toLowerCase();
  switch (repeat) {
    case '':
    case 'off':
    case 'false':
      break;
    case 'all':
      out.add((icon: Icons.repeat, label: t('media.repeat_all')));
    case 'one':
      out.add((icon: Icons.repeat_one, label: t('media.repeat_one')));
    default:
      out.add((icon: Icons.repeat, label: t('media.repeat')));
  }
  return out;
}

/// A season or episode number as text, or '' when absent.
String _number(dynamic v) {
  if (v is num) return v.round().toString();
  return (v ?? '').toString().trim();
}

/// What is playing, as a main line and a second line. For a series the main line is the series and the second one
/// reads `S1 · E2 · Episode title`; otherwise the main line is the title and the second one the artist.
({String primary, String secondary}) mediaPlayerHeadline(Map<String, dynamic> attrs) {
  final title = (attrs['media_title'] ?? '').toString().trim();
  final series = (attrs['media_series_title'] ?? '').toString().trim();
  if (series.isEmpty) {
    return (primary: title, secondary: (attrs['media_artist'] ?? '').toString().trim());
  }
  final season = _number(attrs['media_season']);
  final episode = _number(attrs['media_episode']);
  final parts = <String>[
    if (season.isNotEmpty) 'S$season',
    if (episode.isNotEmpty) 'E$episode',
    if (title.isNotEmpty) title,
  ];
  return (primary: series, secondary: parts.join(' · '));
}

/// What the popup shows on its single page. The popup never scrolls: what is playing always shows, then the rest in
/// this order while it fits: volume, shuffle/repeat, album, source, app. The art gets what is left, and what is
/// left after that is spacing.
class MediaPopupPlan {
  final bool volume, modes, album, source, app;
  final double art;
  const MediaPopupPlan({
    required this.volume,
    required this.modes,
    required this.album,
    required this.source,
    required this.app,
    required this.art,
  });
}

// Heights of the popup's parts, a little generous so nothing overflows.
const double kPopupState = 32; // the state label and the gap above it
const double kPopupTitle = 24;
const double kPopupSecondary = 19;
const double kPopupAlbum = 19;
const double kPopupRow = 28;
const double kPopupMaxArt = 128;
const double kPopupMinArt = 64; // optional rows are dropped rather than squeeze the art below this

/// Height of the shuffle/repeat pills. They share one line: the line scales down if they are too wide for it.
double mediaPopupModesHeight(int count) => count <= 0 ? 0 : 42;

MediaPopupPlan planMediaPopup(
  double height, {
  required bool hasTitle,
  required bool hasSecondary,
  required bool hasVolume,
  required int modeCount,
  required bool hasAlbum,
  required bool hasSource,
  required bool hasApp,
}) {
  var used = kPopupState + (hasTitle ? kPopupTitle : 0) + (hasSecondary ? kPopupSecondary : 0) + 8;
  var open = true; // strict priority: once one does not fit, nothing after it is shown
  bool take(bool wanted, double h) {
    if (!wanted || !open) return false;
    if (height - used - h < kPopupMinArt) {
      open = false;
      return false;
    }
    used += h;
    return true;
  }

  final volume = take(hasVolume, kPopupRow);
  final modes = take(modeCount > 0, mediaPopupModesHeight(modeCount));
  final album = take(hasAlbum, kPopupAlbum);
  final source = take(hasSource, kPopupRow);
  final app = take(hasApp, kPopupRow);
  final art = (height - used).clamp(0.0, kPopupMaxArt).toDouble();
  return MediaPopupPlan(
    volume: volume,
    modes: modes,
    album: album,
    source: source,
    app: app,
    art: art,
  );
}

String _text(Map<String, dynamic> attrs, String key) => (attrs[key] ?? '').toString().trim();

/// The album art as a rounded square, or [icon] when there is none (or it cannot be loaded).
class MediaArt extends StatelessWidget {
  final String? picturePath;
  final IconData icon;
  final Color color;
  final double size;

  const MediaArt({
    Key? key,
    required this.picturePath,
    required this.icon,
    required this.color,
    required this.size,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final path = picturePath;
    if (path == null) return Icon(icon, color: color, size: size);
    return Container(
      key: const Key('media_art'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.14),
        border: Border.all(color: color.withValues(alpha: 0.6), width: 1.5),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.12),
        child: Image.file(
          File(path),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => Icon(icon, color: color, size: size * 0.8),
        ),
      ),
    );
  }
}

/// Read-only 1u/2u/3u card for Home Assistant `media_player.*` entities: what is playing, and the album art.
class MediaPlayerCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const MediaPlayerCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : mediaPlayerStatusColor(rawState));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.media_player'));

    if (isUnlisted || entity == null) {
      final Color bgColor = isUnlisted ? statusColor.withValues(alpha: 0.14) : const Color(0xFF161616);
      final Color borderColor = isUnlisted ? statusColor.withValues(alpha: 0.72) : const Color(0xFF26262A);
      return Container(
        key: const Key('media_player_card'),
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
            Icon(Icons.speaker_outlined, color: statusColor, size: 24),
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

    final attrs = entity!.attributes;
    final active = mediaPlayerIsActive(rawState);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('media_player_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: EdgeInsets.symmetric(
          horizontal: 10.0,
          vertical: slot.size == WidgetSize.small ? 6.0 : 10.0,
        ),
        child: _buildBody(
          title: title,
          icon: mediaPlayerStatusIcon(rawState,
              deviceClass: entity!.deviceClass, contentType: _text(attrs, 'media_content_type')),
          statusColor: statusColor,
          statusLabel: mediaPlayerStatusLabel(rawState, wordsOf(entity)),
          mediaTitle: active ? mediaPlayerHeadline(attrs).primary : '',
          artist: active ? mediaPlayerHeadline(attrs).secondary : '',
          picturePath: entity!.picturePath,
          playing: rawState.trim().toLowerCase() != 'paused',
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
        pageBuilder: (_, __, ___) => MediaPlayerDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Widget _buildBody({
    required String title,
    required IconData icon,
    required Color statusColor,
    required String statusLabel,
    required String mediaTitle,
    required String artist,
    required String? picturePath,
    required bool playing,
  }) {
    if (slot.size == WidgetSize.small) {
      // The track while it plays; otherwise the state, so "Paused" and "Off" are never hidden.
      final line = playing && mediaTitle.isNotEmpty ? mediaTitle : statusLabel;
      return Row(
        children: [
          MediaArt(picturePath: picturePath, icon: icon, color: statusColor, size: picturePath != null ? 46 : 26),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MarqueeText(
                  text: title,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                MarqueeText(
                  text: line,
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
          // The art takes whatever room the text below leaves, as the biggest square that fits.
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final double side = box.maxWidth < box.maxHeight ? box.maxWidth : box.maxHeight;
                return Center(
                  child: MediaArt(
                    picturePath: picturePath,
                    icon: icon,
                    color: statusColor,
                    size: side.isFinite && side > 0 ? side : 52,
                  ),
                );
              },
            ),
          )
        else
          Icon(icon, color: statusColor, size: slot.size == WidgetSize.large ? 64 : 46),
        const SizedBox(height: 6),
        MarqueeText(
          text: title,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        MarqueeText(
          text: statusLabel,
          textAlign: TextAlign.center,
          style: TextStyle(color: statusColor, fontSize: valueFont, fontWeight: FontWeight.w700),
        ),
        if (mediaTitle.isNotEmpty) ...[
          const SizedBox(height: 2),
          MarqueeText(
            key: const Key('media_card_title'),
            text: mediaTitle,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
        if (artist.isNotEmpty) ...[
          const SizedBox(height: 1),
          MarqueeText(
            key: const Key('media_card_artist'),
            text: artist,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w500),
          ),
        ],
      ],
    );
  }
}

/// Read-only detail popup for a media player. Closes on swipe up, the close button, or 12 s of inactivity.
class MediaPlayerDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const MediaPlayerDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<MediaPlayerDetailsPopup> createState() => _MediaPlayerDetailsPopupState();
}

class _MediaPlayerDetailsPopupState extends State<MediaPlayerDetailsPopup> {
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

  Widget _row(String label, String value, String keyName) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            // The label takes the width it needs, but never more than 60% of the line, so the value always has room.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * 0.6),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: MarqueeText(
                key: Key(keyName),
                text: value,
                textAlign: TextAlign.right,
                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final attrs = ent.attributes;
    final statusColor = widget.hasCustomAccent ? widget.accentColor : mediaPlayerStatusColor(ent.state);
    final active = mediaPlayerIsActive(ent.state);
    final headline = mediaPlayerHeadline(attrs);
    final mediaTitle = active ? headline.primary : '';
    final artist = active ? headline.secondary : '';
    final album = active ? _text(attrs, 'media_album_name') : '';
    final volume = mediaPlayerVolumeText(attrs);
    final source = _text(attrs, 'source');
    final app = _text(attrs, 'app_name');
    final modes = mediaPlayerModes(attrs);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('media_player_details_popup'),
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
                          key: const Key('media_player_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.media_player'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('media_player_popup_close'),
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
                      child: LayoutBuilder(
                        builder: (context, box) {
                          final plan = planMediaPopup(
                            box.maxHeight,
                            hasTitle: mediaTitle.isNotEmpty,
                            hasSecondary: artist.isNotEmpty,
                            hasVolume: volume.isNotEmpty,
                            modeCount: modes.length,
                            hasAlbum: album.isNotEmpty,
                            hasSource: source.isNotEmpty,
                            hasApp: app.isNotEmpty,
                          );
                          final hasPicture = ent.picturePath != null;
                          return Column(
                            children: [
                              MediaArt(
                                picturePath: ent.picturePath,
                                icon: mediaPlayerStatusIcon(ent.state,
                                    deviceClass: ent.deviceClass, contentType: _text(attrs, 'media_content_type')),
                                color: statusColor,
                                size: hasPicture ? plan.art : (plan.art < 56 ? plan.art : 56),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                mediaPlayerStatusLabel(ent.state, ent.labels),
                                style: TextStyle(color: statusColor, fontSize: 18, fontWeight: FontWeight.w700),
                              ),
                              if (mediaTitle.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                MarqueeText(
                                  key: const Key('media_popup_media_title'),
                                  text: mediaTitle,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                                ),
                              ],
                              if (artist.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                MarqueeText(
                                  key: const Key('media_popup_artist'),
                                  text: artist,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ],
                              if (plan.album) ...[
                                const SizedBox(height: 3),
                                MarqueeText(
                                  key: const Key('media_popup_album'),
                                  text: album,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                                ),
                              ],
                              const Spacer(),
                              if (plan.modes) ...[
                                // One line, scaled down to the width if need be, so the pills never clip. With
                                // both on, "Repeat all" shortens to "All": its icon already says repeat.
                                FittedBox(
                                  key: const Key('media_popup_modes'),
                                  fit: BoxFit.scaleDown,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      for (var i = 0; i < modes.length; i++) ...[
                                        if (i > 0) const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: statusColor.withValues(alpha: 0.22),
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(color: statusColor),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(modes[i].icon, color: Colors.white, size: 13),
                                              const SizedBox(width: 4),
                                              Text(
                                                modes.length > 1 && modes[i].label == t('media.repeat_all')
                                                    ? t('media.repeat_all_short')
                                                    : (modes.length > 1 && modes[i].label == t('media.repeat_one')
                                                        ? t('media.repeat_one_short')
                                                        : modes[i].label),
                                                style: const TextStyle(
                                                    color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],
                              if (plan.volume) _row(t('media.volume'), volume, 'media_popup_volume'),
                              if (plan.source) _row(t('media.source'), source, 'media_popup_source'),
                              if (plan.app) _row(t('media.app'), app, 'media_popup_app'),
                            ],
                          );
                        },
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

import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import '../services/ui_ipc_service.dart';
import 'marquee_text.dart';
import 'card_backdrop.dart';
import 'popup_swipe.dart';
import 'status_icon_animator.dart';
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

String _filenameFromContentId(String contentId) {
  final trimmed = contentId.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri != null && uri.pathSegments.isNotEmpty) {
    for (final seg in uri.pathSegments.reversed) {
      if (seg.isNotEmpty) {
        try {
          return Uri.decodeComponent(seg);
        } catch (_) {
          return seg;
        }
      }
    }
  }
  final clean = trimmed.split('?').first.split('#').first;
  final slash = clean.lastIndexOf('/');
  return slash >= 0 ? clean.substring(slash + 1) : clean;
}

/// What is playing, as a main line and a second line. For a series the main line is the series and the second one
/// reads `S1 · E2 · Episode title`; otherwise the main line is the title (falling back to the filename of
/// `media_content_id`) and the second one the artist.
({String primary, String secondary}) mediaPlayerHeadline(Map<String, dynamic> attrs) {
  final rawTitle = (attrs['media_title'] ?? '').toString().trim();
  final series = (attrs['media_series_title'] ?? '').toString().trim();
  if (series.isEmpty) {
    final title = rawTitle.isNotEmpty ? rawTitle : _filenameFromContentId((attrs['media_content_id'] ?? '').toString());
    return (primary: title, secondary: (attrs['media_artist'] ?? '').toString().trim());
  }
  final season = _number(attrs['media_season']);
  final episode = _number(attrs['media_episode']);
  final parts = <String>[
    if (season.isNotEmpty) 'S$season',
    if (episode.isNotEmpty) 'E$episode',
    if (rawTitle.isNotEmpty) rawTitle,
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
  final bool animate;

  const MediaArt({
    Key? key,
    required this.picturePath,
    required this.icon,
    required this.color,
    required this.size,
    this.animate = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final path = picturePath;
    if (path == null) {
      return StatusIconAnimator(
        motion: animate ? IconMotion.pulse : null,
        child: Icon(icon, color: color, size: size),
      );
    }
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

/// Steps [curPct] up to the next multiple of 5 (e.g. 62 -> 65, 65 -> 70), clamped to 100.
int stepVolumeUpPct(int curPct) {
  final clamped = curPct.clamp(0, 100);
  return (((clamped ~/ 5) + 1) * 5).clamp(0, 100);
}

/// Steps [curPct] down to the previous multiple of 5 (e.g. 62 -> 60, 60 -> 55), clamped to 0.
int stepVolumeDownPct(int curPct) {
  final clamped = curPct.clamp(0, 100);
  if (clamped <= 0) return 0;
  return (((clamped - 1) ~/ 5) * 5).clamp(0, 100);
}

/// Shared speaker/media volume control (percentage/Muted readout, 5%-snapping up/down buttons with hold-to-repeat,
/// mute toggle), used by both the Quick Settings volume popup and the Media Player popup's volume page.
class MediaVolumeControl extends StatefulWidget {
  final int volumePct;
  final bool muted;
  final ValueChanged<int>? onSetVolumePct;
  final ValueChanged<bool>? onVolumeStep;
  final String? displayLevelText;
  final ValueChanged<bool>? onToggleMute;
  final String? title;
  final Key? levelKey;
  final Key? upKey;
  final Key? downKey;
  final Key? muteKey;
  final Color accentColor;

  const MediaVolumeControl({
    Key? key,
    required this.volumePct,
    required this.muted,
    this.onSetVolumePct,
    this.onVolumeStep,
    this.displayLevelText,
    this.onToggleMute,
    this.title,
    this.levelKey,
    this.upKey,
    this.downKey,
    this.muteKey,
    this.accentColor = const Color(0xFF38BDF8),
  }) : super(key: key);

  @override
  State<MediaVolumeControl> createState() => _MediaVolumeControlState();
}

class _MediaVolumeControlState extends State<MediaVolumeControl> {
  Timer? _holdDelayTimer;
  Timer? _repeatTimer;
  late int _livePct;
  late bool _liveMuted;

  @override
  void initState() {
    super.initState();
    _livePct = widget.volumePct;
    _liveMuted = widget.muted;
  }

  @override
  void didUpdateWidget(covariant MediaVolumeControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_repeatTimer == null && _holdDelayTimer == null) {
      _livePct = widget.volumePct;
      _liveMuted = widget.muted;
    }
  }

  @override
  void dispose() {
    _stopHold();
    super.dispose();
  }

  void _stopHold() {
    _holdDelayTimer?.cancel();
    _holdDelayTimer = null;
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  bool get _isStepOnly => widget.onSetVolumePct == null && widget.onVolumeStep != null;

  void _step(bool up) {
    if (_isStepOnly) {
      if (widget.muted) {
        setState(() => _liveMuted = false);
      }
      widget.onVolumeStep!(up);
      return;
    }
    final onSet = widget.onSetVolumePct;
    if (onSet == null) return;
    if (up && !_liveMuted && _livePct >= 100) return;
    if (!up && !_liveMuted && _livePct <= 0) return;
    final next = up ? stepVolumeUpPct(_livePct) : stepVolumeDownPct(_livePct);
    final wasMuted = _liveMuted;
    setState(() {
      _livePct = next;
      _liveMuted = false;
    });
    if (wasMuted) widget.onToggleMute?.call(false);
    onSet(next);
  }

  void _startHold(bool up) {
    _stopHold();
    _step(up);
    _holdDelayTimer = Timer(const Duration(milliseconds: 380), () {
      _repeatTimer = Timer.periodic(const Duration(milliseconds: 140), (_) {
        if (!mounted) {
          _stopHold();
          return;
        }
        if (!_isStepOnly && ((up && !_liveMuted && _livePct >= 100) || (!up && !_liveMuted && _livePct <= 0))) {
          _stopHold();
          return;
        }
        _step(up);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool canUp = _isStepOnly || (widget.onSetVolumePct != null && (_liveMuted || _livePct < 100));
    final bool canDown = _isStepOnly || (widget.onSetVolumePct != null && (_liveMuted || _livePct > 0));
    final String levelText = _liveMuted
        ? t('main.muted_upper')
        : (widget.displayLevelText != null ? widget.displayLevelText! : '$_livePct%');
    return Column(
      children: [
        if (widget.title != null && widget.title!.isNotEmpty) ...[
          Text(
            widget.title!,
            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
        ],
        Text(
          levelText,
          key: widget.levelKey,
          style: TextStyle(
            color: _liveMuted ? const Color(0xFFFCA5A5) : widget.accentColor,
            fontSize: 22,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: GestureDetector(
            key: widget.upKey,
            behavior: HitTestBehavior.opaque,
            onTapDown: canUp ? (_) => _startHold(true) : null,
            onTapUp: (_) => _stopHold(),
            onTapCancel: _stopHold,
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: canUp ? Colors.white12 : Colors.white10,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: canUp ? Colors.white24 : Colors.white10),
              ),
              child: Center(
                child: Icon(
                  Icons.keyboard_arrow_up,
                  color: canUp ? Colors.white : Colors.white24,
                  size: 42,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: GestureDetector(
            key: widget.downKey,
            behavior: HitTestBehavior.opaque,
            onTapDown: canDown ? (_) => _startHold(false) : null,
            onTapUp: (_) => _stopHold(),
            onTapCancel: _stopHold,
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: canDown ? Colors.white12 : Colors.white10,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: canDown ? Colors.white24 : Colors.white10),
              ),
              child: Center(
                child: Icon(
                  Icons.keyboard_arrow_down,
                  color: canDown ? Colors.white : Colors.white24,
                  size: 42,
                ),
              ),
            ),
          ),
        ),
        if (widget.onToggleMute != null) ...[
          const SizedBox(height: 12),
          GestureDetector(
            key: widget.muteKey,
            behavior: HitTestBehavior.opaque,
            onTap: () {
              final nextMute = !_liveMuted;
              setState(() => _liveMuted = nextMute);
              widget.onToggleMute!(nextMute);
            },
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: _liveMuted ? const Color(0x2E38BDF8) : const Color(0x2EEF4444),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _liveMuted ? const Color(0x8838BDF8) : const Color(0x88EF4444),
                  width: 1,
                ),
              ),
              child: Text(
                _liveMuted ? t('main.unmute') : t('main.mute'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: _liveMuted ? const Color(0xFF7DD3FC) : const Color(0xFFFCA5A5),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Normalized capability set for a local or remote `media_player` entity.
class MediaPlayerCapabilities {
  final Set<String> capabilities;

  const MediaPlayerCapabilities(this.capabilities);

  factory MediaPlayerCapabilities.local({bool active = true}) => MediaPlayerCapabilities({
        if (active) ...{'play', 'pause', 'stop', 'next_track', 'previous_track'},
        'volume_set',
        'volume_mute',
        'shuffle_set',
        'repeat_set',
      });

  factory MediaPlayerCapabilities.fromHaEntity(HaEntityState ent) => MediaPlayerCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canPlay => has('play');
  bool get canPause => has('pause');
  bool get canPlayPause => canPlay || canPause;
  bool get canStop => has('stop');
  bool get canNext => has('next_track');
  bool get canPrevious => has('previous_track');
  bool get canSeek => has('seek');
  bool get canVolumeSet => has('volume_set');
  bool get canVolumeStep => has('volume_step');
  bool get canVolume => canVolumeSet || canVolumeStep;
  bool get canMute => has('volume_mute');
  bool get canTurnOn => has('turn_on');
  bool get canTurnOff => has('turn_off');
  bool get canSelectSource => has('select_source');
  bool get canSelectSoundMode => has('select_sound_mode');
  bool get canShuffle => has('shuffle_set');
  bool get canRepeat => has('repeat_set');
  bool get isEmpty => capabilities.isEmpty;
  bool get hasAnyInteractive =>
      canPlayPause ||
      canStop ||
      canNext ||
      canPrevious ||
      canVolume ||
      canMute ||
      canTurnOn ||
      canTurnOff ||
      canShuffle ||
      canRepeat ||
      canSelectSource ||
      canSelectSoundMode;
}

/// Formats reported sound level for step-only volume entities: `%` -> `dB` -> supplied scale+unit -> `--`.
String formatRemoteVolumeText(Map<String, dynamic> attrs) {
  final volLevel = attrs['volume_level'];
  if (volLevel is num) return '${(volLevel * 100).round().clamp(0, 100)}%';
  final db = attrs['volume_db'];
  if (db is num) return '${db is int ? db : db.toStringAsFixed(1)} dB';
  final raw = attrs['sound_level'] ?? attrs['volume'];
  if (raw is num) {
    final unit = (attrs['volume_unit'] ?? attrs['unit'] ?? '').toString().trim();
    final val = raw is int ? '$raw' : raw.toStringAsFixed(1);
    return unit.isNotEmpty ? '$val $unit' : val;
  }
  return '--';
}

/// Action callbacks for a controllable [MediaPlayerCard] and [MediaPlayerDetailsPopup] (both local and remote HA
/// `media_player` entities). When null, the card and popup stay read-only.
class MediaPlayerControls {
  final MediaPlayerCapabilities? capabilities;
  final VoidCallback? onPlayPause;
  final VoidCallback? onStop;
  final ValueChanged<double>? onVolumeSet;
  final ValueChanged<bool>? onVolumeStep;
  final ValueChanged<bool>? onMuteToggle;
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;
  final ValueChanged<bool>? onShuffleToggle;
  final VoidCallback? onRepeatCycle;
  final VoidCallback? onTurnOn;
  final VoidCallback? onTurnOff;
  final ValueChanged<String>? onSelectSource;
  final ValueChanged<String>? onSelectSoundMode;
  final bool canPlayPause;
  final bool canStop;
  final bool canVolume;
  final bool canVolumeStep;
  final bool canMute;
  final bool canNext;
  final bool canPrevious;
  final bool canShuffle;
  final bool canRepeat;
  final bool canTurnOn;
  final bool canTurnOff;
  final bool canSelectSource;
  final bool canSelectSoundMode;
  final MediaPlayerControls Function(HaEntityState ent)? forEntity;

  const MediaPlayerControls({
    this.capabilities,
    this.forEntity,
    this.onPlayPause,
    this.onStop,
    this.onVolumeSet,
    this.onVolumeStep,
    this.onMuteToggle,
    this.onNext,
    this.onPrevious,
    this.onShuffleToggle,
    this.onRepeatCycle,
    this.onTurnOn,
    this.onTurnOff,
    this.onSelectSource,
    this.onSelectSoundMode,
    this.canPlayPause = true,
    this.canStop = true,
    this.canVolume = true,
    this.canVolumeStep = false,
    this.canMute = true,
    this.canNext = false,
    this.canPrevious = false,
    this.canShuffle = false,
    this.canRepeat = false,
    this.canTurnOn = false,
    this.canTurnOff = false,
    this.canSelectSource = false,
    this.canSelectSoundMode = false,
  });

  MediaPlayerCapabilities effectiveCapabilities() {
    if (capabilities != null) return capabilities!;
    return MediaPlayerCapabilities({
      if (canPlayPause) ...{'play', 'pause'},
      if (canStop) 'stop',
      if (canVolume) 'volume_set',
      if (canVolumeStep) 'volume_step',
      if (canMute) 'volume_mute',
      if (canNext) 'next_track',
      if (canPrevious) 'previous_track',
      if (canShuffle) 'shuffle_set',
      if (canRepeat) 'repeat_set',
      if (canTurnOn) 'turn_on',
      if (canTurnOff) 'turn_off',
      if (canSelectSource) 'select_source',
      if (canSelectSoundMode) 'select_sound_mode',
    });
  }

  /// Builds live controls for a Home Assistant `media_player` entity via the `ha_action` relay.
  factory MediaPlayerControls.forHaEntity(
    HaEntityState ent, {
    MediaPlayerCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? MediaPlayerCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'media_player', service, data);
      }
    }

    final stateLower = ent.state.trim().toLowerCase();
    final currentRepeat = (ent.attributes['repeat'] ?? 'off').toString().trim().toLowerCase();
    final nextRepeat = currentRepeat == 'off' ? 'all' : (currentRepeat == 'all' ? 'one' : 'off');

    return MediaPlayerControls(
      capabilities: caps,
      forEntity: (nextEnt) => MediaPlayerControls.forHaEntity(nextEnt, capabilities: caps, dispatch: dispatch),
      canPlayPause: caps.canPlayPause,
      canStop: caps.canStop,
      canVolume: caps.canVolume,
      canVolumeStep: caps.canVolumeStep,
      canMute: caps.canMute,
      canNext: caps.canNext,
      canPrevious: caps.canPrevious,
      canShuffle: caps.canShuffle,
      canRepeat: caps.canRepeat,
      canTurnOn: caps.canTurnOn,
      canTurnOff: caps.canTurnOff,
      canSelectSource: caps.canSelectSource,
      canSelectSoundMode: caps.canSelectSoundMode,
      onPlayPause: caps.canPlayPause
          ? () {
              if (stateLower == 'playing') {
                send(caps.canPause ? 'media_pause' : 'media_play_pause');
              } else {
                send(caps.canPlay ? 'media_play' : 'media_play_pause');
              }
            }
          : null,
      onStop: caps.canStop ? () => send('media_stop') : null,
      onVolumeSet: caps.canVolumeSet ? (level) => send('volume_set', {'volume_level': level}) : null,
      onVolumeStep: caps.canVolumeStep ? (up) => send(up ? 'volume_up' : 'volume_down') : null,
      onMuteToggle: caps.canMute ? (muted) => send('volume_mute', {'is_volume_muted': muted}) : null,
      onNext: caps.canNext ? () => send('media_next_track') : null,
      onPrevious: caps.canPrevious ? () => send('media_previous_track') : null,
      onShuffleToggle: caps.canShuffle ? (shuffle) => send('shuffle_set', {'shuffle': shuffle}) : null,
      onRepeatCycle: caps.canRepeat ? () => send('repeat_set', {'repeat': nextRepeat}) : null,
      onTurnOn: caps.canTurnOn ? () => send('turn_on') : null,
      onTurnOff: caps.canTurnOff ? () => send('turn_off') : null,
      onSelectSource: caps.canSelectSource ? (src) => send('select_source', {'source': src}) : null,
      onSelectSoundMode: caps.canSelectSoundMode ? (mode) => send('select_sound_mode', {'sound_mode': mode}) : null,
    );
  }
}

/// Read-only playback progress snapshot in seconds.
class MediaPlayerProgress {
  final double positionSec;
  final double durationSec;

  const MediaPlayerProgress({required this.positionSec, required this.durationSec});

  double get fraction => durationSec > 0 ? (positionSec / durationSec).clamp(0.0, 1.0) : 0.0;

  static String formatSec(double sec) {
    final total = sec.isFinite && sec > 0 ? sec.floor() : 0;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    if (h > 0) {
      return '$h:$mm:$ss';
    }
    return '$m:$ss';
  }
}

/// Computes the current read-only progress for [entity], interpolating elapsed time when playing.
MediaPlayerProgress? mediaPlayerProgress(HaEntityState? entity, {DateTime? now}) {
  if (entity == null || !mediaPlayerIsActive(entity.state)) return null;
  final attrs = entity.attributes;
  final durRaw = attrs['media_duration'];
  final posRaw = attrs['media_position'];
  if (durRaw is! num || durRaw <= 0) return null;
  final double duration = durRaw.toDouble();
  double position = posRaw is num ? posRaw.toDouble() : 0.0;
  if (entity.state.trim().toLowerCase() == 'playing') {
    final updatedRaw = attrs['media_position_updated_at'];
    if (updatedRaw is String && updatedRaw.isNotEmpty) {
      final updatedAt = DateTime.tryParse(updatedRaw);
      if (updatedAt != null) {
        final ref = (now ?? DateTime.now().toUtc());
        final elapsed = ref.difference(updatedAt.toUtc()).inMilliseconds / 1000.0;
        if (elapsed > 0) position += elapsed;
      }
    }
  }
  return MediaPlayerProgress(
    positionSec: position.clamp(0.0, duration),
    durationSec: duration,
  );
}

/// Ticks once per second while [entity] is actively playing with a known duration.
class MediaProgressTicker extends StatefulWidget {
  final HaEntityState? entity;
  final Widget Function(BuildContext context, MediaPlayerProgress? progress) builder;

  const MediaProgressTicker({Key? key, required this.entity, required this.builder}) : super(key: key);

  @override
  State<MediaProgressTicker> createState() => _MediaProgressTickerState();
}

class _MediaProgressTickerState extends State<MediaProgressTicker> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(MediaProgressTicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _syncTimer() {
    final ent = widget.entity;
    final bool shouldTick = ent != null &&
        ent.state.trim().toLowerCase() == 'playing' &&
        (ent.attributes['media_duration'] is num) &&
        ((ent.attributes['media_duration'] as num) > 0);
    if (!shouldTick) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, mediaPlayerProgress(widget.entity));
}

/// Read-only horizontal progress bar with optional elapsed/duration labels.
class MediaProgressBar extends StatelessWidget {
  final MediaPlayerProgress progress;
  final Color color;
  final bool showTimes;

  const MediaProgressBar({
    Key? key,
    required this.progress,
    required this.color,
    this.showTimes = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(2.0),
          child: SizedBox(
            height: 4.0,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Colors.white12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: progress.fraction,
                    heightFactor: 1.0,
                    child: ColoredBox(color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (showTimes) ...[
          const SizedBox(height: 3),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                MediaPlayerProgress.formatSec(progress.positionSec),
                style: const TextStyle(color: Colors.white60, fontSize: 10, fontWeight: FontWeight.w500),
              ),
              Text(
                MediaPlayerProgress.formatSec(progress.durationSec),
                style: const TextStyle(color: Colors.white60, fontSize: 10, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// 1u/2u/3u card for `media_player.*` entities and the local media player: what is playing, album art, and
/// optional basic play/pause controls on 2u/3u.
class MediaPlayerCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final MediaPlayerControls? controls;

  const MediaPlayerCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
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
    final ctrl = controls;
    return MediaProgressTicker(
      entity: entity,
      builder: (context, progress) {
        final Widget body = Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 10.0,
            vertical: slot.size == WidgetSize.small ? 6.0 : 10.0,
          ),
          child: Stack(
            children: [
              _buildBody(
                title: title,
                icon: mediaPlayerStatusIcon(rawState,
                    deviceClass: entity!.deviceClass, contentType: _text(attrs, 'media_content_type')),
                statusColor: statusColor,
                statusLabel: mediaPlayerStatusLabel(rawState, wordsOf(entity)),
                mediaTitle: active ? mediaPlayerHeadline(attrs).primary : '',
                artist: active ? mediaPlayerHeadline(attrs).secondary : '',
                picturePath: entity!.picturePath,
                playing: rawState.trim().toLowerCase() != 'paused',
                animate: rawState.trim().toLowerCase() == 'playing',
                progress: progress,
                hasPopupIndicator: true,
              ),
              Positioned(
                top: 0,
                right: 0,
                child: Icon(
                  ctrl != null ? Icons.tune : Icons.info_outline,
                  key: Key(ctrl != null ? 'media_card_more_icon' : 'media_card_info_icon'),
                  color: Colors.white54,
                  size: slot.size == WidgetSize.small ? 13 : 16,
                ),
              ),
            ],
          ),
        );
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openDetailsPopup(context),
          onLongPress: (ctrl != null && ctrl.canPlayPause && ctrl.onPlayPause != null) ? ctrl.onPlayPause : null,
          child: Container(
            key: const Key('media_player_card'),
            width: double.infinity,
            decoration: cardBackdrop(null),
            child: slot.size == WidgetSize.small && progress != null
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(14.0),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FractionallySizedBox(
                              widthFactor: progress.fraction,
                              heightFactor: 1.0,
                              child: ColoredBox(
                                key: const Key('media_card_progress_fill'),
                                color: statusColor.withValues(alpha: 0.22),
                              ),
                            ),
                          ),
                        ),
                        body,
                      ],
                    ),
                  )
                : body,
          ),
        );
      },
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => MediaPlayerDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
          controls: controls,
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
    bool animate = false,
    MediaPlayerProgress? progress,
    bool hasPopupIndicator = false,
  }) {
    if (slot.size == WidgetSize.small) {
      // The track while it plays; otherwise the state, so "Paused" and "Off" are never hidden.
      final line = playing && mediaTitle.isNotEmpty ? mediaTitle : statusLabel;
      return Padding(
        padding: EdgeInsets.only(right: hasPopupIndicator ? 16 : 0),
        child: Row(
          children: [
            MediaArt(
              picturePath: picturePath,
              icon: icon,
              color: statusColor,
              size: picturePath != null ? 46 : 26,
              animate: animate,
            ),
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
        ),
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
          StatusIconAnimator(
            motion: animate ? IconMotion.pulse : null,
            child: Icon(icon, color: statusColor, size: slot.size == WidgetSize.large ? 64 : (progress != null ? 38 : 46)),
          ),
        const SizedBox(height: 6),
        MarqueeText(
          text: title,
          textAlign: TextAlign.center,
          maxShrinkFactor: 0.8,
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
        if (progress != null) ...[
          SizedBox(height: slot.size == WidgetSize.medium ? 4 : 6),
          MediaProgressBar(
            key: const Key('media_card_progress'),
            progress: progress,
            color: statusColor,
            showTimes: slot.size == WidgetSize.large,
          ),
        ],
      ],
    );
  }
}

/// Detail popup for a media player. Closes on swipe up, the close button, or 12 s of inactivity.
/// When [controls] is provided, swiping left or right switches between the playback info view and extended controls.
class MediaPlayerDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final MediaPlayerControls? controls;

  const MediaPlayerDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
    this.controls,
  }) : super(key: key);

  @override
  State<MediaPlayerDetailsPopup> createState() => _MediaPlayerDetailsPopupState();
}

class _MediaPlayerDetailsPopupState extends State<MediaPlayerDetailsPopup> {
  Timer? _inactivityTimer;
  PageController? _pageController;
  VoidCallback? _unregisterPopupNav;
  late final MediaPlayerCapabilities _caps;
  late final bool _hasVolumePage;
  late final bool _hasPlaybackPage;
  late final bool _hasOtherPage;
  late final bool _hasSourcePage;
  late final bool _hasSoundModePage;
  int _pageIndex = 0;
  int _sourcePage = 0;
  int _soundModePage = 0;

  int get _pageCount =>
      (_hasVolumePage ? 1 : 0) +
      (_hasPlaybackPage ? 1 : 0) +
      (_hasOtherPage ? 1 : 0) +
      (_hasSourcePage ? 1 : 0) +
      (_hasSoundModePage ? 1 : 0);

  static List<String> _stringList(dynamic raw) {
    if (raw is! List) return const [];
    return raw.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  }

  @override
  void initState() {
    super.initState();
    final ctrl = widget.controls;
    _caps = ctrl?.effectiveCapabilities() ?? const MediaPlayerCapabilities({});
    final attrs = widget.entity.attributes;
    _hasVolumePage = ctrl != null && (_caps.canVolume || _caps.canMute);
    _hasPlaybackPage = ctrl != null && _caps.hasAnyInteractive;
    _hasOtherPage = ctrl != null &&
        (_caps.canShuffle ||
            _caps.canRepeat ||
            _caps.canStop ||
            _caps.canTurnOff ||
            _text(attrs, 'media_album_name').isNotEmpty ||
            _text(attrs, 'source').isNotEmpty ||
            _text(attrs, 'sound_mode').isNotEmpty ||
            _text(attrs, 'app_name').isNotEmpty);
    _hasSourcePage = ctrl != null && _caps.canSelectSource && _stringList(attrs['source_list']).isNotEmpty;
    _hasSoundModePage = ctrl != null && _caps.canSelectSoundMode && _stringList(attrs['sound_mode_list']).isNotEmpty;

    if (_hasPlaybackPage) {
      final count = (_hasVolumePage ? 1 : 0) +
          1 +
          (_hasOtherPage ? 1 : 0) +
          (_hasSourcePage ? 1 : 0) +
          (_hasSoundModePage ? 1 : 0);
      _pageIndex = _hasVolumePage ? 1 : 0;
      _pageController = LoopingPageView.newController(initialPage: _pageIndex, pageCount: count);
    }
    _unregisterPopupNav = PopupNavigation.register(_handleRemotePageStep);
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _unregisterPopupNav?.call();
    _inactivityTimer?.cancel();
    _pageController?.dispose();
    super.dispose();
  }

  bool _handleRemotePageStep(int delta) {
    if (!mounted) return false;
    _resetInactivityTimer();
    final next = PopupNavigation.stepLooping(_pageController, pageCount: _pageCount, delta: delta);
    if (next != _pageIndex) {
      setState(() => _pageIndex = next);
    }
    return true;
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

  Widget _buildInfoPage(
    HaEntityState ent, {
    required Color statusColor,
    required String mediaTitle,
    required String artist,
    required String album,
    required String volume,
    required String source,
    required String app,
    required List<({IconData icon, String label})> modes,
  }) {
    final attrs = ent.attributes;
    return LayoutBuilder(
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
              animate: ent.state.trim().toLowerCase() == 'playing',
            ),
            const SizedBox(height: 10),
            MarqueeText(
              text: mediaPlayerStatusLabel(ent.state, ent.labels),
              textAlign: TextAlign.center,
              maxShrinkFactor: 0.8,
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
                              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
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
    );
  }

  Widget _transportBtn({
    required Key key,
    required IconData icon,
    required bool enabled,
    required VoidCallback? onTap,
    required Color statusColor,
    bool primary = false,
  }) {
    final double size = primary ? 76 : 54;
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onTap : null,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: primary
              ? (enabled ? statusColor.withValues(alpha: 0.25) : Colors.white.withValues(alpha: 0.06))
              : (enabled ? Colors.white.withValues(alpha: 0.10) : Colors.white.withValues(alpha: 0.04)),
          border: Border.all(
            color: primary
                ? (enabled ? statusColor : Colors.white24)
                : (enabled ? Colors.white24 : Colors.white12),
          ),
        ),
        child: Icon(
          icon,
          color: enabled ? Colors.white : Colors.white38,
          size: primary ? 40 : 28,
        ),
      ),
    );
  }

  /// Left page: Shared volume up/down/mute control (supports volume_set and volume_step-only).
  Widget _buildVolumePage(
    HaEntityState ent,
    MediaPlayerControls ctrl, {
    required Color statusColor,
  }) {
    final attrs = ent.attributes;
    final bool muted = attrs['is_volume_muted'] == true;
    final rawVol = attrs['volume_level'];
    final bool canSet = _caps.canVolumeSet && ctrl.onVolumeSet != null;
    final bool canStep = _caps.canVolumeStep && ctrl.onVolumeStep != null;
    final int volPct = (rawVol is num ? (rawVol * 100).round() : 80).clamp(0, 100);

    return KeyedSubtree(
      key: const Key('media_popup_volume_page'),
      child: MediaVolumeControl(
        title: t('media.volume'),
        volumePct: volPct,
        muted: muted,
        accentColor: statusColor,
        levelKey: const Key('media_popup_ctrl_vol_text'),
        upKey: const Key('media_popup_vol_up'),
        downKey: const Key('media_popup_vol_down'),
        muteKey: const Key('media_popup_mute'),
        displayLevelText: (!canSet && canStep) ? formatRemoteVolumeText(attrs) : null,
        onSetVolumePct: canSet
            ? (pct) {
                _resetInactivityTimer();
                ctrl.onVolumeSet!(pct / 100.0);
              }
            : null,
        onVolumeStep: (!canSet && canStep)
            ? (up) {
                _resetInactivityTimer();
                ctrl.onVolumeStep!(up);
              }
            : null,
        onToggleMute: (_caps.canMute && ctrl.onMuteToggle != null)
            ? (nextMute) {
                _resetInactivityTimer();
                ctrl.onMuteToggle!(nextMute);
              }
            : null,
      ),
    );
  }

  /// Center / initial page: Track title/artist + Play/Pause (or Power On when off/standby) + Prev/Next.
  Widget _buildPlaybackPage(
    HaEntityState ent,
    MediaPlayerControls ctrl, {
    required Color statusColor,
    required String mediaTitle,
    required String artist,
  }) {
    final String stateLower = ent.state.trim().toLowerCase();
    final bool isPlaying = stateLower == 'playing';
    final bool isOff = stateLower == 'off' || stateLower == 'standby';
    final bool showTurnOn = isOff && _caps.canTurnOn && ctrl.onTurnOn != null;
    final bool canPrev = _caps.canPrevious && ctrl.onPrevious != null;
    final bool canPlayPause = _caps.canPlayPause && ctrl.onPlayPause != null;
    final bool canNext = _caps.canNext && ctrl.onNext != null;

    return Column(
      key: const Key('media_popup_playback_page'),
      children: [
        if (mediaTitle.isNotEmpty) ...[
          MarqueeText(
            key: const Key('media_popup_media_title'),
            text: mediaTitle,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
          ),
        ],
        if (artist.isNotEmpty) ...[
          const SizedBox(height: 2),
          MarqueeText(
            key: const Key('media_popup_artist'),
            text: artist,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
        const Spacer(),
        if (showTurnOn)
          _transportBtn(
            key: const Key('media_popup_turn_on'),
            icon: Icons.power_settings_new,
            enabled: true,
            onTap: () {
              _resetInactivityTimer();
              ctrl.onTurnOn!();
            },
            statusColor: statusColor,
            primary: true,
          )
        else if (_caps.canPlayPause)
          _transportBtn(
            key: const Key('media_popup_play_pause'),
            icon: isPlaying ? Icons.pause : Icons.play_arrow,
            enabled: canPlayPause,
            onTap: ctrl.onPlayPause,
            statusColor: statusColor,
            primary: true,
          ),
        if (_caps.canPrevious || _caps.canNext) ...[
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              if (_caps.canPrevious)
                _transportBtn(
                  key: const Key('media_popup_prev'),
                  icon: Icons.skip_previous,
                  enabled: canPrev,
                  onTap: ctrl.onPrevious,
                  statusColor: statusColor,
                ),
              if (_caps.canNext)
                _transportBtn(
                  key: const Key('media_popup_next'),
                  icon: Icons.skip_next,
                  enabled: canNext,
                  onTap: ctrl.onNext,
                  statusColor: statusColor,
                ),
            ],
          ),
        ],
        MediaProgressTicker(
          entity: ent,
          builder: (context, progress) {
            if (progress == null) return const Spacer();
            return Expanded(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: MediaProgressBar(
                    key: const Key('media_popup_progress'),
                    progress: progress,
                    color: statusColor,
                    showTimes: true,
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  /// Right page (index 2): Shuffle, Repeat, Stop, and secondary playback details.
  Widget _buildOtherControlsPage(
    HaEntityState ent,
    MediaPlayerControls ctrl, {
    required Color statusColor,
    required String album,
    required String source,
    required String app,
  }) {
    final attrs = ent.attributes;
    final bool shuffleOn = attrs['shuffle'] == true;
    final String repeatMode = (attrs['repeat'] ?? 'off').toString().trim().toLowerCase();
    final bool repeatOn = repeatMode == 'all' || repeatMode == 'one';
    final bool canShuffle = ctrl.canShuffle && ctrl.onShuffleToggle != null;
    final bool canRepeat = ctrl.canRepeat && ctrl.onRepeatCycle != null;
    final bool canStop = ctrl.canStop && ctrl.onStop != null;

    Widget modeBtn({
      required Key key,
      required IconData icon,
      required String label,
      required bool active,
      required bool enabled,
      required VoidCallback? onTap,
    }) {
      return GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: active
                ? statusColor.withValues(alpha: 0.22)
                : (enabled ? Colors.white.withValues(alpha: 0.08) : Colors.white.withValues(alpha: 0.03)),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active ? statusColor : (enabled ? Colors.white24 : Colors.white10),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: enabled ? Colors.white : Colors.white24, size: 15),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: enabled ? Colors.white : Colors.white30,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      key: const Key('media_popup_other_page'),
      children: [
        if (_caps.canShuffle) ...[
          modeBtn(
            key: const Key('media_popup_shuffle'),
            icon: Icons.shuffle,
            label: t('media.shuffle'),
            active: shuffleOn,
            enabled: canShuffle,
            onTap: canShuffle ? () => ctrl.onShuffleToggle!(!shuffleOn) : null,
          ),
          const SizedBox(height: 8),
        ],
        if (_caps.canRepeat) ...[
          modeBtn(
            key: const Key('media_popup_repeat'),
            icon: repeatMode == 'one' ? Icons.repeat_one : Icons.repeat,
            label: repeatMode == 'all'
                ? t('media.repeat_all')
                : (repeatMode == 'one' ? t('media.repeat_one') : t('media.repeat')),
            active: repeatOn,
            enabled: canRepeat,
            onTap: ctrl.onRepeatCycle,
          ),
          const SizedBox(height: 8),
        ],
        if (_caps.canStop && ctrl.onStop != null) ...[
          GestureDetector(
            key: const Key('media_popup_stop'),
            behavior: HitTestBehavior.opaque,
            onTap: canStop ? ctrl.onStop : null,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: BoxDecoration(
                color: canStop ? const Color(0x2EEF4444) : Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: canStop ? const Color(0x88EF4444) : Colors.white12,
                ),
              ),
              child: Icon(
                Icons.stop,
                color: canStop ? const Color(0xFFFCA5A5) : Colors.white24,
                size: 18,
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (_caps.canTurnOff && ctrl.onTurnOff != null) ...[
          modeBtn(
            key: const Key('media_popup_turn_off'),
            icon: Icons.power_settings_new,
            label: t('main.turn_off'),
            active: false,
            enabled: true,
            onTap: () {
              _resetInactivityTimer();
              ctrl.onTurnOff!();
            },
          ),
        ],
        const Spacer(),
        if (album.isNotEmpty) _row(t('media.album'), album, 'media_popup_album'),
        if (source.isNotEmpty) _row(t('media.source'), source, 'media_popup_source'),
        if (_text(attrs, 'sound_mode').isNotEmpty)
          _row(t('media.sound_mode'), _text(attrs, 'sound_mode'), 'media_popup_sound_mode'),
        if (app.isNotEmpty) _row(t('media.app'), app, 'media_popup_app'),
      ],
    );
  }

  /// Shared paginated non-scrolling picker page for Source and Sound Mode lists (up to 5 per page).
  Widget _buildPickerPage({
    required Key pageKey,
    required String title,
    required List<String> items,
    required String activeItem,
    required int currentPage,
    required ValueChanged<int> onPageChanged,
    required ValueChanged<String> onSelect,
    required Color statusColor,
  }) {
    const int perPage = 5;
    final int totalPages = (items.length / perPage).ceil().clamp(1, 999);
    final int page = currentPage.clamp(0, totalPages - 1);
    final List<String> visible = items.skip(page * perPage).take(perPage).toList();

    return Column(
      key: pageKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
            if (totalPages > 1) ...[
              GestureDetector(
                onTap: page > 0 ? () => onPageChanged(page - 1) : null,
                child: Icon(Icons.chevron_left, color: page > 0 ? Colors.white : Colors.white24, size: 18),
              ),
              Text('${page + 1}/$totalPages', style: const TextStyle(color: Colors.white54, fontSize: 10)),
              GestureDetector(
                onTap: page < totalPages - 1 ? () => onPageChanged(page + 1) : null,
                child: Icon(Icons.chevron_right, color: page < totalPages - 1 ? Colors.white : Colors.white24, size: 18),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _resetInactivityTimer();
              onSelect(visible[i]);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: visible[i] == activeItem ? statusColor.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: visible[i] == activeItem ? statusColor : Colors.white12,
                ),
              ),
              child: Text(
                visible[i],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: visible[i] == activeItem ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight: visible[i] == activeItem ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ],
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
    final bool lostRemoteControl = widget.controls?.forEntity != null && !ent.controllable;
    final ctrl = lostRemoteControl ? null : (widget.controls?.forEntity?.call(ent) ?? widget.controls);
    if (lostRemoteControl) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
      });
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('media_player_details_popup'),
        onClose: _close,
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
                  child: Row(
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
                ),
                Expanded(
                  child: ctrl == null || !_caps.hasAnyInteractive
                      ? Container(
                          width: double.infinity,
                          margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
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
                          child: _buildInfoPage(
                            ent,
                            statusColor: statusColor,
                            mediaTitle: mediaTitle,
                            artist: artist,
                            album: album,
                            volume: volume,
                            source: source,
                            app: app,
                            modes: modes,
                          ),
                        )
                      : () {
                          final pages = <Widget>[
                            if (_hasVolumePage)
                              _buildVolumePage(ent, ctrl, statusColor: statusColor),
                            if (_hasPlaybackPage)
                              _buildPlaybackPage(
                                ent,
                                ctrl,
                                statusColor: statusColor,
                                mediaTitle: mediaTitle,
                                artist: artist,
                              ),
                            if (_hasOtherPage)
                              _buildOtherControlsPage(
                                ent,
                                ctrl,
                                statusColor: statusColor,
                                album: album,
                                source: source,
                                app: app,
                              ),
                            if (_hasSourcePage)
                              _buildPickerPage(
                                pageKey: const Key('media_popup_source_page'),
                                title: t('media.source'),
                                items: _stringList(attrs['source_list']),
                                activeItem: source,
                                currentPage: _sourcePage,
                                onPageChanged: (p) => setState(() => _sourcePage = p),
                                onSelect: (v) => ctrl.onSelectSource?.call(v),
                                statusColor: statusColor,
                              ),
                            if (_hasSoundModePage)
                              _buildPickerPage(
                                pageKey: const Key('media_popup_sound_mode_page'),
                                title: t('media.sound_mode'),
                                items: _stringList(attrs['sound_mode_list']),
                                activeItem: _text(attrs, 'sound_mode'),
                                currentPage: _soundModePage,
                                onPageChanged: (p) => setState(() => _soundModePage = p),
                                onSelect: (v) => ctrl.onSelectSoundMode?.call(v),
                                statusColor: statusColor,
                              ),
                          ];
                          return Column(
                            children: [
                              Expanded(
                                child: LoopingPageView(
                                  key: const Key('media_popup_pageview'),
                                  controller: _pageController!,
                                  onPageChanged: (idx) {
                                    _resetInactivityTimer();
                                    setState(() => _pageIndex = idx);
                                  },
                                  children: [
                                    for (final page in pages)
                                      Container(
                                        width: double.infinity,
                                        margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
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
                                        child: page,
                                      ),
                                  ],
                                ),
                              ),
                              if (pages.length > 1)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      for (var i = 0; i < pages.length; i++) ...[
                                        if (i > 0) const SizedBox(width: 6),
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: _pageIndex == i ? statusColor : Colors.white24,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                            ],
                          );
                        }(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

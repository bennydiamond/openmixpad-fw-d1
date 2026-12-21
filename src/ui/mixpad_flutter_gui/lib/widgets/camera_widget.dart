import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/camera_overlay_bundle.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import '../services/ui_ipc_service.dart';
import '../services/video_state.dart';
import 'camera_video_overlay_bar.dart';
import 'card_backdrop.dart';
import 'popup_swipe.dart';
import 'marquee_text.dart';
import 'moment_format.dart';
import 'status_icon_animator.dart';
import 'snapshot_image.dart';
import 'svg_icon.dart';
import 'timestamp_format.dart';
import '../l10n/strings.dart';

const Color _kStreaming = Color(0xFF38BDF8);
const Color _kRecording = Color(0xFFFB7185);
const Color _kIdle = Color(0xFF94A3B8);
const Color _kOff = Color(0xFF64748B);

IconMotion? cameraIconMotion(HaEntityState e) {
  final s = e.state.trim().toLowerCase();
  return (s == 'recording' || s == 'streaming') ? IconMotion.pulse : null;
}

bool cameraIsImage(HaEntityState e) => e.entityId.startsWith('image.');

bool cameraIsOffline(HaEntityState e) {
  final s = e.state.trim().toLowerCase();
  return s == 'unavailable' || s == 'unknown' || s.isEmpty;
}

/// How a camera card asks for its stream to be played: through `mixpad_uid`, to the web daemon, which gets the
/// address from Home Assistant. Replaced in tests.
void Function(String entityId) cameraStreamRequester = (id) => UiIpcService.instance.sendCameraStream(id);

/// How long a popup says it is starting the video before it goes back to showing the snapshot's state.
const int kCameraStreamWaitSeconds = 8;

/// What the entity is doing, in words: a camera's state (`Streaming`, `Idle`, `Recording`), or for an image entity
/// (whose state is when it last changed) how long ago that was. `Offline` when Home Assistant cannot reach it.
String cameraStatusLabel(HaEntityState e, DateTime now) {
  final s = e.state.trim();
  final lower = s.toLowerCase();
  if (lower == 'unavailable') return t('state.offline');
  if (lower.isEmpty || lower == 'unknown') return cameraIsImage(e) ? t('camera.no_image_yet') : t('state.no_value');
  if (cameraIsImage(e)) {
    final at = parseStateTimestamp(s);
    return at == null ? t('camera.image') : relativePhrase(at, now);
  }
  return e.word('state', '${s[0].toUpperCase()}${s.substring(1)}');
}

Color cameraColor(HaEntityState e) {
  switch (e.state.trim().toLowerCase()) {
    case 'recording':
      return _kRecording;
    case 'streaming':
      return _kStreaming;
    case 'unavailable':
    case 'off':
      return _kOff;
    case 'idle':
      return _kIdle;
    default:
      return cameraIsImage(e) ? _kStreaming : _kIdle;
  }
}

IconData cameraFallbackIcon(HaEntityState e) {
  if (cameraIsImage(e)) return Icons.image_outlined;
  return e.state.trim().toLowerCase() == 'off' ? Icons.videocam_off_outlined : Icons.videocam_outlined;
}

/// The snapshot the device wrote to a RAM file, or [fallback] when there is none (or it cannot be decoded). [fit] shows
/// all of it ([BoxFit.contain]); the default fills the box and crops the edges. Each snapshot is decoded at its own size
/// (or a half, quarter or eighth of it when that still fills the box), the GPU scales it to the box, and only the one on
/// show is kept (see [SnapshotLoader]): the next one replaces it.
class CameraPicture extends StatefulWidget {
  final String? path;
  final Widget fallback;
  final BoxFit fit;

  const CameraPicture({
    Key? key,
    required this.path,
    required this.fallback,
    this.fit = BoxFit.cover,
  }) : super(key: key);

  @override
  State<CameraPicture> createState() => _CameraPictureState();
}

class _CameraPictureState extends State<CameraPicture> {
  late final SnapshotLoader _loader = SnapshotLoader(() {
    if (mounted) setState(() {});
  });

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.path;
    if (p == null) return widget.fallback;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth * dpr, h = box.maxHeight * dpr;
      final cover = widget.fit == BoxFit.cover;
      _loader.load(p, (w, h, cover), (iw, ih) => cover ? coverDecodeSize(iw, ih, w, h) : containDecodeSize(iw, ih, w, h));
      if (_loader.failed) return widget.fallback;
      return RawImage(
        key: const Key('camera_picture'),
        image: _loader.image,
        fit: widget.fit,
        filterQuality: FilterQuality.low, // bilinear on the GPU: less than 2:1 down, no mipmaps needed
      );
    });
  }
}

/// Read-only 1u/2u/3u card for Home Assistant `camera.*` and `image.*` entities: the latest snapshot (up to 5 minutes
/// old), with the name and what it is doing. Tapping opens the snapshot larger.
class CameraCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final Map<String, HaEntityState> haEntities;
  final bool haConnected;
  final CameraOverlayBundle? overlayBundle;
  final CameraBundleActionCallback? onOverlayAction;
  final DateTime Function() clock;

  const CameraCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.haEntities = const {},
    this.haConnected = true,
    this.overlayBundle,
    this.onOverlayAction,
    this.clock = DateTime.now,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final ent = entity;
    final color = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : (ent == null ? _kIdle : cameraColor(ent)));
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (ent?.name.isNotEmpty == true ? ent!.name : t('name.camera'));

    if (isUnlisted || ent == null) {
      return Container(
        key: const Key('camera_card'),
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
            Icon(Icons.videocam_outlined, color: color, size: 24),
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

    final status = cameraStatusLabel(ent, clock());
    final offline = cameraIsOffline(ent);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: offline ? null : () => _openDetailsPopup(context),
      child: Container(
        key: const Key('camera_card'),
        width: double.infinity,
        clipBehavior: Clip.antiAlias,
        // The shared backdrop, where nothing covers it: the 1u card (a thumbnail beside the text) and a larger card with no picture
        // yet. A larger card with a picture is covered by it and stays flat, so nothing is painted twice.
        decoration: slot.size == WidgetSize.small || (ent.picturePath ?? '').isEmpty
            ? cardBackdrop(color)
            : BoxDecoration(
                color: const Color(0xFF161616),
                borderRadius: BorderRadius.circular(14.0),
                border: Border.all(color: const Color(0xFF26262A)),
              ),
        child: withPopupCornerBadge(
          show: !offline,
          isSmall: slot.size == WidgetSize.small,
          hasOuterPadding: false,
          child: slot.size == WidgetSize.small
              ? _small(ent, name, status, color)
              : _large(ent, name, status, color),
        ),
      ),
    );
  }

  Widget _icon(HaEntityState ent, Color color, double size) => StatusIconAnimator(
        motion: cameraIconMotion(ent),
        child: LightIcon(
          key: const Key('camera_icon'),
          iconSvgPath: ent.iconSvg,
          color: color,
          size: size,
          fallbackIcon: cameraFallbackIcon(ent),
        ),
      );

  // 1u: a small thumbnail (or the icon) beside the name and what it is doing.
  Widget _small(HaEntityState ent, String name, String status, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: CameraPicture(
                path: ent.picturePath,
                fallback: Center(child: _icon(ent, color, 26)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MarqueeText(
                  key: const Key('camera_card_name'),
                  text: name,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                MarqueeText(
                  key: const Key('camera_card_status'),
                  text: status,
                  style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // 2u / 3u: the snapshot fills the card, the name and status over a dark fade at the bottom.
  Widget _large(HaEntityState ent, String name, String status, Color color) {
    final labels = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarqueeText(
          key: const Key('camera_card_name'),
          text: name,
          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
        ),
        MarqueeText(
          key: const Key('camera_card_status'),
          text: status,
          style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
        ),
      ],
    );
    final bundle = overlayBundle;
    final entities = entityListenable?.value ?? haEntities;
    final showBundleStrip = slot.size == WidgetSize.large &&
        bundle != null &&
        bundle.showOn3u &&
        bundle.slots.any((s) => entities.containsKey(s.entityId));
    return Stack(
      fit: StackFit.expand,
      children: [
        CameraPicture(
          path: ent.picturePath,
          fallback: Center(child: _icon(ent, color, slot.size == WidgetSize.large ? 64 : 44)),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(10, 14, 10, 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0xCC000000)],
                  ),
                ),
                child: labels,
              ),
              if (showBundleStrip)
                CameraVideoOverlayBar(
                  bundle: bundle,
                  haEntities: entities,
                  haConnected: haConnected,
                  compact: true,
                  onAction: onOverlayAction ??
                      (entityId, service) {
                        final dot = entityId.indexOf('.');
                        if (dot <= 0) return;
                        UiIpcService.instance.sendHaAction(
                          entityId,
                          entityId.substring(0, dot),
                          service,
                          const {},
                        );
                      },
                ),
            ],
          ),
        ),
      ],
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null || cameraIsOffline(ent)) return;
    // A camera is asked for its stream at once (the video player opens over this popup when it is ready); an image
    // has none. If no video comes, the popup is what is left: the snapshot, to pan and zoom.
    final wantsVideo = ent.entityId.startsWith('camera.');
    if (wantsVideo) cameraStreamRequester(ent.entityId);
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => CameraDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          startingVideo: wantsVideo,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
          clock: clock,
        ),
    );
  }
}

/// Read-only popup for a camera or image: the whole snapshot, in proportion, with what it is doing under it. Swipe up,
/// the close button, or 12 s without a touch closes it. It follows the entity, so a new snapshot replaces the old one.
class CameraDetailsPopup extends StatefulWidget {
  final String title;

  /// A stream was asked for: the popup says so for a few seconds, and closes when the video player takes the screen.
  final bool startingVideo;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final DateTime Function() clock;

  const CameraDetailsPopup({
    Key? key,
    required this.title,
    this.startingVideo = false,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    this.entityListenable,
    this.clock = DateTime.now,
  }) : super(key: key);

  @override
  State<CameraDetailsPopup> createState() => _CameraDetailsPopupState();
}

class _CameraDetailsPopupState extends State<CameraDetailsPopup> {
  Timer? _inactivityTimer;
  Timer? _startingTimer;
  late bool _starting = widget.startingVideo;
  bool _zoomed = false; // the snapshot is zoomed in: vertical drags pan it, they do not close the popup

  @override
  void initState() {
    super.initState();
    _resetInactivityTimer();
    if (_starting) {
      _startingTimer = Timer(const Duration(seconds: kCameraStreamWaitSeconds), () {
        if (mounted) setState(() => _starting = false);
      });
    }
    videoActiveNotifier.addListener(_onVideoActive);
    if (videoActiveNotifier.value && widget.startingVideo) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
  }

  @override
  void dispose() {
    videoActiveNotifier.removeListener(_onVideoActive);
    _startingTimer?.cancel();
    _inactivityTimer?.cancel();
    super.dispose();
  }

  // The video player has the screen: the stream started, and this popup has done its part.
  void _onVideoActive() {
    if (videoActiveNotifier.value && widget.startingVideo) _close();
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

  Widget _popupIcon(HaEntityState ent, Color color) => LightIcon(
        iconSvgPath: ent.iconSvg,
        color: color,
        size: 56,
        fallbackIcon: cameraFallbackIcon(ent),
      );

  Widget _buildWithEntity(HaEntityState ent) {
    final color = widget.hasCustomAccent ? widget.accentColor : cameraColor(ent);
    final status = _starting ? t('camera.starting_video') : cameraStatusLabel(ent, widget.clock());
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('camera_details_popup'),
        onClose: _close,
        horizontalPages: false,
        vertical: !_zoomed,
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
                          key: const Key('camera_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.camera'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('camera_popup_close'),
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
                        color: const Color(0xFF141418),
                        borderRadius: BorderRadius.circular(14.0),
                        border: Border.all(color: color.withValues(alpha: 0.45)),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          Expanded(
                            child: ent.picturePath == null
                                ? Center(child: _popupIcon(ent, color))
                                : CameraSnapshotViewer(
                                    path: ent.picturePath!,
                                    fallback: Center(child: _popupIcon(ent, color)),
                                    onInteraction: _resetInactivityTimer,
                                    onSwipeUp: _close,
                                    onZoomChanged: (z) {
                                      if (mounted) setState(() => _zoomed = z);
                                    },
                                  ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                            child: MarqueeText(
                              key: const Key('camera_popup_status'),
                              text: status,
                              textAlign: TextAlign.center,
                              maxShrinkFactor: 0.8,
                              style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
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

/// The snapshot as a viewport: scaled to the full height of the box, so a landscape frame is wider than the screen and
/// the person drags left and right across it; double-tap zooms to 2x on the spot (and back), and a pinch works too.
/// Swiping up closes the popup, but only at normal size, where nothing else needs that gesture.
class CameraSnapshotViewer extends StatefulWidget {
  final String path;
  final Widget fallback;
  final VoidCallback onInteraction;
  final VoidCallback onSwipeUp;

  /// Called with true when the snapshot is zoomed in, and false when it is back at normal size.
  final ValueChanged<bool>? onZoomChanged;

  const CameraSnapshotViewer({
    Key? key,
    required this.path,
    required this.fallback,
    required this.onInteraction,
    required this.onSwipeUp,
    this.onZoomChanged,
  }) : super(key: key);

  @override
  State<CameraSnapshotViewer> createState() => _CameraSnapshotViewerState();
}

class _CameraSnapshotViewerState extends State<CameraSnapshotViewer> {
  static const double _kZoom = 2.0;

  /// The box a snapshot fills at most: the screen's height at 2x zoom. A frame at least twice that (webd passes up to
  /// 1280 px) is decoded at half its size or less, see [containDecodeSize].
  static const double _kMaxSide = 640;

  final TransformationController _ctrl = TransformationController();
  late final SnapshotLoader _loader = SnapshotLoader(() {
    if (mounted) setState(() {});
  });
  bool _centred = false;
  Offset _doubleTapAt = Offset.zero;
  Size _box = Size.zero; // the viewport, from the last layout
  double _contentWidth = 0;

  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onTransform);
    _load();
  }

  void _onTransform() {
    final zoomed = _ctrl.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed == _zoomed) return;
    _zoomed = zoomed;
    widget.onZoomChanged?.call(zoomed);
  }

  @override
  void didUpdateWidget(CameraSnapshotViewer old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _load(); // a new snapshot: the view stays where it was
  }

  @override
  void dispose() {
    _loader.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _load() =>
      _loader.load(widget.path, _kMaxSide, (w, h) => containDecodeSize(w, h, _kMaxSide, _kMaxSide));

  /// The view that shows the middle of the snapshot at normal size.
  Matrix4 get _home => Matrix4.translationValues(-(_contentWidth - _box.width) / 2, 0, 0);

  void _toggleZoom() {
    widget.onInteraction();
    final scale = _ctrl.value.getMaxScaleOnAxis();
    if (scale > 1.01) {
      _ctrl.value = _home;
      return;
    }
    // Zoom in on the point that was tapped: it stays where it is on the screen, and the view stays inside the picture.
    final focus = _doubleTapAt;
    final scene = _ctrl.toScene(focus);
    final tx = (focus.dx - scene.dx * _kZoom).clamp(_box.width - _contentWidth * _kZoom, 0.0);
    final ty = (focus.dy - scene.dy * _kZoom).clamp(_box.height - _box.height * _kZoom, 0.0);
    _ctrl.value = Matrix4.identity()
      ..translate(tx, ty)
      ..scale(_kZoom);
  }

  void _interactionEnd(ScaleEndDetails d) {
    widget.onInteraction();
    final v = d.velocity.pixelsPerSecond;
    if (_ctrl.value.getMaxScaleOnAxis() <= 1.01 && v.dy < -600 && v.dy.abs() > v.dx.abs() * 1.5) widget.onSwipeUp();
  }

  @override
  Widget build(BuildContext context) {
    final image = _loader.image;
    if (image == null) return widget.fallback;
    final aspect = image.width / image.height;
    return LayoutBuilder(
      builder: (context, box) {
        final vw = box.maxWidth, vh = box.maxHeight;
        final childW = vh * aspect;
        _box = Size(vw, vh);
        _contentWidth = math.max(childW, vw);
        if (!_centred) {
          _centred = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _ctrl.value = _home;
          });
        }
        return GestureDetector(
          key: const Key('camera_viewer'),
          onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
          onDoubleTap: _toggleZoom,
          child: InteractiveViewer(
            transformationController: _ctrl,
            constrained: false,
            minScale: 1.0,
            maxScale: _kZoom,
            boundaryMargin: EdgeInsets.zero,
            onInteractionUpdate: (_) => widget.onInteraction(),
            onInteractionEnd: _interactionEnd,
            child: SizedBox(
              width: _contentWidth,
              height: vh,
              child: Center(
                child: SizedBox(
                  width: childW,
                  height: vh,
                  child: RawImage(
                    key: const Key('camera_picture'),
                    image: image,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.low,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

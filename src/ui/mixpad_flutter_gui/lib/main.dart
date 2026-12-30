import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'models/ble_proxy_status.dart';
import 'models/camera_overlay_bundle.dart';
import 'models/ha_notification.dart';
import 'models/layout_config.dart';
import 'models/wifi_setup.dart';
import 'services/ha_entity_popup.dart';
import 'services/display_state.dart';
import 'services/ha_entity_store.dart';
import 'services/hardware_service.dart';
import 'services/offscreen_render.dart';
import 'services/popup_cover.dart';
import 'services/popup_navigation.dart';
import 'services/ui_ipc_service.dart';
import 'services/video_state.dart';
import 'widgets/dimmer_slider.dart';
import 'widgets/camera_video_overlay_bar.dart';
import 'widgets/card_backdrop.dart';
import 'widgets/ha_notification_popup.dart';
import 'widgets/tickers_while_shown.dart';
import 'widgets/tile_slot_view.dart';
import 'widgets/switch_mode_button.dart';
import 'widgets/marquee_text.dart';
import 'widgets/media_player_widget.dart';
import 'widgets/moment_format.dart' show setUiLocale;
import 'widgets/svg_icon.dart';
import 'widgets/voice_overlay.dart';
import 'widgets/wifi_setup_widgets.dart';
import 'widgets/lcd_deghoster_overlay.dart';
import 'l10n/ha_words.dart' show setWordLanguage;
import 'l10n/strings.dart';

/// Height of the strip along the bottom of the screen where a swipe up closes the video (the rest of the screen only
/// zooms and pans it).
const double kVideoSwipeStripHeight = 56;

/// Where the picture of a widget preview is written for the web console to fetch (see [_MixPadHomeScreenState._renderPreview]).
String widgetPreviewPath = '/tmp/mixpad_preview.png';

/// The size of the area a page draws in, in logical pixels: the LCD.
const Size kPagePreviewSize = Size(170, 320);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Every picture the UI shows is a small file that gets a new name when its content changes (a hash in the name), so
  // a replaced one is never asked for again. Flutter's default cache (100 MiB, 1000 images) kept them all as GPU
  // textures: about 160 MB after a few minutes of a camera card. Camera snapshots bypass the cache (SnapshotLoader);
  // this bounds what is left (avatars, album art, notification pictures).
  PaintingBinding.instance.imageCache
    ..maximumSize = 32
    ..maximumSizeBytes = 8 << 20;
  // Frame timings arrive once the engine has rasterised a frame, so the first batch means our picture has replaced the
  // boot logo on the LCD (see UiIpcService.markOnScreen).
  void onFirstFrames(List<ui.FrameTiming> _) {
    WidgetsBinding.instance.removeTimingsCallback(onFirstFrames);
    UiIpcService.instance.markOnScreen();
  }

  WidgetsBinding.instance.addTimingsCallback(onFirstFrames);
  runApp(const MixPadApp());
}

class _TopDrawerBus extends ChangeNotifier {
  List<Widget> Function(BuildContext)? buildDrawers;
  bool hasHost = false;
  void notify() => notifyListeners();
}

final _TopDrawerBus _topDrawerBus = _TopDrawerBus();

class MixPadApp extends StatelessWidget {
  const MixPadApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MixPad D1',
      debugShowCheckedModeBanner: false,
      navigatorObservers: [popupCoverObserver],
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: Colors.black,
        primaryColor: const Color(0xFFFF9500),
      ),
      builder: (context, child) {
        _topDrawerBus.hasHost = true;
        return ListenableBuilder(
          listenable: _topDrawerBus,
          builder: (context, _) => Stack(
            children: [
              if (child != null) PauseWhileAsleep(child: child),
              if (_topDrawerBus.buildDrawers != null) ..._topDrawerBus.buildDrawers!(context),
            ],
          ),
        );
      },
      home: const MixPadHomeScreen(),
    );
  }
}

class MixPadHomeScreen extends StatefulWidget {
  const MixPadHomeScreen({Key? key}) : super(key: key);

  @override
  State<MixPadHomeScreen> createState() => _MixPadHomeScreenState();
}

class _MixPadHomeScreenState extends State<MixPadHomeScreen> {
  static const int _kLoopMultiplier = 1000;

  late PageController _pageController;
  int _currentPage = 0; // Logical page index: 0 is always Main Light (dimmer/switch)
  int _virtualPage = 0;

  // Dimmer State
  bool _powerState = false;
  double _brightness = 0.50; // 0.0 to 1.0
  final ValueNotifier<double> _brightnessNotifier = ValueNotifier<double>(0.50);
  final ValueNotifier<double> _actualBrightnessNotifier = ValueNotifier<double>(0.0);
  bool _isUserDraggingSlider = false;
  DateTime _lastUserTouchTime = DateTime.fromMillisecondsSinceEpoch(0);

  // Test Page (Left of Main Page: Page 0)
  double _testSliderVal = 0.50;
  final ValueNotifier<double> _testSliderNotifier = ValueNotifier<double>(0.50);
  bool _useNativeSlider = false;

  // Layout Configuration
  late UiLayout _layout;
  late PageConfig _mainPage;
  // Entity updates go to the cards that show them (see HaEntityStore), not through this screen's setState.
  final HaEntityStore _haStore = HaEntityStore();
  Map<String, HaEntityState> get _haEntities => _haStore.entities;
  ValueListenable<Map<String, HaEntityState>> get _haEntitiesNotifier => _haStore.all;

  // Live Frame Diagnostics
  double _fps = 60.0;
  double _uiBuildMs = 1.5;
  double _gpuRasterMs = 3.5;
  final ValueNotifier<String> _perfStatsNotifier = ValueNotifier<String>('60.0 FPS | UI:1.5ms | GPU:3.5ms');

  // Drawer / Overlay States
  bool _showSettings = false;
  bool _showNotifications = false;
  List<HaNotification> _haNotifications = const [];
  String? _activeNotificationId;
  final ValueNotifier<String?> _openDrawerQuickActionId = ValueNotifier<String?>(null);
  bool _showBacklightPopup = false;
  bool _showVolumePopup = false;
  bool _showDimmerPopup = false;
  bool _confirmReboot = false;
  bool _lcdDeghoster = false;
  bool _rebooting = false;

  // Home Assistant, Wi-Fi, Thermal, Backlight & Media Volume State
  bool _haAssociated = false;
  bool _haConnected = false;
  BleProxyStatus _bleProxy = BleProxyStatus.unknown;
  int _displayBrightnessPct = 80;
  int _mediaVolumePct = 80;
  bool _mediaMuted = false;
  String _mediaPlaybackState = 'idle';
  String _mediaTitle = '';
  String _mediaArtist = '';
  String _mediaAlbumName = '';
  bool _mediaShuffle = false;
  String _mediaRepeat = 'off';
  String _mediaContentType = '';
  String _mediaContentId = '';
  String _mediaEntityId = '';
  Map<String, CameraOverlayBundle> _cameraBundles = const {};
  double _mediaDurationSec = 0.0;
  double _mediaPositionSec = 0.0;
  DateTime _mediaPositionUpdatedAt = DateTime.now().toUtc();
  final ValueNotifier<Map<String, HaEntityState>> _localMediaEntityNotifier = ValueNotifier(const {});
  bool _videoActive = false;
  bool _videoZoomed = false;
  double _videoPanX = 0.0;
  Offset? _videoPanStartPos;
  Offset? _videoPanLastPos;
  bool _videoPanMoved = false;
  // Set when a touch on the video starts in the strip along the bottom edge: only such a touch, swiped up, closes the
  // video (a pan that drifts up or down must not).
  bool _videoSwipeFromBottom = false;
  // False from the moment the overlay opens until the player has shown its first frame: the picture is hidden behind a
  // spinner meanwhile, so the previous session's last frame is never seen.
  bool _videoHasFrame = false;
  // The draft widget of the web console's widget dialog is drawn offscreen (never on the LCD) with the same code as a saved
  // widget. A draft that arrives while one is being drawn replaces the one waiting.
  SlotConfig? _previewPending;
  Map<String, HaEntityState> _previewEntities = const {};
  bool _previewBusy = false;
  Timer? _videoFramePoll;
  bool _videoZoomInFlight = false;
  bool? _videoPendingZoomed;
  double _videoPendingPanX = 0.0;
  bool _videoJustZoomedIn = false;
  bool _videoPendingUnzoomTap = false;
  Timer? _videoZoomInGuardTimer;
  Timer? _videoUnzoomDoubleTapTimer;
  int? _videoTextureId;
  static const MethodChannel _videoChannel = MethodChannel('org.mixpad/video');
  // What wifi_failover.sh is doing (the wifi_setup message): the Wi-Fi page, the icon on page 0 and the drawer row.
  WifiSetup _wifiSetup = WifiSetup.unknown;
  DateTime _wifiSetupAt = DateTime.now();
  bool _improvIdentifyActive = false;
  Timer? _improvIdentifyTimer;
  bool _wifiConnected = false;
  String _wifiSsid = '';
  int _wifiRssi = -100;
  String _deviceIp = '';
  double? _socTempC;

  // Display Night Mode Sleep & Auto-Home State
  bool _displayAsleep = false;
  bool _displayNightActive = false;
  bool _absorbingWakeTap = false;
  bool _autoHomeEnabled = false;
  int _autoHomeTimeoutSec = 30;

  // Voice Satellite Reactive Foreground State
  VoiceSessionState _voiceSessionState = VoiceSessionState.idle;
  final ValueNotifier<double> _voiceAmplitudeNotifier = ValueNotifier<double>(0.0);
  bool _voiceReactiveScreen = true;
  VoiceVisualizerStyle _voiceVisualizer = VoiceVisualizerStyle.soundwave;
  bool _voiceFollowNightMode = true;
  int _doublePressBrightness = 100;
  Timer? _wakeAbsorbTimer;
  Timer? _autoHomeTimer;
  Timer? _dimmerPopupTimer;
  static const Duration _kDimmerPopupTimeout = Duration(seconds: 6);
  Duration _dimmerPopupTimeout = _kDimmerPopupTimeout;
  Timer? _backlightPopupTimer;
  Timer? _volumePopupTimer;
  Offset? _dimmerPopupSwipeStart;
  bool _dimmerPopupEdgeSwipe = false;

  // Custom Light / Room Entity Name & Icon
  String _entityName = t('main.default_light_name');
  String _iconSvg = '';
  bool _isDimmerMode = true;

  // Touch tracking for edge and sheet dismiss gestures
  double? _dragStartY;
  double? _sheetDragStartY;

  // Pre-blurred power-button glow (on) / drop shadow (off); see _buildGlowImages.
  ui.Image? _glowOnImage;
  ui.Image? _glowOffImage;

  @override
  void initState() {
    super.initState();
    PopupNavigation.openNotifications = _openNotificationsFromPopup;
    _topDrawerBus.buildDrawers = _buildTopDrawers;
    _layout = UiLayout.defaultLayout();
    _mainPage = UiLayout.defaultMainPage();
    _loadInitialConfig();
    _syncLocalMediaNotifier();
    _virtualPage = _loopCenter(_totalPages);
    _pageController = PageController(initialPage: _virtualPage);
    _initHardwareState();
    _buildGlowImages();
    _initVideoTexture();

    WidgetsBinding.instance.addTimingsCallback((List<ui.FrameTiming> timings) {
      if (!mounted) return;
      for (final t in timings) {
        final buildMs = t.buildDuration.inMicroseconds / 1000.0;
        final rasterMs = t.rasterDuration.inMicroseconds / 1000.0;
        final totalMs = t.totalSpan.inMicroseconds / 1000.0;
        _uiBuildMs = (_uiBuildMs * 0.85) + (buildMs * 0.15);
        _gpuRasterMs = (_gpuRasterMs * 0.85) + (rasterMs * 0.15);
        if (totalMs > 0) {
          final curFps = 1000.0 / totalMs;
          _fps = (_fps * 0.85) + (curFps.clamp(1.0, 60.0) * 0.15);
        }
      }
      _perfStatsNotifier.value = '${_fps.toStringAsFixed(1)} FPS | UI:${_uiBuildMs.toStringAsFixed(1)}ms | GPU:${_gpuRasterMs.toStringAsFixed(1)}ms';
    });
  }

  /// Blurs the power button's glow once, off the frame path. The button is
  /// 150x52 logical px (170 px page minus 10 px side margins) at 1.0 device
  /// pixel ratio; the painter scales the image to the real button size anyway.
  Future<void> _buildGlowImages() async {
    const size = Size(150.0, 52.0);
    final on = await _PowerButtonGlowPainter.render(size, const Color(0x66FF9500), 8.0);
    final off = await _PowerButtonGlowPainter.render(size, const Color(0x66000000), 4.0);
    if (!mounted) {
      on.dispose();
      off.dispose();
      return;
    }
    setState(() {
      _glowOnImage = on;
      _glowOffImage = off;
    });
  }

  void _loadInitialConfig() {
    try {
      final file = File('/userdata/cfg/dimmer.json');
      if (file.existsSync()) {
        final document = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final data = document['data'] as Map<String, dynamic>;
        final name = data['name'] as String?;
        final mode = data['mode'] as String?;
        final iconSvg = data['icon_svg'] as String?;
        final rawDp = data['double_press_brightness']?.toString();
        final dp = rawDp != null ? int.tryParse(rawDp) : null;
        if (name?.isNotEmpty == true) _entityName = name!;
        if (mode != null) _isDimmerMode = mode != 'switch';
        if (iconSvg != null) _iconSvg = iconSvg.trim();
        if (dp != null) _doublePressBrightness = dp.clamp(1, 100);
      }
    } catch (error) {
      debugPrint('Could not load persisted dimmer settings: $error');
    }
    try {
      final uiFile = File('/userdata/cfg/ui.json');
      if (uiFile.existsSync()) {
        final document = jsonDecode(uiFile.readAsStringSync()) as Map<String, dynamic>;
        final data = document['data'] as Map<String, dynamic>;
        final rawPages = data['pages'] as String?;
        if (rawPages != null && rawPages.trim().isNotEmpty) {
          final parsed = jsonDecode(rawPages) as List<dynamic>;
          _layout = UiLayout.fromJson({'pages': parsed});
          _currentPage = _currentPage.clamp(0, _totalPages - 1);
          _virtualPage = _loopCenter(_totalPages) + _currentPage;
        }
        final rawMainPage = data['main_page'] as String?;
        if (rawMainPage != null && rawMainPage.trim().isNotEmpty) {
          final parsedMp = jsonDecode(rawMainPage) as Map<String, dynamic>;
          _mainPage = PageConfig.fromJson(parsedMp);
        }
      }
    } catch (error) {
      debugPrint('Could not load persisted UI layout: $error');
    }
    try {
      final dispFile = File('/userdata/cfg/display.json');
      if (dispFile.existsSync()) {
        final document = jsonDecode(dispFile.readAsStringSync()) as Map<String, dynamic>;
        final data = document['data'] as Map<String, dynamic>;
        final br = int.tryParse(data['brightness']?.toString() ?? '');
        final ahRaw = data['auto_home_enabled']?.toString().toLowerCase();
        final aht = int.tryParse(data['auto_home_timeout_sec']?.toString() ?? '');
        if (br != null) _displayBrightnessPct = br.clamp(1, 100);
        if (ahRaw != null) _autoHomeEnabled = ahRaw == 'true' || ahRaw == '1';
        if (aht != null) _autoHomeTimeoutSec = aht.clamp(1, 3600);
        _resetAutoHomeTimer();
      }
    } catch (error) {
      debugPrint('Could not load persisted display settings: $error');
    }
  }

  /// The page ring: page 0, the layout's pages, and the Wi-Fi page when it is due (last, so just left of page 0).
  WifiPageRing get _ring => WifiPageRing(layoutPages: _layout.pages.length, wifiPage: _wifiSetup.page);

  int get _totalPages => _ring.total;

  int _loopCenter(int total) => total <= 1 ? 0 : _kLoopMultiplier * total;

  int _logicalIndex(int virtualIndex) {
    final total = _totalPages;
    if (total <= 1) return 0;
    return ((virtualIndex % total) + total) % total;
  }

  /// The Wi-Fi supervisor's state changed. When the Wi-Fi page joins or leaves the ring, the page on screen stays the
  /// page on screen (the ring is re-centred on it, without a sound or a flicker); if the Wi-Fi page is the one showing when it
  /// goes, the UI goes to page 0 (the Wi-Fi is back).
  void _applyWifiSetup(WifiSetup next) {
    // "Try my Wi-Fi now" was just pressed: show the try at once, until the supervisor says something other than the hotspot.
    if (_tryingUntil != null) {
      if (next.mode == 'silent_ap' && DateTime.now().isBefore(_tryingUntil!)) {
        next = next.withMode('probe');
      } else {
        _tryingUntil = null;
      }
    }
    if (next == _wifiSetup) return;
    final before = _ring;
    final ringChanged = next.page != _wifiSetup.page;
    setState(() {
      _wifiSetup = next;
      _wifiSetupAt = DateTime.now();
      if (ringChanged) {
        _currentPage = _ring.keep(_currentPage, before);
        _virtualPage = _loopCenter(_totalPages) + _currentPage;
      }
    });
    if (!ringChanged) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pageController.hasClients) _pageController.jumpToPage(_virtualPage);
      _reportUiState();
    });
  }

  void _applyLayout(UiLayout next) {
    setState(() {
      _layout = next;
      _currentPage = _currentPage.clamp(0, _totalPages - 1);
      _virtualPage = _loopCenter(_totalPages) + _currentPage;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      if (_pageController.hasClients) {
        _pageController.jumpToPage(_virtualPage);
      }
    });
  }

  void _animateToLogicalPage(int target) {
    final total = _totalPages;
    if (total <= 1) return;
    final clamped = target.clamp(0, total - 1);
    if (clamped == _currentPage) return;
    var delta = clamped - _currentPage;
    if (delta > total / 2) delta -= total;
    if (delta < -total / 2) delta += total;
    _pageController.animateToPage(
      _virtualPage + delta,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _initHardwareState() async {
    // 1. Initial snapshot
    final status = await HardwareService.instance.getStatus();
    if (status != null && mounted) {
      setState(() {
        _powerState = status.powerState;
        _brightness = status.brightness;
        _brightnessNotifier.value = status.brightness;
      });
    }

    // 2. Real-time continuous D-Bus signal monitoring
    HardwareService.instance.startMonitoring(
      onStateChanged: (isPowered, brightness) {
        if (!mounted) return;
        final msSinceTouch = DateTime.now().difference(_lastUserTouchTime).inMilliseconds;
        final isRecentTouch = _isUserDraggingSlider || msSinceTouch < 2000;

        final powerChanged = _powerState != isPowered;
        final brightChanged = !isRecentTouch && (_brightness - brightness).abs() >= 0.01;

        if (powerChanged || brightChanged) {
          setState(() {
            _powerState = isPowered;
            if (!isRecentTouch) {
              _brightness = brightness;
              _brightnessNotifier.value = brightness;
            }
          });
        }
      },
    );

    // 3. UI Remote IPC bridge (D-Bus, TCP :9090, Web UI commands)
    UiIpcService.instance.start(onCommand: (cmd, params) {
      if (!mounted) return;
      final target = (params['target']?.toString() ?? cmd).toLowerCase();

      if (cmd == 'ha_action_result') {
        UiIpcService.instance.handleActionResult(params);
        return;
      }

      // Isolate dimmer state changes from root tree rebuilds during active touch
      if (target == 'dimmer_state' || cmd == 'dimmer_state') {
        final actualLevel = (params['actual_level'] as num?)?.toDouble();
        if (actualLevel != null && !_isUserDraggingSlider) {
          _actualBrightnessNotifier.value = actualLevel.clamp(0.0, 1.0);
        }

        final msSinceTouch = DateTime.now().difference(_lastUserTouchTime).inMilliseconds;
        final isRecentTouch = _isUserDraggingSlider || msSinceTouch < 2000;
        if (isRecentTouch) {
          // Zero rebuild, zero stutter while user is interacting
          return;
        }

        final isPowered = params['state'] as bool?;
        final pct = (params['brightness'] as num?)?.toInt();
        bool needsState = false;

        if (isPowered != null && _powerState != isPowered) {
          _powerState = isPowered;
          needsState = true;
        }
        if (pct != null) {
          final b = (pct / 100.0).clamp(0.01, 1.0);
          if ((_brightness - b).abs() >= 0.005) {
            _brightness = b;
            _brightnessNotifier.value = b;
          }
        }
        if (actualLevel == null) {
          _actualBrightnessNotifier.value = _powerState ? _brightness : 0.0;
        }
        if (needsState) {
          setState(() {});
        }
        return;
      }

      if (cmd == 'button_activity') {
        _onButtonActivity((params['timeout_sec'] as num?)?.toInt() ?? 10);
        return;
      }

      if (target == 'display_settings' || cmd == 'display_settings') {
        final enabled = params['auto_home_enabled'] == true ||
            params['auto_home_enabled']?.toString().toLowerCase() == 'true';
        final timeoutSec = (params['auto_home_timeout_sec'] as num?)?.toInt();
        _autoHomeEnabled = enabled;
        if (timeoutSec != null) {
          _autoHomeTimeoutSec = timeoutSec.clamp(1, 3600);
        }
        _resetAutoHomeTimer();
        final deghoster = params['lcd_deghoster'] == true ||
            params['lcd_deghoster']?.toString().toLowerCase() == 'true';
        if (deghoster != _lcdDeghoster && mounted) {
          setState(() => _lcdDeghoster = deghoster);
          _topDrawerBus.notify();
        }
        return;
      }

      if (target == 'display_state' || cmd == 'display_state') {
        final asleep = params['asleep'] == true;
        final nightActive = params['night_active'] == true;
        final pct = (params['brightness_pct'] as num?)?.toInt();
        if (_displayAsleep != asleep || _displayNightActive != nightActive || (pct != null && pct > 0 && pct != _displayBrightnessPct)) {
          setState(() {
            _displayAsleep = asleep;
            _displayNightActive = nightActive;
            if (pct != null && pct > 0) _displayBrightnessPct = pct.clamp(1, 100);
            if (asleep) {
              _absorbingWakeTap = false;
              _wakeAbsorbTimer?.cancel();
            }
          });
        }
        return;
      }
      if (target == 'media_state' || cmd == 'media_state') {
        final pct = (params['volume_pct'] as num?)?.toInt();
        final muted = params['muted'] as bool?;
        final videoActive = params['video_active'] as bool?;
        final pbState = params['state'] as String?;
        final hasFullMedia = pbState != null && pbState.isNotEmpty;
        final nextState = hasFullMedia ? pbState : null;
        final mediaTitle = hasFullMedia ? (params['media_title'] as String? ?? '') : (params['media_title'] as String?);
        final mediaArtist =
            hasFullMedia ? (params['media_artist'] as String? ?? '') : (params['media_artist'] as String?);
        final mediaAlbumName =
            hasFullMedia ? (params['media_album_name'] as String? ?? '') : (params['media_album_name'] as String?);
        final mediaShuffle = params['shuffle'] as bool?;
        final mediaRepeat = params['repeat'] as String?;
        final mediaContentType =
            hasFullMedia ? (params['media_content_type'] as String? ?? '') : (params['media_content_type'] as String?);
        final mediaContentId =
            hasFullMedia ? (params['media_content_id'] as String? ?? '') : (params['media_content_id'] as String?);
        final mediaEntityId =
            hasFullMedia ? (params['media_entity_id'] as String? ?? '') : (params['media_entity_id'] as String?);
        final mediaDuration = (params['media_duration'] as num?)?.toDouble() ?? (hasFullMedia ? 0.0 : null);
        final mediaPosition = (params['media_position'] as num?)?.toDouble() ?? (hasFullMedia ? 0.0 : null);
        if ((pct != null && pct != _mediaVolumePct) ||
            (muted != null && muted != _mediaMuted) ||
            (videoActive != null && videoActive != _videoActive) ||
            (nextState != null && nextState != _mediaPlaybackState) ||
            (mediaTitle != null && mediaTitle != _mediaTitle) ||
            (mediaArtist != null && mediaArtist != _mediaArtist) ||
            (mediaAlbumName != null && mediaAlbumName != _mediaAlbumName) ||
            (mediaShuffle != null && mediaShuffle != _mediaShuffle) ||
            (mediaRepeat != null && mediaRepeat.isNotEmpty && mediaRepeat != _mediaRepeat) ||
            (mediaContentType != null && mediaContentType != _mediaContentType) ||
            (mediaContentId != null && mediaContentId != _mediaContentId) ||
            (mediaEntityId != null && mediaEntityId != _mediaEntityId) ||
            (mediaDuration != null && mediaDuration != _mediaDurationSec) ||
            (mediaPosition != null && mediaPosition != _mediaPositionSec)) {
          setState(() {
            if (pct != null) _mediaVolumePct = pct.clamp(0, 100);
            if (muted != null) _mediaMuted = muted;
            if (nextState != null) _mediaPlaybackState = nextState;
            if (mediaTitle != null) _mediaTitle = mediaTitle;
            if (mediaArtist != null) _mediaArtist = mediaArtist;
            if (mediaAlbumName != null) _mediaAlbumName = mediaAlbumName;
            if (mediaShuffle != null) _mediaShuffle = mediaShuffle;
            if (mediaRepeat != null && mediaRepeat.isNotEmpty) _mediaRepeat = mediaRepeat;
            if (mediaContentType != null) _mediaContentType = mediaContentType;
            if (mediaContentId != null) _mediaContentId = mediaContentId;
            if (mediaEntityId != null) _mediaEntityId = mediaEntityId;
            if (mediaDuration != null) _mediaDurationSec = mediaDuration;
            if (mediaPosition != null) {
              _mediaPositionSec = mediaPosition;
              _mediaPositionUpdatedAt = DateTime.now().toUtc();
            } else if (nextState != null) {
              _mediaPositionUpdatedAt = DateTime.now().toUtc();
            }
            if (videoActive != null) {
              _videoActive = videoActive;
              _videoZoomed = false;
              _videoPanX = 0.0;
              _videoHasFrame = false;
              if (videoActive) {
                _displayAsleep = false;
                _absorbingWakeTap = false;
                _showNotifications = false;
                _showSettings = false;
                _showVolumePopup = false;
                _showBacklightPopup = false;
                _showDimmerPopup = false;
              }
            }
          });
          _syncLocalMediaNotifier();
          if (videoActive != null) {
            _setVideoZoom(false);
            if (videoActive) {
              _startVideoFramePoll();
            } else {
              _blankVideo();
            }
          }
          if (videoActive == true && _videoTextureId == null) {
            _initVideoTexture();
          }
        }
        return;
      }

      if (target == 'ha_status' || cmd == 'ha_status') {
        final assoc = params['associated'] == true;
        final conn = params['connected'] == true;
        if (assoc != _haAssociated || conn != _haConnected) {
          setState(() {
            _haAssociated = assoc;
            _haConnected = conn;
            if (!conn) _haStore.clear();
          });
          if (!conn && mounted) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              Navigator.of(context).popUntil((route) => route.settings.name != PopupNavigation.haPopupRouteName);
            });
          }
        }
        return;
      }

      if (target == 'ble_proxy_status' || cmd == 'ble_proxy_status') {
        final proxy = BleProxyStatus.fromMessage(params);
        if (proxy != _bleProxy) setState(() => _bleProxy = proxy);
        return;
      }

      if (target == 'voice_state' || cmd == 'voice_state') {
        final nextState = VoiceSessionState.fromString(params['state']?.toString());
        final nextAmp = (params['amplitude_rms'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 0.0;
        if ((nextAmp - _voiceAmplitudeNotifier.value).abs() > 0.005) {
          _voiceAmplitudeNotifier.value = nextAmp;
        }
        if (nextState != _voiceSessionState) {
          setState(() {
            _voiceSessionState = nextState;
          });
        }
        return;
      }

      if (target == 'voice_config' || cmd == 'voice_config') {
        final reactive = params['reactive_screen'] != false;
        final vis = VoiceVisualizerStyle.fromString(params['visualizer']?.toString());
        final followNight = params['follow_night_mode'] != false;
        if (reactive != _voiceReactiveScreen || vis != _voiceVisualizer || followNight != _voiceFollowNightMode) {
          setState(() {
            _voiceReactiveScreen = reactive;
            _voiceVisualizer = vis;
            _voiceFollowNightMode = followNight;
          });
        }
        return;
      }

      if (target == 'wifi_setup' || cmd == 'wifi_setup') {
        _applyWifiSetup(WifiSetup.fromMessage(params));
        return;
      }

      if (target == 'ble_improv_identify' || cmd == 'ble_improv_identify') {
        final ms = ((params['duration_ms'] as num?)?.toInt() ?? 5000).clamp(1000, 30000);
        _improvIdentifyTimer?.cancel();
        if (mounted) {
          setState(() => _improvIdentifyActive = true);
        }
        _improvIdentifyTimer = Timer(Duration(milliseconds: ms), () {
          if (mounted) setState(() => _improvIdentifyActive = false);
        });
        return;
      }

      if (target == 'system_status' || cmd == 'system_status') {
        final wConn = params['wifi_connected'] == true;
        final wSsid = params['wifi_ssid']?.toString() ?? '';
        final wRssi = (params['wifi_rssi'] as num?)?.toInt() ?? -100;
        final ip = params['ip']?.toString() ?? '';
        final socT = (params['soc_temp_c'] as num?)?.toDouble();
        if (wConn != _wifiConnected ||
            wSsid != _wifiSsid ||
            wRssi != _wifiRssi ||
            ip != _deviceIp ||
            socT != _socTempC) {
          setState(() {
            _wifiConnected = wConn;
            _wifiSsid = wSsid;
            _wifiRssi = wRssi;
            _deviceIp = ip;
            _socTempC = socT;
          });
        }
        return;
      }

      if (target == 'next' || target == 'prev') {
        final int delta = target == 'next' ? 1 : -1;
        if (PopupNavigation.handleStep(delta)) {
          return;
        }
        // Do not silently flip the home PageView behind an open single-page popup.
        if (mounted && Navigator.of(context).canPop()) {
          return;
        }
      }
      if (target == 'home' && mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }

      setState(() {
        if (target == 'set_entity_name' || target == 'config' || cmd == 'set_entity_name') {
          final name = params['name']?.toString();
          if (name != null && name.trim().isNotEmpty) {
            _entityName = name.trim();
          }
          final mode = params['mode']?.toString();
          if (mode != null && mode.isNotEmpty) {
            _isDimmerMode = mode != 'switch';
            // The slider leaves the tree in switch mode; don't leave its drag flag or popup stuck.
            if (!_isDimmerMode) {
              _isUserDraggingSlider = false;
              _showDimmerPopup = false;
            }
          }
          if (params.containsKey('icon_svg')) {
            _iconSvg = params['icon_svg']?.toString().trim() ?? '';
          }
          final dp = (params['double_press_brightness'] as num?)?.toInt();
          if (dp != null) {
            _doublePressBrightness = dp.clamp(1, 100);
          }
          return;
        }
        if (target == 'preview_widget' || cmd == 'preview_widget') {
          final rawSlot = params['slot'];
          if (rawSlot is Map<String, dynamic>) {
            // The state of the entity the draft shows comes with it: the UI only holds the states of entities that are on
            // a page, and a new widget is on none.
            final ents = <String, HaEntityState>{};
            final rawEnts = params['entities'];
            if (rawEnts is Map<String, dynamic>) {
              rawEnts.forEach((k, v) {
                if (v is Map<String, dynamic>) ents[k] = HaEntityState.fromJson(v);
              });
            }
            _renderPreview(SlotConfig.fromJson(rawSlot), ents);
          }
          return;
        }
        if (target == 'preview_clear' || cmd == 'preview_clear') {
          _clearPreview();
          return;
        }
        if (target == 'set_strings' || cmd == 'set_strings') {
          // The table of the language the LCD speaks (our own phrases over English) and the language of dates and weekdays.
          final raw = params['strings'];
          if (raw is Map) {
            final table = <String, String>{
              for (final e in raw.entries)
                if (e.key is String && e.value is String) e.key as String: e.value as String,
            };
            final language = params['language']?.toString() ?? 'en';
            setState(() {
              setStrings(table);
              setUiLocale(language);
              setWordLanguage(language);
            });
          }
          return;
        }
        if (target == 'set_camera_bundles' || cmd == 'set_camera_bundles') {
          final parsed = parseCameraOverlayBundles(params['camera_bundles']);
          setState(() => _cameraBundles = parsed);
          if (_videoActive) {
            _setVideoZoom(_videoZoomed, panX: _videoPanX);
          }
          return;
        }
        if (target == 'set_layout' || cmd == 'set_layout') {
          final rawPages = params['pages'];
          if (rawPages is List) {
            _applyLayout(UiLayout.fromJson({'pages': rawPages}));
          }
          return;
        }
        if (target == 'set_main_page' || cmd == 'set_main_page') {
          final rawMp = params['main_page'];
          if (rawMp is Map<String, dynamic>) {
            setState(() => _mainPage = PageConfig.fromJson(rawMp));
          }
          return;
        }
        if (target == 'ha_notifications' || cmd == 'ha_notifications') {
          final rawList = params['notifications'];
          final parsed = <HaNotification>[
            if (rawList is List)
              for (final item in rawList)
                if (item is Map<String, dynamic>) HaNotification.fromJson(item),
          ];
          final openId = params['open_id']?.toString() ?? '';
          setState(() {
            _haNotifications = parsed;
            if (openId.isNotEmpty) {
              _activeNotificationId = openId;
              _openDrawerQuickActionId.value = null;
            } else if (_activeNotificationId != null) {
              final stillOpen = parsed.any((n) => n.id == _activeNotificationId && !n.minimized);
              if (!stillOpen) _activeNotificationId = null;
            }
          });
          return;
        }
        if (target == 'ha_entity_states' || cmd == 'ha_entity_states') {
          final rawEntities = params['entities'];
          if (rawEntities is Map<String, dynamic>) {
            final removed = params['removed'];
            final changed = params['partial'] == true
                ? _haStore.merge(rawEntities, removed is List ? removed.whereType<String>() : const [])
                : _haStore.apply(rawEntities);
            // The drawers read entities only for a notification's linked entity.
            if (changed.isNotEmpty && _haNotifications.isNotEmpty) _topDrawerBus.notify();
            // The video overlay's height depends on which of its bundle's entities exist.
            if (changed.isNotEmpty && _videoActive && _cameraBundles.containsKey(_mediaEntityId)) setState(() {});
          }
          return;
        }
        switch (target) {
          case 'home':
            _showNotifications = false;
            _showSettings = false;
            _animateToLogicalPage(0);
            break;
          case 'next':
            _showNotifications = false;
            _showSettings = false;
            if (_totalPages > 1) {
              _pageController.nextPage(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
              );
            }
            break;
          case 'prev':
            _showNotifications = false;
            _showSettings = false;
            if (_totalPages > 1) {
              _pageController.previousPage(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
              );
            }
            break;
          case 'set_page':
            final p = (params['page'] as num?)?.toInt() ?? 0;
            _showNotifications = false;
            _showSettings = false;
            _animateToLogicalPage(p);
            break;
          case 'notifications':
            _showNotifications = !_showNotifications;
            _showSettings = false;
            break;
          case 'notifications_show':
            _showNotifications = true;
            _showSettings = false;
            break;
          case 'notifications_hide':
            _showNotifications = false;
            break;
          case 'settings':
            _showSettings = !_showSettings;
            _showNotifications = false;
            break;
          case 'settings_show':
            _showSettings = true;
            _showNotifications = false;
            break;
          case 'settings_hide':
            _showSettings = false;
            break;
          case 'click':
            final x = (params['x'] as num?)?.toDouble() ?? 85.0;
            final y = (params['y'] as num?)?.toDouble() ?? 160.0;
            _simulateClick(x, y);
            break;
          case 'long_press':
            final x = (params['x'] as num?)?.toDouble() ?? 85.0;
            final y = (params['y'] as num?)?.toDouble() ?? 160.0;
            _simulateClick(x, y, duration: const Duration(milliseconds: 650));
            break;
        }
      });
      _reportUiState();
    });
  }

  void _reportUiState() {
    UiIpcService.instance.sendState(_currentPage, _showNotifications, _showSettings);
  }

  void _simulateClick(double x, double y, {Duration duration = const Duration(milliseconds: 60)}) {
    final pos = Offset(x, y);
    WidgetsBinding.instance.handlePointerEvent(
      PointerDownEvent(
        pointer: 99,
        position: pos,
      ),
    );
    Future.delayed(duration, () {
      WidgetsBinding.instance.handlePointerEvent(
        PointerUpEvent(
          pointer: 99,
          position: pos,
        ),
      );
    });
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _topDrawerBus.notify();
  }

  @override
  void dispose() {
    if (_topDrawerBus.buildDrawers == _buildTopDrawers) _topDrawerBus.buildDrawers = null;
    if (PopupNavigation.openNotifications == _openNotificationsFromPopup) PopupNavigation.openNotifications = null;
    _wakeAbsorbTimer?.cancel();
    _autoHomeTimer?.cancel();
    _dimmerPopupTimer?.cancel();
    _backlightPopupTimer?.cancel();
    _volumePopupTimer?.cancel();
    _videoZoomInGuardTimer?.cancel();
    _videoUnzoomDoubleTapTimer?.cancel();
    _improvIdentifyTimer?.cancel();
    _videoFramePoll?.cancel();
    _previewPending = null;
    _openDrawerQuickActionId.dispose();
    _pageController.dispose();
    _glowOnImage?.dispose();
    _glowOffImage?.dispose();
    _brightnessNotifier.dispose();
    _voiceAmplitudeNotifier.dispose();
    _haStore.dispose();
    _localMediaEntityNotifier.dispose();
    HardwareService.instance.dispose();
    UiIpcService.instance.stop();
    super.dispose();
  }

  Future<void> _initVideoTexture() async {
    try {
      final texId = await _videoChannel.invokeMethod<int>('getTextureId');
      if (mounted && texId != null && texId >= 0) {
        setState(() {
          _videoTextureId = texId;
        });
      }
    } catch (_) {}
  }

  /// Draws [slot] alone, offscreen, the way a page draws a saved widget, and writes the picture to [widgetPreviewPath] for
  /// the web console. The LCD is not touched: nothing here is shown on it, and it does not wake.
  void _renderPreview(SlotConfig slot, Map<String, HaEntityState> entities) {
    _previewPending = slot;
    _previewEntities = entities;
    if (_previewBusy) return;
    _previewBusy = true;
    unawaited(_drainPreview());
  }

  Future<void> _drainPreview() async {
    try {
      while (_previewPending != null && mounted) {
        final slot = _previewPending!;
        _previewPending = null;
        // What the pages know, plus the draft's own entity (which wins).
        final entities = {..._haEntities, ..._previewEntities};
        final notifier = ValueNotifier<Map<String, HaEntityState>>(entities);
        final Uint8List? png;
        try {
          png = await renderWidgetToPng(_previewTree(slot, entities, notifier), size: kPagePreviewSize);
        } finally {
          notifier.dispose();
        }
        if (png == null) continue;
        // Written under another name and renamed, so a reader never sees half a picture.
        final tmp = File('$widgetPreviewPath.tmp');
        await tmp.writeAsBytes(png, flush: true);
        await tmp.rename(widgetPreviewPath);
      }
    } catch (_) {
      // The console shows that no picture arrived.
    } finally {
      _previewBusy = false;
    }
  }

  void _clearPreview() {
    _previewPending = null;
    try {
      final f = File(widgetPreviewPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// The tree a preview is drawn from: [slot] alone on a page, with what the real pages inherit from the app.
  Widget _previewTree(SlotConfig slot, Map<String, HaEntityState> entities, ValueNotifier<Map<String, HaEntityState>> notifier) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQuery.of(context),
        child: Theme(
          data: Theme.of(context),
          child: Material(
            color: Colors.black,
            child: TileSlotPage(
              pageConfig: PageConfig(
                id: 'preview',
                title: '',
                layout: SlotLayout.widgets,
                justify: PageJustify.center,
                slots: [slot],
              ),
              mainSwitchBuilder: _buildMainWidget,
              localMediaBuilder: _buildLocalMediaWidget,
              haEntities: entities,
              haConnected: _haConnected,
              haEntitiesListenable: notifier,
            ),
          ),
        ),
      ),
    );
  }

  /// Blanks the picture and the buffer behind it, and stops waiting for a frame.
  Future<void> _blankVideo() async {
    _videoFramePoll?.cancel();
    _videoFramePoll = null;
    try {
      await _videoChannel.invokeMethod<bool>('resetVideo');
      await _setVideoZoom(_videoZoomed, panX: _videoPanX);
    } catch (_) {}
  }

  /// The overlay has just opened: blank the buffer (the last session's frame is still in it), then ask the player every
  /// 100 ms whether it has shown a frame yet, and show the picture only once it has.
  Future<void> _startVideoFramePoll() async {
    _videoFramePoll?.cancel();
    _videoFramePoll = null;
    try {
      await _videoChannel.invokeMethod<bool>('resetVideo');
      await _setVideoZoom(_videoZoomed, panX: _videoPanX);
    } catch (_) {}
    if (!mounted || !_videoActive) return;
    _videoFramePoll = Timer.periodic(const Duration(milliseconds: 100), (t) async {
      int frames = 0;
      try {
        frames = (await _videoChannel.invokeMethod<int>('getFrames')) ?? 0;
      } catch (_) {}
      if (!mounted || !_videoActive) {
        t.cancel();
        return;
      }
      if (frames > 0) {
        t.cancel();
        _setVideoZoom(_videoZoomed, panX: _videoPanX);
        setState(() => _videoHasFrame = true);
      }
    });
  }

  int _videoOverlayBottomPx() {
    if (_mediaEntityId.isEmpty) return 0;
    final bundle = _cameraBundles[_mediaEntityId];
    if (bundle == null) return 0;
    final count = bundle.slots.where((s) => _haEntities.containsKey(s.entityId)).length;
    if (count == 0) return 0;
    return count > 1 ? 128 : 72;
  }

  Future<void> _setVideoZoom(bool zoomed, {double panX = 0.0}) async {
    if (_videoZoomInFlight) {
      _videoPendingZoomed = zoomed;
      _videoPendingPanX = panX;
      return;
    }
    _videoZoomInFlight = true;
    bool curZoomed = zoomed;
    double curPanX = panX;
    try {
      while (true) {
        final panPermille = curZoomed ? (curPanX.clamp(-1.0, 1.0) * 1000).round() : 0;
        await _videoChannel.invokeMethod<bool>('setZoom', <String, dynamic>{
          'zoomed': curZoomed,
          'pan_x': panPermille,
          'overlay_bottom_px': _videoOverlayBottomPx(),
        });
        final nextZoomed = _videoPendingZoomed;
        if (nextZoomed == null) break;
        curZoomed = nextZoomed;
        curPanX = _videoPendingPanX;
        _videoPendingZoomed = null;
      }
    } catch (_) {
      _videoPendingZoomed = null;
    } finally {
      _videoZoomInFlight = false;
    }
  }

  void _applyVideoZoomState(bool nextZoom) {
    _videoZoomInGuardTimer?.cancel();
    _videoUnzoomDoubleTapTimer?.cancel();
    _improvIdentifyTimer?.cancel();
    _videoPendingUnzoomTap = false;
    if (nextZoom) {
      _videoJustZoomedIn = true;
      _videoZoomInGuardTimer = Timer(const Duration(milliseconds: 320), () {
        _videoJustZoomedIn = false;
      });
    } else {
      _videoJustZoomedIn = false;
    }
    setState(() {
      _videoZoomed = nextZoom;
      _videoPanX = 0.0;
    });
    _setVideoZoom(nextZoom, panX: 0.0);
  }

  void _resetAutoHomeTimer() {
    _autoHomeTimer?.cancel();
    if (!_autoHomeEnabled || !mounted) return;
    final secs = _autoHomeTimeoutSec.clamp(1, 3600);
    _autoHomeTimer = Timer(Duration(seconds: secs), () {
      if (!mounted || !_autoHomeEnabled) return;
      // The brightness popup closes by its own timer, which may be the longer one.
      if (_videoActive || _showDimmerPopup) {
        _resetAutoHomeTimer();
        return;
      }
      if (_showSettings || _showNotifications || _showBacklightPopup || _showVolumePopup) {
        setState(() {
          _showSettings = false;
          _showNotifications = false;
          _showBacklightPopup = false;
          _showVolumePopup = false;
        });
      }
      if (_currentPage != 0) {
        _animateToLogicalPage(0);
      }
      _reportUiState();
    });
  }

  void _onPowerToggle() {
    if (_displayAsleep || _absorbingWakeTap) return;
    final newState = !_powerState;
    setState(() {
      _powerState = newState;
    });
    HardwareService.instance.setPower(newState);
  }

  void _onDoublePressToggle() {
    if (_displayAsleep || _absorbingWakeTap) return;
    if (_powerState) {
      setState(() {
        _powerState = false;
      });
      HardwareService.instance.setPower(false);
    } else {
      final target = (_doublePressBrightness / 100.0).clamp(0.01, 1.0);
      setState(() {
        _powerState = true;
        _brightness = target;
      });
      _brightnessNotifier.value = target;
      HardwareService.instance.setBrightness(target, immediate: true);
    }
  }

  void _onBrightnessChanged(double val) {
    if (_displayAsleep || _absorbingWakeTap) return;
    _lastUserTouchTime = DateTime.now();
    _brightness = val;
    _brightnessNotifier.value = val;
    // While the light is OFF, dragging only previews the target brightness so
    // the user can pick a level before lighting up on finger release.
    if (!_powerState) {
      return;
    }
    // High performance IPC to daemon without full-tree rebuild
    HardwareService.instance.setBrightness(val);
  }

  void _onBrightnessChangeEnd(double val) {
    if (_displayAsleep || _absorbingWakeTap) return;
    _lastUserTouchTime = DateTime.now();
    _brightness = val;
    _brightnessNotifier.value = val;
    if (!_powerState) {
      setState(() {
        _powerState = true;
      });
    }
    HardwareService.instance.setBrightness(val, immediate: true);
  }

  @override
  Widget build(BuildContext context) {
    // Tell the widgets (a camera popup) whether the video player has the screen, once this frame is done.
    if (videoActiveNotifier.value != _videoActive) {
      final active = _videoActive;
      WidgetsBinding.instance.addPostFrameCallback((_) => videoActiveNotifier.value = active);
    }
    // Pause the animations while the display is asleep (see PauseWhileAsleep), from the frame after the veil changes.
    if (displayAsleepNotifier.value != _displayAsleep) {
      final asleep = _displayAsleep;
      WidgetsBinding.instance.addPostFrameCallback((_) => displayAsleepNotifier.value = asleep);
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
          _resetAutoHomeTimer();
          if (_displayAsleep) {
            UiIpcService.instance.sendWakeDisplay();
            _wakeAbsorbTimer?.cancel();
            _wakeAbsorbTimer = Timer(const Duration(milliseconds: 1500), () {
              if (mounted && _absorbingWakeTap) {
                setState(() {
                  _absorbingWakeTap = false;
                });
              }
            });
            setState(() {
              _absorbingWakeTap = true;
              _displayAsleep = false;
            });
          }
        },
        onPointerUp: (_) {
          if (_absorbingWakeTap) {
            _wakeAbsorbTimer?.cancel();
            setState(() {
              _absorbingWakeTap = false;
            });
          }
        },
        onPointerCancel: (_) {
          if (_absorbingWakeTap) {
            _wakeAbsorbTimer?.cancel();
            setState(() {
              _absorbingWakeTap = false;
            });
          }
        },
        child: Stack(
          children: [
            // The pages stop animating while an opened popup or the video player hides them.
            ValueListenableBuilder<bool>(
              valueListenable: popupCoverObserver.covered,
              builder: (context, covered, child) => TickerMode(enabled: !covered && !_videoActive, child: child!),
              child: AbsorbPointer(
              absorbing: _displayAsleep || _absorbingWakeTap,
              child: Stack(
                children: [
          // Master Horizontal PageView (Page 0 is always Main Light; extra pages wrap infinitely)
          PageView.builder(
            controller: _pageController,
            physics: _isUserDraggingSlider
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            onPageChanged: (virtualIdx) {
              final logical = _logicalIndex(virtualIdx);
              setState(() {
                _virtualPage = virtualIdx;
                _currentPage = logical;
                _showSettings = false;
                _showNotifications = false;
                _showDimmerPopup = false;
              });
              _resetAutoHomeTimer();
              _reportUiState();
            },
            itemCount: _totalPages <= 1 ? 1 : null,
            itemBuilder: (context, virtualIndex) {
              final logical = _logicalIndex(virtualIndex);
              if (logical == 0) {
                return _buildMainDimmerPage();
              }
              if (_ring.isWifi(logical)) {
                return _buildWifiSetupPage();
              }
              final pageCfg = _layout.pages[logical - 1];
              final Widget content = pageCfg.layout == SlotLayout.testSlider
                  ? _buildTestSliderPage()
                  : TileSlotPage(
                      pageConfig: pageCfg,
                      mainSwitchBuilder: _buildMainWidget,
                      localMediaBuilder: _buildLocalMediaWidget,
                      haConnected: _haConnected,
                      cameraBundles: _cameraBundles,
                      store: _haStore,
                    );
              // Pages 1..N: return home (page 0) on swipe up
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragEnd: (details) {
                  if ((details.primaryVelocity ?? 0) < -250) {
                    _animateToLogicalPage(0);
                  }
                },
                child: content,
              );
            },
          ),

          // Top Edge Swipe Detector for Notification Shade (Edge zone: 18px)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 18,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (e) => _dragStartY = e.position.dy,
              onPointerMove: (e) {
                if (_dragStartY != null && (e.position.dy - _dragStartY!) > 25) {
                  if (!_showNotifications) {
                    setState(() {
                      _showNotifications = true;
                      _showSettings = false;
                    });
                  }
                }
              },
              onPointerUp: (_) => _dragStartY = null,
              child: Container(
                color: Colors.transparent,
                alignment: Alignment.topCenter,
                padding: const EdgeInsets.only(top: 4),
                child: Container(
                  width: 32,
                  height: 3,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),

          // A new or reset device has no Wi-Fi: a small icon in a corner of page 0 says where to start. It overlays the
          // corner and moves nothing.
          if (_currentPage == 0 && _wifiSetup.showSetupIcon && _wifiSetup.page)
            Positioned(
              top: 22,
              left: 6,
              child: WifiSetupBadge(onTap: _openWifiPage),
            ),

          // Bottom Edge Swipe Detector for Quick Settings (Edge zone: 18px) - only on dimmer page (Page 0)
          if (_currentPage == 0)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: 18,
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (e) => _dragStartY = e.position.dy,
                onPointerMove: (e) {
                  if (_dragStartY != null && (_dragStartY! - e.position.dy) > 20) {
                    if (!_showSettings) {
                      setState(() {
                        _showSettings = true;
                        _showNotifications = false;
                      });
                    }
                  }
                },
                onPointerUp: (_) => _dragStartY = null,
                child: Container(
                  color: Colors.transparent,
                  alignment: Alignment.bottomCenter,
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Container(
                    width: 32,
                    height: 3,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),

          if (!_topDrawerBus.hasHost) ..._buildTopDrawers(context),
                ],
              ),
            ),
            ),
            if (_displayAsleep)
              const Positioned.fill(
                key: Key('display_sleep_veil'),
                child: ColoredBox(color: Color(0xFF000000)),
              ),
            if (_videoActive)
              Positioned.fill(
                key: const Key('video_overlay'),
                child: Container(
                  color: Colors.black,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (e) {
                          _videoSwipeFromBottom = e.position.dy >= MediaQuery.of(context).size.height - kVideoSwipeStripHeight;
                          _videoPanStartPos = e.position;
                          _videoPanLastPos = e.position;
                          _videoPanMoved = false;
                        },
                        onPointerMove: (e) {
                          if (!_videoZoomed) return;
                          final start = _videoPanStartPos;
                          final last = _videoPanLastPos;
                          if (start == null || last == null) return;
                          final totalDx = (e.position.dx - start.dx).abs();
                          final totalDy = (e.position.dy - start.dy).abs();
                          if (!_videoPanMoved && totalDx > 4.0 && totalDx > totalDy) {
                            _videoPanMoved = true;
                            _videoUnzoomDoubleTapTimer?.cancel();
                            _videoPendingUnzoomTap = false;
                          }
                          if (_videoPanMoved) {
                            final dx = e.position.dx - last.dx;
                            _videoPanX = (_videoPanX - (dx / 90.0)).clamp(-1.0, 1.0);
                            final effectivePanX = _videoPanX.abs() < 0.06 ? 0.0 : _videoPanX;
                            _setVideoZoom(true, panX: effectivePanX);
                          }
                          _videoPanLastPos = e.position;
                        },
                        onPointerUp: (_) {
                          _videoPanStartPos = null;
                          _videoPanLastPos = null;
                        },
                        onPointerCancel: (_) {
                          _videoPanStartPos = null;
                          _videoPanLastPos = null;
                          _videoPanMoved = false;
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            if (_videoPanMoved) {
                              _videoPanMoved = false;
                              return;
                            }
                            if (!_videoZoomed) {
                              _applyVideoZoomState(true);
                            } else if (!_videoJustZoomedIn) {
                              if (_videoPendingUnzoomTap) {
                                _applyVideoZoomState(false);
                              } else {
                                _videoPendingUnzoomTap = true;
                                _videoUnzoomDoubleTapTimer?.cancel();
                                _videoUnzoomDoubleTapTimer = Timer(const Duration(milliseconds: 350), () {
                                  _videoPendingUnzoomTap = false;
                                });
                              }
                            }
                          },
                          onVerticalDragEnd: (details) {
                            // Up, from the bottom strip only: the close button (top right) is the other way out.
                            if (_videoSwipeFromBottom && (details.primaryVelocity ?? 0) < -250) {
                              _videoZoomInGuardTimer?.cancel();
                              _videoUnzoomDoubleTapTimer?.cancel();
                              _videoPendingUnzoomTap = false;
                              _videoJustZoomedIn = false;
                              setState(() {
                                _videoActive = false;
                                _videoZoomed = false;
                                _videoPanX = 0.0;
                              });
                              _setVideoZoom(false);
                              _blankVideo();
                              UiIpcService.instance.sendMediaStop();
                            }
                          },
                          child: Container(
                            key: Key(_videoZoomed ? 'video_viewport_zoomed' : 'video_viewport_full'),
                            color: Colors.black,
                            child: Center(
                              child: _videoTextureId != null && _videoHasFrame
                                  ? SizedBox.expand(
                                      child: Texture(
                                        textureId: _videoTextureId!,
                                        filterQuality: FilterQuality.low,
                                      ),
                                    )
                                  : Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        CircularProgressIndicator(color: Colors.white54, strokeWidth: 2),
                                        SizedBox(height: 10),
                                        Text(t('main.connecting'), style: TextStyle(color: Colors.white54, fontSize: 12)),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        left: 8,
                        child: GestureDetector(
                          key: const Key('video_zoom_btn'),
                          onTap: () {
                            _applyVideoZoomState(!_videoZoomed);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: const Color(0xAA000000),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white38, width: 1),
                            ),
                            child: Icon(
                              _videoZoomed ? Icons.zoom_out : Icons.zoom_in,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: GestureDetector(
                          key: const Key('video_close_btn'),
                          onTap: () {
                            _videoZoomInGuardTimer?.cancel();
                            _videoUnzoomDoubleTapTimer?.cancel();
                            _videoPendingUnzoomTap = false;
                            _videoJustZoomedIn = false;
                            setState(() {
                              _videoActive = false;
                              _videoZoomed = false;
                              _videoPanX = 0.0;
                            });
                            _setVideoZoom(false);
                            _blankVideo();
                            UiIpcService.instance.sendMediaStop();
                          },
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: const Color(0xAA000000),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white38, width: 1),
                            ),
                            child: const Icon(Icons.close, color: Colors.white, size: 18),
                          ),
                        ),
                      ),
                      if (_mediaEntityId.isNotEmpty &&
                          _cameraBundles[_mediaEntityId] != null)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: ValueListenableBuilder<Map<String, HaEntityState>>(
                            valueListenable: _haStore.all,
                            builder: (context, haEntities, _) => CameraVideoOverlayBar(
                            bundle: _cameraBundles[_mediaEntityId]!,
                            haEntities: haEntities,
                            haConnected: _haConnected,
                            onAction: (entityId, service) {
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
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTestSliderPage() {
    return Container(
      width: 170,
      height: 320,
      color: Colors.black,
      padding: const EdgeInsets.only(left: 10.0, right: 10.0, top: 12.0, bottom: 8.0),
      child: Column(
        children: [
          // 1. Top Test Header (~52px)
          Container(
            width: double.infinity,
            height: 52.0,
            decoration: BoxDecoration(
              color: const Color(0xFF16202E),
              borderRadius: BorderRadius.circular(10.0),
              border: Border.all(color: const Color(0xFF2A5BB8), width: 1.5),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ValueListenableBuilder<String>(
                    valueListenable: _perfStatsNotifier,
                    builder: (context, stats, _) {
                      return Text(
                        stats,
                        style: const TextStyle(
                          color: Color(0xFF64B5F6),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 2),
                  ValueListenableBuilder<double>(
                    valueListenable: _testSliderNotifier,
                    builder: (context, val, _) {
                      return Text(
                        '${(val * 100).round()}% (No IPC)',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 10.0),

          // 2. Isolated Slider with ZERO external logic and ZERO root rebuilds
          Expanded(
            child: Center(
              child: _useNativeSlider
                  ? ValueListenableBuilder<double>(
                      valueListenable: _testSliderNotifier,
                      builder: (context, val, _) {
                        return RotatedBox(
                          quarterTurns: 3,
                          child: SizedBox(
                            width: 215.0,
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 14.0,
                                thumbColor: const Color(0xFF2196F3),
                                activeTrackColor: const Color(0xFF2196F3),
                                inactiveTrackColor: const Color(0xFF222226),
                                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 14.0),
                              ),
                              child: Slider(
                                value: val,
                                min: 0.0,
                                max: 1.0,
                                onChanged: (v) {
                                  _testSliderVal = v;
                                  _testSliderNotifier.value = v;
                                },
                              ),
                            ),
                          ),
                        );
                      },
                    )
                  : VerticalDimmerSlider(
                      value: _testSliderVal,
                      isPowered: true,
                      onChanged: (v) {
                        _testSliderVal = v;
                        _testSliderNotifier.value = v;
                      },
                      onDragStateChanged: (isDragging) {
                        if (_isUserDraggingSlider != isDragging) {
                          setState(() {
                            _isUserDraggingSlider = isDragging;
                          });
                        }
                      },
                    ),
            ),
          ),

          const SizedBox(height: 6.0),

          // 3. Toggle button: Custom Fader vs Native Slider
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              setState(() {
                _useNativeSlider = !_useNativeSlider;
              });
            },
            child: Container(
              height: 24.0,
              width: double.infinity,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFF222226),
                borderRadius: BorderRadius.circular(6.0),
                border: Border.all(color: const Color(0xFF38383F), width: 1.0),
              ),
              child: Text(
                _useNativeSlider ? 'Switch to: Custom Fader' : 'Switch to: Native Slider',
                style: const TextStyle(
                  color: Color(0xFF90CAF9),
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWifiSetupPage() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // Like every page after page 0: swipe up returns home.
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) < -250) _animateToLogicalPage(0);
      },
      child: WifiSetupPage(
        setup: _wifiSetup,
        receivedAt: _wifiSetupAt,
        onSetUpFull: UiIpcService.instance.sendWifiSetupFull,
        onTryNow: _tryWifiNow,
      ),
    );
  }

  DateTime? _tryingUntil;

  /// "Try my Wi-Fi now": asks the supervisor, and shows "Trying <network>" without waiting for its next report.
  void _tryWifiNow() {
    UiIpcService.instance.sendWifiTryNow();
    _tryingUntil = DateTime.now().add(const Duration(seconds: 8));
    _applyWifiSetup(_wifiSetup.withMode('silent_ap'));
  }

  /// Opens the Wi-Fi page from the icon on page 0 or from the notification drawer.
  void _openWifiPage() {
    if (!_ring.wifiPage) return;
    if (_showNotifications) _closeNotifications();
    Navigator.of(context).popUntil((route) => route.isFirst);
    _animateToLogicalPage(_ring.wifiIndex);
  }

  Widget _buildMainDimmerPage() {
    // Full-screen 3u dimmer with no page title keeps its zero-margin native layout (only when that one widget is the
    // local light: Page 0 may hold any widgets, or none).
    if (_isDimmerMode &&
        _mainPage.title.trim().isEmpty &&
        _mainPage.slots.length == 1 &&
        _mainPage.slots.first.isDeviceLight &&
        _mainPage.slots.first.size == WidgetSize.large) {
      return Container(
        width: 170,
        height: 320,
        color: Colors.black,
        padding: const EdgeInsets.only(bottom: 12.0),
        child: _buildDimmerModePage(
          accentColor: TileSlotPage.resolveAccentColor(_mainPage.slots.first.accent, const Color(0xFFFF9500)),
        ),
      );
    }
    return TileSlotPage(
      pageConfig: _mainPage,
      mainSwitchBuilder: _buildMainWidget,
      localMediaBuilder: _buildLocalMediaWidget,
      haConnected: _haConnected,
      cameraBundles: _cameraBundles,
      store: _haStore,
    );
  }

  HaEntityState _localMediaEntity() {
    return HaEntityState(
      entityId: 'local.media_player',
      state: _mediaPlaybackState,
      name: t('name.media_player'),
      deviceClass: 'speaker',
      attributes: {
        'volume_level': _mediaVolumePct / 100.0,
        'is_volume_muted': _mediaMuted,
        'shuffle': _mediaShuffle,
        'repeat': _mediaRepeat,
        if (_mediaTitle.isNotEmpty) 'media_title': _mediaTitle,
        if (_mediaArtist.isNotEmpty) 'media_artist': _mediaArtist,
        if (_mediaAlbumName.isNotEmpty) 'media_album_name': _mediaAlbumName,
        if (_mediaContentType.isNotEmpty) 'media_content_type': _mediaContentType,
        if (_mediaContentId.isNotEmpty) 'media_content_id': _mediaContentId,
        if (_mediaDurationSec > 0) 'media_duration': _mediaDurationSec,
        if (_mediaDurationSec > 0) 'media_position': _mediaPositionSec,
        if (_mediaDurationSec > 0) 'media_position_updated_at': _mediaPositionUpdatedAt.toIso8601String(),
      },
    );
  }

  void _syncLocalMediaNotifier() {
    _localMediaEntityNotifier.value = {'local.media_player': _localMediaEntity()};
  }

  MediaPlayerControls _localMediaControls() {
    final bool active = _mediaPlaybackState == 'playing' || _mediaPlaybackState == 'paused';
    return MediaPlayerControls(
      canPlayPause: active,
      canStop: active,
      canVolume: true,
      canMute: true,
      canNext: active,
      canPrevious: active,
      canShuffle: true,
      canRepeat: true,
      onNext: UiIpcService.instance.sendMediaNext,
      onPrevious: UiIpcService.instance.sendMediaPrevious,
      onShuffleToggle: (shuffle) {
        setState(() => _mediaShuffle = shuffle);
        _syncLocalMediaNotifier();
        UiIpcService.instance.sendMediaShuffle(shuffle);
      },
      onRepeatCycle: () {
        final nextRepeat = _mediaRepeat == 'off' ? 'all' : (_mediaRepeat == 'all' ? 'one' : 'off');
        setState(() => _mediaRepeat = nextRepeat);
        _syncLocalMediaNotifier();
        UiIpcService.instance.sendMediaRepeat(nextRepeat);
      },
      onPlayPause: () {
        if (_mediaPlaybackState == 'playing') {
          setState(() => _mediaPlaybackState = 'paused');
          _syncLocalMediaNotifier();
          UiIpcService.instance.sendMediaPause();
        } else if (_mediaPlaybackState == 'paused') {
          setState(() => _mediaPlaybackState = 'playing');
          _syncLocalMediaNotifier();
          UiIpcService.instance.sendMediaPlay();
        }
      },
      onStop: () {
        setState(() => _mediaPlaybackState = 'idle');
        _syncLocalMediaNotifier();
        UiIpcService.instance.sendMediaStop();
      },
      onVolumeSet: (level) {
        final pct = (level * 100).round().clamp(0, 100);
        setState(() => _mediaVolumePct = pct);
        _syncLocalMediaNotifier();
        UiIpcService.instance.sendMediaVolume(pct);
      },
      onMuteToggle: (muted) {
        setState(() => _mediaMuted = muted);
        _syncLocalMediaNotifier();
        UiIpcService.instance.sendMediaMute(muted);
      },
    );
  }

  void _openLocalMediaPopup() {
    final ent = _localMediaEntity();
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, __, ___) => MediaPlayerDetailsPopup(
          title: ent.name,
          entity: ent,
          accentColor: mediaPlayerStatusColor(_mediaPlaybackState),
          hasCustomAccent: false,
          entityListenable: _localMediaEntityNotifier,
          controls: _localMediaControls(),
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Widget _buildLocalMediaWidget(SlotConfig slot) {
    final bool hasCustomAccent = slot.accent.trim().isNotEmpty && slot.accent.trim().toLowerCase() != 'default';
    final Color statusColor = mediaPlayerStatusColor(_mediaPlaybackState);
    final Color accentColor = TileSlotPage.resolveAccentColor(slot.accent, statusColor);
    return MediaPlayerCard(
      slot: slot,
      entity: _localMediaEntity(),
      accentColor: accentColor,
      hasCustomAccent: hasCustomAccent,
      isUnlisted: false,
      entityListenable: _localMediaEntityNotifier,
      controls: _localMediaControls(),
    );
  }

  Widget _buildMainWidget(SlotConfig slot) {
    final Color accentColor = TileSlotPage.resolveAccentColor(slot.accent, const Color(0xFFFF9500));
    if (!_isDimmerMode) {
      return SwitchModeButton(
        isPowered: _powerState,
        onToggle: _onPowerToggle,
        label: _entityName,
        iconSvgPath: _iconSvg,
        fillParent: true,
        accentColor: accentColor,
      );
    }
    if (slot.size == WidgetSize.large) {
      return _buildDimmerModePage(accentColor: accentColor);
    }
    return _buildCompactDimmerTile(slot, accentColor: accentColor);
  }

  void _openDimmerPopup() {
    _dimmerPopupTimeout = _kDimmerPopupTimeout;
    setState(() => _showDimmerPopup = true);
    _resetDimmerPopupTimer();
  }

  /// The physical button, which controls the local light, was used: show the light's slider, or keep it up for the time
  /// the user chose. mixpad_uid sends this for every gesture (press, clicks, each step of a hold), and only when it applies.
  void _onButtonActivity(int timeoutSec) {
    if (!_isDimmerMode) return;
    _dimmerPopupTimeout = Duration(seconds: timeoutSec.clamp(1, 300));
    _closeQuickSettings(); // it would cover the slider
    if (!_showDimmerPopup) setState(() => _showDimmerPopup = true);
    _resetDimmerPopupTimer();
  }

  void _closeDimmerPopup() {
    _dimmerPopupTimer?.cancel();
    _dimmerPopupTimer = null;
    if (_showDimmerPopup && mounted) {
      setState(() => _showDimmerPopup = false);
    }
  }

  void _resetDimmerPopupTimer() {
    _dimmerPopupTimer?.cancel();
    if (!_showDimmerPopup) return; // the end of the swipe that closed it
    _dimmerPopupTimer = Timer(_dimmerPopupTimeout, () {
      // A finger resting on the slider sends no event, and is still using it.
      if (_isUserDraggingSlider) {
        _resetDimmerPopupTimer();
      } else {
        _closeDimmerPopup();
      }
    });
  }

  void _openBacklightPopup() {
    setState(() => _showBacklightPopup = true);
    _resetBacklightPopupTimer();
  }

  void _closeBacklightPopup() {
    _backlightPopupTimer?.cancel();
    _backlightPopupTimer = null;
    if (_showBacklightPopup && mounted) {
      setState(() => _showBacklightPopup = false);
    }
  }

  void _resetBacklightPopupTimer() {
    _backlightPopupTimer?.cancel();
    _backlightPopupTimer = Timer(const Duration(seconds: 6), _closeBacklightPopup);
  }

  void _openVolumePopup() {
    setState(() => _showVolumePopup = true);
    _resetVolumePopupTimer();
  }

  void _closeVolumePopup() {
    _volumePopupTimer?.cancel();
    _volumePopupTimer = null;
    if (_showVolumePopup && mounted) {
      setState(() => _showVolumePopup = false);
    }
  }

  void _resetVolumePopupTimer() {
    _volumePopupTimer?.cancel();
    _volumePopupTimer = Timer(const Duration(seconds: 6), _closeVolumePopup);
  }

  Widget _buildCompactDimmerTile(SlotConfig slot, {Color accentColor = const Color(0xFFFF9500)}) {
    final bool isMedium = slot.size == WidgetSize.medium;
    final Color activeBorder = accentColor == const Color(0xFFFF9500)
        ? const Color(0xFFFFB340)
        : (Color.lerp(accentColor, Colors.white, 0.25) ?? accentColor);
    final Color activeContrastFg = TileSlotPage.contrastForegroundFor(accentColor);
    return GestureDetector(
      key: const Key('compact_dimmer_tile'),
      behavior: HitTestBehavior.opaque,
      onTap: _onPowerToggle,
      onDoubleTap: _onDoublePressToggle,
      onLongPress: _openDimmerPopup,
      child: ValueListenableBuilder<double>(
        valueListenable: _actualBrightnessNotifier,
        builder: (context, actual, _) {
          final bool visuallyOn = actual > 0.0;
          final double fill = visuallyOn ? (0.08 + 0.92 * actual.clamp(0.0, 1.0)) : 0.0;
          final bool lightFg = !visuallyOn || fill < 0.48;
          final Color fg = lightFg ? Colors.white : activeContrastFg;
          final Color subFg = !visuallyOn
              ? Colors.white54
              : (fill < 0.22 ? activeBorder : activeContrastFg);
          final String label = visuallyOn ? '${(actual * 100).round().clamp(1, 100)}%' : t('main.off');

          return CustomPaint(
            painter: _CompactDimmerBackdropPainter(
              isPowered: visuallyOn,
              fillFraction: fill,
              accentColor: accentColor,
            ),
            child: isMedium
                ? LayoutBuilder(
                    builder: (context, constraints) {
                      final double height = constraints.maxHeight;
                      final double iconSize = _entityName.isEmpty ? height * 0.5 : height * 0.36;
                      final TextStyle valueStyle = TextStyle(
                        color: subFg,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      );
                      final Widget valueRow = Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(height: 4),
                          Text(label, style: valueStyle),
                        ],
                      );
                      // Mirror the brightness row height above the icon so the icon and
                      // name sit at the exact same coordinates as in SwitchModeButton.
                      return SizedBox(
                        width: double.infinity,
                        height: height,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              IgnorePointer(
                                child: Opacity(opacity: 0.0, child: valueRow),
                              ),
                              LightIcon(iconSvgPath: _iconSvg, color: fg, size: iconSize),
                              if (_entityName.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10.0),
                                  child: Text(
                                    _entityName,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: fg,
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                ),
                              ],
                              valueRow,
                            ],
                          ),
                        ),
                      );
                    },
                  )
                : Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        LightIcon(iconSvgPath: _iconSvg, color: fg, size: 20.0),
                        const SizedBox(height: 3),
                        Flexible(
                          child: Text(
                            _entityName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: fg,
                              fontSize: 12.0,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          label,
                          style: TextStyle(
                            color: subFg,
                            fontSize: 11.0,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
          );
        },
      ),
    );
  }

  /// Builds the dimmer mode page with slider and power button.
  Widget _buildDimmerModePage({Color accentColor = const Color(0xFFFF9500)}) {
    final bool isDefaultAccent = accentColor == const Color(0xFFFF9500);
    final Color activeBorder = isDefaultAccent
        ? const Color(0xFFFFB340)
        : (Color.lerp(accentColor, Colors.white, 0.25) ?? accentColor);
    final Color activeContrastFg = TileSlotPage.contrastForegroundFor(accentColor);
    return Column(
      children: [
        // 1. Top On/Off Button (~1/6 screen height: 52px) with embedded light name & state.
        //
        // Raster cost: the blurred glow under this button used to be re-blurred on the
        // GPU every frame of a slider drag (~6 render passes and ~8 ms of raster CPU per
        // frame, against 1 pass / ~3 ms without it), because the live "NN%" text shared
        // its picture. The engine's raster cache does not pick the layer up on this
        // device (even with RepaintBoundary + isComplex), so the glow is blurred ONCE
        // into a ui.Image at startup (_buildGlowImages) and blitted from then on.
        // The "NN%" text has its own RepaintBoundary so a drag only re-records it.
        RepaintBoundary(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10.0, 12.0, 10.0, 14.0),
            child: CustomPaint(
              painter: _PowerButtonGlowPainter(
                image: _powerState ? _glowOnImage : _glowOffImage,
                tintColor: _powerState && !isDefaultAccent ? accentColor.withValues(alpha: 0.40) : null,
              ),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onPowerToggle,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: double.infinity,
                  height: 52.0,
                  decoration: BoxDecoration(
                    color: _powerState ? accentColor : const Color(0xFF222226),
                    borderRadius: BorderRadius.circular(10.0),
                    border: Border.all(
                      color: _powerState ? activeBorder : const Color(0xFF38383F),
                      width: 1.5,
                    ),
                  ),
                  child: Stack(
                    children: [
                      // The power symbol, left-justified. It is part of the button's picture, not of the live "NN%" text below.
                      Positioned(
                        left: 10.0,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: LightIcon(
                            iconSvgPath: _iconSvg,
                            size: 20.0,
                            color: _powerState ? activeContrastFg : Colors.white,
                          ),
                        ),
                      ),
                      // The name and state are centred in what is left of the button, so a long name cannot run under the symbol.
                      Padding(
                        padding: const EdgeInsets.only(left: 32.0),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              // Light Name
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6.0),
                                child: Text(
                                  _entityName,
                                  style: TextStyle(
                                    color: _powerState ? activeContrastFg : Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.2,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              const SizedBox(height: 2),
                              // Brightness % or ON/OFF State
                              RepaintBoundary(
                                child: ValueListenableBuilder<double>(
                                  valueListenable: _brightnessNotifier,
                                  builder: (context, bright, _) {
                                    final int pct = (bright * 100).round();
                                    final String label = _powerState
                                        ? '$pct%'
                                        : (_isUserDraggingSlider ? t('main.off_pct', {'pct': pct}) : t('main.off'));
                                    return Text(
                                      label,
                                      style: TextStyle(
                                        color: _powerState
                                            ? activeContrastFg
                                            : (_isUserDraggingSlider
                                                ? Colors.white70
                                                : Colors.white38),
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.5,
                                      ),
                                    );
                                  },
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
        ),

        // 3. Sound mixing console style slider taking the rest of the screen
        Expanded(
          child: Center(
            child: ValueListenableBuilder<double>(
              valueListenable: _brightnessNotifier,
              builder: (context, bright, _) {
                return VerticalDimmerSlider(
                  value: bright,
                  isPowered: _powerState,
                  accentColor: accentColor,
                  onChanged: _onBrightnessChanged,
                  onChangeEnd: _onBrightnessChangeEnd,
                  onDragStateChanged: (isDragging) {
                    if (_isUserDraggingSlider != isDragging) {
                      setState(() {
                        _isUserDraggingSlider = isDragging;
                      });
                    }
                    if (isDragging) {
                      _lastUserTouchTime = DateTime.now();
                    }
                  },
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  HaNotification? _activeNotification() {
    final id = _activeNotificationId;
    if (id == null) return null;
    for (final n in _haNotifications) {
      if (n.id == id) return n;
    }
    return null;
  }

  void _minimizeActiveNotification() {
    final id = _activeNotificationId;
    if (id == null) return;
    setState(() => _activeNotificationId = null);
    UiIpcService.instance.sendNotifyMinimize(id);
  }

  void _removeNotificationLocally(String id) {
    final remaining = _haNotifications.where((n) => n.id != id).toList();
    final hasNonSilent = remaining.any((n) => n.severity != HaNotificationSeverity.silent);
    final closedDrawer = _showNotifications && !hasNonSilent;
    setState(() {
      _haNotifications = remaining;
      if (_activeNotificationId == id) _activeNotificationId = null;
      if (closedDrawer) _showNotifications = false;
    });
    if (closedDrawer) _reportUiState();
  }

  void _dismissNotification(String id) {
    _removeNotificationLocally(id);
    UiIpcService.instance.sendNotifyDismiss(id);
  }

  void _triggerNotificationAction(String id, String actionId) {
    HaNotificationAction? matched;
    bool isSticky = false;
    for (final n in _haNotifications) {
      if (n.id == id) {
        isSticky = n.sticky;
        for (final a in n.actions) {
          if (a.id == actionId) {
            matched = a;
            break;
          }
        }
        break;
      }
    }
    if (isSticky) {
      if (_activeNotificationId == id) {
        setState(() => _activeNotificationId = null);
      }
    } else {
      _removeNotificationLocally(id);
    }
    UiIpcService.instance.sendNotifyAction(id, actionId);
    final targetId = matched?.entityId;
    if (targetId != null) {
      final targetEntity = _haEntities[targetId];
      if (targetEntity != null) {
        if (_showNotifications) {
          setState(() => _showNotifications = false);
          _reportUiState();
        }
        openHaEntityPopup(context, entity: targetEntity, entityListenable: _haEntitiesNotifier);
      }
    }
  }

  void _openNotificationFromDrawer(String id) {
    _openDrawerQuickActionId.value = null;
    setState(() {
      _activeNotificationId = id;
    });
    UiIpcService.instance.sendNotifyOpen(id);
  }

  static const Duration _drawerSlide = Duration(milliseconds: 260);

  /// Top-layer drawers rendered above the Navigator so they overlay popups too; mutually exclusive.
  List<Widget> _buildTopDrawers(BuildContext context) {
    final bool showNotif = _showNotifications && !_showSettings;
    final bool showSettings = _showSettings && !_showNotifications;
    final activeNotif = _activeNotification();
    return [
      AnimatedPositioned(
        duration: _drawerSlide,
        curve: Curves.easeOutCubic,
        top: showNotif ? 0 : -320,
        left: 0,
        right: 0,
        height: 320,
        child: PauseWhileAsleep(
          child: TickersWhileShown(
            shown: showNotif,
            slideOut: _drawerSlide,
            child: IgnorePointer(
              ignoring: !showNotif,
              child: Material(
                type: MaterialType.transparency,
                child: _buildNotificationShade(),
              ),
            ),
          ),
        ),
      ),
      // Above the pages, their popups, the video and the notification area, but never over a dark screen. A notification
      // stays on top of it.
      if (_showDimmerPopup && !_displayAsleep)
        Positioned.fill(key: const Key('dimmer_popup_layer'), child: _buildDimmerPopup()),
      if (activeNotif != null)
        Positioned.fill(
          child: PauseWhileAsleep(
            child: HaNotificationPopup(
              notification: activeNotif,
              onMinimize: _minimizeActiveNotification,
              onDismiss: () => _dismissNotification(activeNotif.id),
              onAction: (actionId) => _triggerNotificationAction(activeNotif.id, actionId),
              haEntities: _haEntities,
              haConnected: _haConnected,
            ),
          ),
        ),
      AnimatedPositioned(
        duration: _drawerSlide,
        curve: Curves.easeOutCubic,
        bottom: showSettings ? 0 : -320,
        left: 0,
        right: 0,
        height: 320,
        child: PauseWhileAsleep(
          child: TickersWhileShown(
            shown: showSettings,
            slideOut: _drawerSlide,
            child: IgnorePointer(
              ignoring: !showSettings,
              child: Material(
                type: MaterialType.transparency,
                child: _buildQuickSettingsSheet(),
              ),
            ),
          ),
        ),
      ),
      if (_improvIdentifyActive)
        Positioned.fill(
          child: BleImprovIdentifyOverlay(
            name: _wifiSetup.improvName,
            onDismiss: () {
              _improvIdentifyTimer?.cancel();
              if (mounted) setState(() => _improvIdentifyActive = false);
            },
          ),
        ),
      VoiceReactiveOverlay(
        sessionState: _voiceSessionState,
        amplitudeListenable: _voiceAmplitudeNotifier,
        style: _voiceVisualizer,
        reactiveScreen: _voiceReactiveScreen,
        suppressedByNightMode: _voiceFollowNightMode && (_displayAsleep || _displayNightActive),
      ),
      if (_lcdDeghoster)
        Positioned.fill(
          child: LcdDeghosterOverlay(
            onDismiss: () {
              if (mounted) setState(() => _lcdDeghoster = false);
              _topDrawerBus.notify();
              UiIpcService.instance.sendSetLcdDeghoster(false);
            },
          ),
        ),
    ];
  }

  /// The local light's slider on the whole screen: a long press on its 1u/2u tile opens it, and so does the physical button
  /// (see [_onButtonActivity]).
  Widget _buildDimmerPopup() {
    return Material(
      type: MaterialType.transparency,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          _resetDimmerPopupTimer();
          _dimmerPopupSwipeStart = e.position;
          _dimmerPopupEdgeSwipe =
              e.position.dx < 24 || e.position.dx > 146 || e.position.dy < 24 || e.position.dy > 296;
        },
        onPointerMove: (e) {
          _resetDimmerPopupTimer();
          final start = _dimmerPopupSwipeStart;
          if (start == null) return;
          final dx = (e.position.dx - start.dx).abs();
          final dy = (e.position.dy - start.dy).abs();
          if (dx > 36 || (_dimmerPopupEdgeSwipe && (dx > 28 || dy > 28)) || (!_isUserDraggingSlider && dy > 36)) {
            _dimmerPopupSwipeStart = null;
            _closeDimmerPopup();
          }
        },
        onPointerUp: (_) {
          _resetDimmerPopupTimer();
          _dimmerPopupSwipeStart = null;
          _dimmerPopupEdgeSwipe = false;
        },
        onPointerCancel: (_) {
          _dimmerPopupSwipeStart = null;
          _dimmerPopupEdgeSwipe = false;
        },
        child: Container(
          key: const Key('dimmer_popup'),
          color: Colors.black,
          padding: const EdgeInsets.only(bottom: 8.0),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    GestureDetector(
                      key: const Key('dimmer_popup_close'),
                      onTap: _closeDimmerPopup,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.white12,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.close, color: Colors.white70, size: 14),
                            SizedBox(width: 3),
                            Text(t('main.close'), style: TextStyle(color: Colors.white70, fontSize: 11)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _buildDimmerModePage(
                  accentColor: TileSlotPage.resolveAccentColor(
                    _mainPage.slots
                        .cast<SlotConfig?>()
                        .firstWhere((s) => s!.isDeviceLight, orElse: () => null)
                        ?.accent ??
                        '',
                    const Color(0xFFFF9500),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A popup was swiped down: the notification area comes down on top of it without closing the popup.
  void _openNotificationsFromPopup() {
    if (!mounted) return;
    if (_activeNotificationId != null) {
      _minimizeActiveNotification();
    }
    if (_showNotifications) return;
    setState(() {
      _showNotifications = true;
      _showSettings = false;
    });
    _reportUiState();
  }

  void _closeNotifications() {
    if (!_showNotifications) return;
    setState(() => _showNotifications = false);
    _reportUiState();
  }

  void _closeQuickSettings() {
    if (!_showSettings && !_showBacklightPopup && !_showVolumePopup) return;
    _backlightPopupTimer?.cancel();
    _volumePopupTimer?.cancel();
    setState(() {
      _showSettings = false;
      _showBacklightPopup = false;
      _showVolumePopup = false;
      _confirmReboot = false;
    });
    _reportUiState();
  }

  /// Wraps a full-screen overlay sheet with vertical swipe-to-dismiss handling.
  Widget _wrapVerticalDismiss({
    required bool active,
    required bool dismissDown,
    required VoidCallback onDismiss,
    required Widget child,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (details) {
        _sheetDragStartY = details.globalPosition.dy;
      },
      onVerticalDragUpdate: (details) {
        if (!active || _sheetDragStartY == null) return;
        final delta = details.globalPosition.dy - _sheetDragStartY!;
        if (dismissDown ? delta > 25 : -delta > 25) {
          _sheetDragStartY = null;
          onDismiss();
        }
      },
      onVerticalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0;
        if (active && (dismissDown ? velocity > 250 : velocity < -250)) {
          onDismiss();
        }
        _sheetDragStartY = null;
      },
      onVerticalDragCancel: () => _sheetDragStartY = null,
      child: child,
    );
  }

  Color _haStatusColor() => _haAssociated
      ? (_haConnected ? const Color(0xFF18BCF2) : const Color(0xFFEF4444))
      : Colors.white38;

  Color _wifiRssiColor() {
    if (!_wifiConnected) return Colors.white38;
    if (_wifiRssi >= -60) return const Color(0xFF22C55E);
    if (_wifiRssi >= -75) return const Color(0xFFFF9500);
    return const Color(0xFFEF4444);
  }

  IconData _wifiSignalIcon() {
    if (!_wifiConnected) return Icons.wifi_off;
    if (_wifiRssi >= -60) return Icons.wifi;
    if (_wifiRssi >= -75) return Icons.wifi_2_bar;
    return Icons.wifi_1_bar;
  }

  Color _socTempColor() {
    final t = _socTempC;
    if (t == null) return Colors.white70;
    if (t < 60.0) return const Color(0xFF22C55E);
    if (t < 75.0) return const Color(0xFFFF9500);
    return const Color(0xFFEF4444);
  }

  Widget _buildNotificationShade() {
    return _wrapVerticalDismiss(
      active: _showNotifications,
      dismissDown: false,
      onDismiss: _closeNotifications,
      child: Container(
        color: const Color(0xF2121212),
        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          t('main.notifications'),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.home_rounded,
                        key: const Key('notif_ha_status_icon'),
                        color: _haStatusColor(),
                        size: 15,
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _wifiSignalIcon(),
                        key: const Key('notif_wifi_status_icon'),
                        color: _wifiRssiColor(),
                        size: 15,
                      ),
                      if (_mediaMuted) ...[
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.volume_off,
                          key: Key('notif_mute_status_icon'),
                          color: Color(0xFFFCA5A5),
                          size: 15,
                        ),
                      ],
                    ],
                  ),
                ),
                GestureDetector(
                  onTap: _closeNotifications,
                  child: const Icon(Icons.keyboard_arrow_up, color: Colors.white70, size: 22),
                ),
              ],
            ),
            const Divider(color: Colors.white24, height: 16),
            Expanded(
              child: _buildNotificationDrawerBody(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNotificationDrawerBody() {
    final tiers = HaNotificationTiers.fromList(_haNotifications);
    final hasMedia = _mediaPlaybackState == 'playing' || _mediaPlaybackState == 'paused';
    final hasCommandCenter = _wifiSetup.page || hasMedia;
    if (tiers.isEmpty && !hasCommandCenter) {
      return Center(
        child: Text(
          t('main.no_alerts'),
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white38, fontSize: 12),
        ),
      );
    }

    final rows = <Widget>[
      // 1. Unacknowledged / non-acknowledgeable critical notifications
      for (final n in tiers.unackCritical)
        HaNotificationDrawerRow(
          notification: n,
          onTap: () => _openNotificationFromDrawer(n.id),
          haEntities: _haEntities,
          haConnected: _haConnected,
        ),
      // 2. Command Center (Wi-Fi setup/recovery first, then Now Playing)
      if (_wifiSetup.page) ...[
        WifiSetupShadeRow(
          setup: _wifiSetup,
          receivedAt: _wifiSetupAt,
          onSetUpFull: UiIpcService.instance.sendWifiSetupFull,
          onTryNow: _tryWifiNow,
          onOpenPage: _openWifiPage,
        ),
        const SizedBox(height: 8),
      ],
      if (hasMedia) ...[
        _buildNotificationMediaButton(),
        const SizedBox(height: 8),
      ],
      // 3. Acknowledged critical notifications
      for (final n in tiers.ackCritical)
        HaNotificationDrawerRow(
          notification: n,
          onTap: () => _openNotificationFromDrawer(n.id),
          haEntities: _haEntities,
          haConnected: _haConnected,
        ),
      // 4. Normal notifications
      for (final n in tiers.normal)
        HaNotificationDrawerRow(
          notification: n,
          onTap: () => _openNotificationFromDrawer(n.id),
          onDismiss: () => _dismissNotification(n.id),
          onAction: (actionId) => _triggerNotificationAction(n.id, actionId),
          openQuickActionId: _openDrawerQuickActionId,
          haEntities: _haEntities,
          haConnected: _haConnected,
        ),
      // 5. Silent notifications
      for (final n in tiers.silent)
        HaNotificationDrawerRow(
          notification: n,
          onTap: () => _openNotificationFromDrawer(n.id),
          onDismiss: () => _dismissNotification(n.id),
          onAction: (actionId) => _triggerNotificationAction(n.id, actionId),
          openQuickActionId: _openDrawerQuickActionId,
          haEntities: _haEntities,
          haConnected: _haConnected,
        ),
    ];

    return ListView(
      key: const Key('notif_drawer_list'),
      padding: EdgeInsets.zero,
      children: rows,
    );
  }

  Widget _buildNotificationMediaButton() {
    final ent = _localMediaEntity();
    final headline = mediaPlayerHeadline(ent.attributes);
    final String primary = headline.primary.isNotEmpty ? headline.primary : ent.name;
    final String secondary = headline.secondary;
    final Color statusColor = mediaPlayerStatusColor(_mediaPlaybackState);
    final IconData icon = mediaPlayerStatusIcon(_mediaPlaybackState, contentType: _mediaContentType);

    return GestureDetector(
      key: const Key('notif_media_player_btn'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _closeNotifications();
        _openLocalMediaPopup();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF1F1F24),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: statusColor.withValues(alpha: 0.45), width: 1),
        ),
        child: Row(
          children: [
            Icon(icon, color: statusColor, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    primary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  if (secondary.isNotEmpty)
                    Text(
                      secondary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white60, fontSize: 11),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, color: Colors.white54, size: 18),
          ],
        ),
      ),
    );
  }

  int _backlightLevel() => ((_displayBrightnessPct * 8) / 100.0).round().clamp(1, 8);

  int _levelToPct(int level) => ((level.clamp(1, 8) * 100) / 8.0).round().clamp(1, 100);

  Widget _buildQuickSettingsSheet() {
    final Color haColor = _haStatusColor();
    final String haText = _haAssociated ? (_haConnected ? t('main.connected') : t('main.disconnected')) : t('main.not_paired');
    final int level = _backlightLevel();
    // On the setup hotspot the device is the access point: show its name and address.
    final bool onHotspot = _wifiSetup.known && _wifiSetup.hotspotOpen;
    final String wifiText = onHotspot
        ? _wifiSetup.apSsid
        : _wifiConnected
            ? (_wifiSsid.isNotEmpty ? _wifiSsid : t('main.connected'))
            : t('main.disconnected');
    final String ipText = onHotspot ? _wifiSetup.apIp : (_deviceIp.isNotEmpty ? _deviceIp : '--');
    final String rssiText = _wifiConnected ? '$_wifiRssi dBm' : '--';
    final String socText = _socTempC != null ? '${_socTempC!.toStringAsFixed(1)}°C' : '--';

    return _wrapVerticalDismiss(
      active: _showSettings,
      dismissDown: true,
      onDismiss: _closeQuickSettings,
      child: Stack(
        children: [
          Container(
            color: const Color(0xF2121212),
            padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      t('main.quick_settings'),
                      style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                    ),
                    GestureDetector(
                      onTap: _closeQuickSettings,
                      child: const Icon(Icons.keyboard_arrow_down, color: Colors.white70, size: 22),
                    ),
                  ],
                ),
                const Divider(color: Colors.white24, height: 14),
                Text(t('main.ip', {'ip': ipText}), style: const TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Text('Wi-Fi: ', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    Expanded(
                      child: MarqueeText(
                        text: wifiText,
                        active: _showSettings,
                        style: TextStyle(
                          color: (_wifiConnected || onHotspot) ? Colors.white : Colors.white38,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text(t('main.rssi'), style: TextStyle(color: Colors.white70, fontSize: 12)),
                    Text(
                      rssiText,
                      style: TextStyle(color: _wifiRssiColor(), fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text(t('main.soc'), style: TextStyle(color: Colors.white70, fontSize: 12)),
                    Text(
                      socText,
                      style: TextStyle(color: _socTempColor(), fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Text('HA: ', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    Text(
                      haText,
                      key: const Key('ha_status_text'),
                      style: TextStyle(color: haColor, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                // The Bluetooth proxy, read-only (it is turned on and off from the web console or Home Assistant).
                if (_bleProxy.known) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Text(t('main.ble_proxy'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
                      Expanded(
                        child: MarqueeText(
                          key: const Key('ble_proxy_text'),
                          text: _bleProxy.text,
                          active: _showSettings,
                          style: TextStyle(color: _bleProxy.color, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        onTap: _openBacklightPopup,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.white10,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.white24, width: 1),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.brightness_6_outlined, color: Color(0xFFFF9500), size: 13),
                                  SizedBox(width: 3),
                                  Text(t('main.lcd'), style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                                ],
                              ),
                              Text('$level/8', style: const TextStyle(color: Colors.white70, fontSize: 10.5)),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: GestureDetector(
                        key: const Key('quick_volume_btn'),
                        onTap: _openVolumePopup,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.white10,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.white24, width: 1),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _mediaMuted ? Icons.volume_off : Icons.volume_up,
                                    color: _mediaMuted ? const Color(0xFFFCA5A5) : const Color(0xFF38BDF8),
                                    size: 13,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(t('main.vol'), style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                                ],
                              ),
                              Text(
                                _mediaMuted ? t('main.mute') : '$_mediaVolumePct%',
                                style: const TextStyle(color: Colors.white70, fontSize: 10.5),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
            if (_rebooting)
              Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 8.0),
                  child: Text(
                    t('main.committing'),
                    style: TextStyle(color: Color(0xFFFCA5A5), fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                ),
              )
            else if (_confirmReboot)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    t('main.confirm_reboot'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onTap: () => setState(() => _confirmReboot = false),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 7),
                            decoration: BoxDecoration(
                              color: Colors.white12,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              t('main.cancel'),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.white70, fontSize: 11.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GestureDetector(
                          onTap: () {
                            setState(() {
                              _rebooting = true;
                              _confirmReboot = false;
                            });
                            UiIpcService.instance.sendReboot();
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 7),
                            decoration: BoxDecoration(
                              color: const Color(0xFFDC2626),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              t('main.reboot'),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              )
            else
              GestureDetector(
                onTap: () => setState(() => _confirmReboot = true),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0x2EEF4444),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0x88EF4444), width: 1),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.restart_alt, color: Color(0xFFFCA5A5), size: 15),
                      SizedBox(width: 5),
                      Text(
                        t('main.reboot_device'),
                        style: TextStyle(color: Color(0xFFFCA5A5), fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 6),
            Center(
              child: TextButton.icon(
                onPressed: _closeQuickSettings,
                icon: const Icon(Icons.close, color: Colors.white70, size: 16),
                label: Text(t('main.close'), style: TextStyle(color: Colors.white70, fontSize: 12)),
              ),
            ),
          ],
        ),
      ),
      if (_showBacklightPopup)
        Positioned.fill(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _resetBacklightPopupTimer(),
            child: GestureDetector(
              onTap: _closeBacklightPopup,
              child: Container(
                color: const Color(0xCC000000),
                alignment: Alignment.center,
                child: GestureDetector(
                  onTap: () {},
                child: Container(
                  width: double.infinity,
                  height: double.infinity,
                  margin: const EdgeInsets.all(8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1C1C1E),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white24, width: 1),
                  ),
                  child: Column(
                    children: [
                      Text(
                        t('main.backlight'),
                        style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$_displayBrightnessPct%',
                        key: const Key('backlight_level_text'),
                        style: const TextStyle(color: Color(0xFFFF9500), fontSize: 22, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: GestureDetector(
                          key: const Key('backlight_up_btn'),
                          onTap: level < 8
                              ? () {
                                  final pct = _levelToPct(level + 1);
                                  setState(() => _displayBrightnessPct = pct);
                                  UiIpcService.instance.sendDisplayBrightness(pct);
                                }
                              : null,
                          child: Container(
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: level < 8 ? Colors.white12 : Colors.white10,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: level < 8 ? Colors.white24 : Colors.white10),
                            ),
                            child: Center(
                              child: Icon(
                                Icons.keyboard_arrow_up,
                                color: level < 8 ? Colors.white : Colors.white24,
                                size: 42,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: GestureDetector(
                          key: const Key('backlight_down_btn'),
                          onTap: level > 1
                              ? () {
                                  final pct = _levelToPct(level - 1);
                                  setState(() => _displayBrightnessPct = pct);
                                  UiIpcService.instance.sendDisplayBrightness(pct);
                                }
                              : null,
                          child: Container(
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: level > 1 ? Colors.white12 : Colors.white10,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: level > 1 ? Colors.white24 : Colors.white10),
                            ),
                            child: Center(
                              child: Icon(
                                Icons.keyboard_arrow_down,
                                color: level > 1 ? Colors.white : Colors.white24,
                                size: 42,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      GestureDetector(
                        key: const Key('backlight_off_btn'),
                        onTap: () {
                          UiIpcService.instance.sendSleepDisplay();
                          setState(() {
                            _showBacklightPopup = false;
                            _showSettings = false;
                            _displayAsleep = true;
                          });
                          _reportUiState();
                        },
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            color: const Color(0x2EEF4444),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0x88EF4444), width: 1),
                          ),
                          child: Text(
                            t('main.turn_off'),
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Color(0xFFFCA5A5), fontSize: 12.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: _closeBacklightPopup,
                        child: Text(t('main.done'), style: TextStyle(color: Colors.white70, fontSize: 12.5)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ),
        ),
      if (_showVolumePopup)
        Positioned.fill(
          key: const Key('volume_popup'),
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _resetVolumePopupTimer(),
            child: GestureDetector(
              onTap: _closeVolumePopup,
              child: Container(
                color: const Color(0xCC000000),
                alignment: Alignment.center,
                child: GestureDetector(
                  onTap: () {},
                  child: Container(
                    width: double.infinity,
                    height: double.infinity,
                    margin: const EdgeInsets.all(8),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1C1C1E),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white24, width: 1),
                    ),
                    child: Column(
                      children: [
                        Expanded(
                          child: MediaVolumeControl(
                            title: t('main.speaker_volume'),
                            volumePct: _mediaVolumePct,
                            muted: _mediaMuted,
                            levelKey: const Key('volume_level_text'),
                            upKey: const Key('volume_up_btn'),
                            downKey: const Key('volume_down_btn'),
                            muteKey: const Key('volume_mute_btn'),
                            onSetVolumePct: (next) {
                              setState(() {
                                _mediaVolumePct = next;
                                _mediaMuted = false;
                              });
                              _syncLocalMediaNotifier();
                              UiIpcService.instance.sendMediaVolume(next);
                            },
                            onToggleMute: (nextMute) {
                              setState(() => _mediaMuted = nextMute);
                              _syncLocalMediaNotifier();
                              UiIpcService.instance.sendMediaMute(nextMute);
                            },
                          ),
                        ),
                        const SizedBox(height: 4),
                        TextButton(
                          onPressed: _closeVolumePopup,
                          child: Text(t('main.done'), style: TextStyle(color: Colors.white70, fontSize: 12.5)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
    );
  }
}

/// Blits the pre-blurred glow (on) or drop shadow (off) behind the power button.
///
/// The image is produced once by [_MixPadHomeScreenState._buildGlowImages]; until
/// it is ready nothing is drawn. No MaskFilter runs at paint time.
class _PowerButtonGlowPainter extends CustomPainter {
  /// Transparent margin around the button rect inside the glow image, in
  /// logical pixels. Must cover the shadow offset plus the blur extent.
  static const double margin = 16.0;

  final ui.Image? image;
  final Color? tintColor;

  const _PowerButtonGlowPainter({required this.image, this.tintColor});

  /// Renders the blurred shadow for a button of [size] into an image.
  /// Same geometry as the BoxShadow it replaces: offset (0, 2), corner radius 10.
  static Future<ui.Image> render(Size size, Color color, double blurRadius) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final rrect = RRect.fromRectAndRadius(
      (const Offset(margin, margin + 2.0)) & size,
      const Radius.circular(10.0),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          Shadow.convertRadiusToSigma(blurRadius),
        ),
    );
    return recorder.endRecording().toImage(
          (size.width + 2 * margin).ceil(),
          (size.height + 2 * margin).ceil(),
        );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final img = image;
    if (img == null) return;
    final paint = Paint();
    if (tintColor != null) {
      paint.colorFilter = ColorFilter.mode(tintColor!, BlendMode.srcIn);
    }
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      Rect.fromLTWH(-margin, -margin, size.width + 2 * margin, size.height + 2 * margin),
      paint,
    );
  }

  @override
  bool shouldRepaint(_PowerButtonGlowPainter oldDelegate) =>
      oldDelegate.image != image || oldDelegate.tintColor != tintColor;
}

/// Draws the compact dimmer tile's dark-grey backdrop, bottom-to-top accent brightness fill,
/// and border (accent outline when ON even at 1% brightness).
class _CompactDimmerBackdropPainter extends CustomPainter {
  final bool isPowered;
  final double fillFraction;
  final Color accentColor;

  const _CompactDimmerBackdropPainter({
    required this.isPowered,
    required this.fillFraction,
    this.accentColor = const Color(0xFFFF9500),
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(14.0));

    canvas.drawRRect(rrect, Paint()..color = const Color(0xFF222226));

    if (isPowered && fillFraction > 0) {
      final fillHeight = (size.height * fillFraction.clamp(0.0, 1.0)).clamp(0.0, size.height);
      paintCardPart(
        canvas,
        rrect,
        Rect.fromLTWH(0, size.height - fillHeight, size.width, fillHeight),
        lightLevelPaint(rect, accentColor),
      );
    }

    final Color activeBorder = accentColor == const Color(0xFFFF9500)
        ? const Color(0xFFFFB340)
        : (Color.lerp(accentColor, Colors.white, 0.25) ?? accentColor);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = isPowered ? activeBorder : const Color(0xFF38383F)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isPowered ? 2.0 : 1.5,
    );
  }

  @override
  bool shouldRepaint(_CompactDimmerBackdropPainter oldDelegate) {
    return oldDelegate.isPowered != isPowered ||
        oldDelegate.fillFraction != fillFraction ||
        oldDelegate.accentColor != accentColor;
  }
}

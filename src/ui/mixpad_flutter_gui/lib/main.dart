import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'models/layout_config.dart';
import 'services/hardware_service.dart';
import 'services/ui_ipc_service.dart';
import 'widgets/dimmer_slider.dart';
import 'widgets/tile_slot_view.dart';
import 'widgets/switch_mode_button.dart';
import 'widgets/svg_icon.dart';

void main() {
  runApp(const MixPadApp());
}

class MixPadApp extends StatelessWidget {
  const MixPadApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MixPad D1',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: Colors.black,
        primaryColor: const Color(0xFFFF9500),
      ),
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
  late PageController _pageController;
  int _currentPage = 1;

  // Dimmer State
  bool _powerState = false;
  double _brightness = 0.50; // 0.0 to 1.0
  final ValueNotifier<double> _brightnessNotifier = ValueNotifier<double>(0.50);
  bool _isUserDraggingSlider = false;
  DateTime _lastUserTouchTime = DateTime.fromMillisecondsSinceEpoch(0);

  // Test Page (Left of Main Page: Page 0)
  double _testSliderVal = 0.50;
  final ValueNotifier<double> _testSliderNotifier = ValueNotifier<double>(0.50);
  bool _useNativeSlider = false;

  // Layout Configuration
  late UiLayout _layout;

  // Live Frame Diagnostics
  double _fps = 60.0;
  double _uiBuildMs = 1.5;
  double _gpuRasterMs = 3.5;
  final ValueNotifier<String> _perfStatsNotifier = ValueNotifier<String>('60.0 FPS | UI:1.5ms | GPU:3.5ms');

  // Drawer / Overlay States
  bool _showSettings = false;
  bool _showNotifications = false;
  bool _confirmReboot = false;
  bool _rebooting = false;

  // Display Night Mode Sleep State
  bool _displayAsleep = false;
  bool _absorbingWakeTap = false;
  Timer? _wakeAbsorbTimer;

  // Custom Light / Room Entity Name & Icon
  String _entityName = 'Living Room';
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
    _pageController = PageController(initialPage: 1);
    _layout = UiLayout.defaultLayout();
    _loadInitialConfig();
    _initHardwareState();
    _buildGlowImages();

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

  Future<void> _loadInitialConfig() async {
    try {
      final file = File('/userdata/cfg/dimmer.json');
      if (await file.exists()) {
        final document = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final data = document['data'] as Map<String, dynamic>;
        final name = data['name'] as String?;
        final mode = data['mode'] as String?;
        final iconSvg = data['icon_svg'] as String?;
        if (mounted && (name?.isNotEmpty == true || mode != null || iconSvg != null)) {
          setState(() {
            if (name?.isNotEmpty == true) _entityName = name!;
            if (mode != null) _isDimmerMode = mode != 'switch';
            if (iconSvg != null) _iconSvg = iconSvg.trim();
          });
        }
      }
    } catch (error) {
      debugPrint('Could not load persisted dimmer settings: $error');
    }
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

      // Isolate dimmer state changes from root tree rebuilds during active touch
      if (target == 'dimmer_state' || cmd == 'dimmer_state') {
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
        if (needsState) {
          setState(() {});
        }
        return;
      }

      if (target == 'display_state' || cmd == 'display_state') {
        final asleep = params['asleep'] == true;
        if (_displayAsleep != asleep) {
          setState(() {
            _displayAsleep = asleep;
            if (asleep) {
              _absorbingWakeTap = false;
              _wakeAbsorbTimer?.cancel();
            }
          });
        }
        return;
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
            // The slider leaves the tree in switch mode; don't leave its drag flag stuck.
            if (!_isDimmerMode) _isUserDraggingSlider = false;
          }
          if (params.containsKey('icon_svg')) {
            _iconSvg = params['icon_svg']?.toString().trim() ?? '';
          }
          return;
        }
        switch (target) {
          case 'home':
            _showNotifications = false;
            _showSettings = false;
            if (_currentPage != 1) {
              _pageController.animateToPage(
                1,
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
              );
            }
            break;
          case 'next':
            _showNotifications = false;
            _showSettings = false;
            if (_currentPage < 1 + _layout.pages.length) {
              _pageController.nextPage(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
              );
            }
            break;
          case 'prev':
            _showNotifications = false;
            _showSettings = false;
            if (_currentPage > 0) {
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
            _pageController.animateToPage(
              p,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
            );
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
        }
      });
      _reportUiState();
    });
  }

  void _reportUiState() {
    UiIpcService.instance.sendState(_currentPage, _showNotifications, _showSettings);
  }

  void _simulateClick(double x, double y) {
    final pos = Offset(x, y);
    WidgetsBinding.instance.handlePointerEvent(
      PointerDownEvent(
        pointer: 99,
        position: pos,
      ),
    );
    Future.delayed(const Duration(milliseconds: 60), () {
      WidgetsBinding.instance.handlePointerEvent(
        PointerUpEvent(
          pointer: 99,
          position: pos,
        ),
      );
    });
  }

  @override
  void dispose() {
    _wakeAbsorbTimer?.cancel();
    _pageController.dispose();
    _glowOnImage?.dispose();
    _glowOffImage?.dispose();
    _brightnessNotifier.dispose();
    HardwareService.instance.dispose();
    UiIpcService.instance.stop();
    super.dispose();
  }

  void _onPowerToggle() {
    if (_displayAsleep || _absorbingWakeTap) return;
    final newState = !_powerState;
    setState(() {
      _powerState = newState;
    });
    HardwareService.instance.setPower(newState);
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
    return Scaffold(
      backgroundColor: Colors.black,
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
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
            AbsorbPointer(
              absorbing: _displayAsleep || _absorbingWakeTap,
              child: Stack(
                children: [
          // Master Horizontal PageView
          PageView.builder(
            controller: _pageController,
            physics: _isUserDraggingSlider
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            onPageChanged: (idx) {
              setState(() {
                _currentPage = idx;
                _showSettings = false;
                _showNotifications = false;
              });
              _reportUiState();
            },
            itemCount: 2 + _layout.pages.length,
            itemBuilder: (context, index) {
              if (index == 0) {
                return _buildTestSliderPage();
              }
              if (index == 1) {
                return _buildMainDimmerPage();
              }
              // Page 2..N: return home on swipe up
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragEnd: (details) {
                  if ((details.primaryVelocity ?? 0) < -250) {
                    _pageController.animateToPage(
                      1,
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
                child: TileSlotPage(pageConfig: _layout.pages[index - 2]),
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

          // Bottom Edge Swipe Detector for Quick Settings (Edge zone: 18px) - only on dimmer page
          if (_currentPage == 1)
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

          // Top Notification Shade (Animates Down)
          AnimatedPositioned(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            top: _showNotifications ? 0 : -320,
            left: 0,
            right: 0,
            height: 320,
            child: _buildNotificationShade(),
          ),

          // Bottom Quick Settings Overlay (Animates Up)
          AnimatedPositioned(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            bottom: _showSettings ? 0 : -320,
            left: 0,
            right: 0,
            height: 320,
            child: _buildQuickSettingsSheet(),
          ),
                ],
              ),
            ),
            if (_displayAsleep)
              const Positioned.fill(
                key: Key('display_sleep_veil'),
                child: ColoredBox(color: Color(0xFF000000)),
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

  Widget _buildMainDimmerPage() {
    return Container(
      width: 170,
      height: 320,
      color: Colors.black,
      padding: const EdgeInsets.only(bottom: 12.0),
      child: _isDimmerMode
          ? _buildDimmerModePage()
          : _buildSwitchModePage(),
    );
  }

  /// Builds the dimmer mode page with slider and power button.
  Widget _buildDimmerModePage() {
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
              ),
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _onPowerToggle(),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: double.infinity,
                  height: 52.0,
                  decoration: BoxDecoration(
                    color: _powerState ? const Color(0xFFFF9500) : const Color(0xFF222226),
                    borderRadius: BorderRadius.circular(10.0),
                    border: Border.all(
                      color: _powerState ? const Color(0xFFFFB340) : const Color(0xFF38383F),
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
                            color: _powerState ? Colors.black : Colors.white,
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
                                    color: _powerState ? Colors.black : Colors.white,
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
                                        : (_isUserDraggingSlider ? 'OFF · $pct%' : 'OFF');
                                    return Text(
                                      label,
                                      style: TextStyle(
                                        color: _powerState
                                            ? Colors.black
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

  /// Switch mode: the whole page is one big on/off button (no slider). The mode is set from the
  /// web UI or the API only; this page just follows it.
  Widget _buildSwitchModePage() {
    return Center(
      child: SwitchModeButton(
        isPowered: _powerState,
        onToggle: _onPowerToggle,
        label: _entityName,
        iconSvgPath: _iconSvg,
      ),
    );
  }

  void _closeNotifications() {
    if (!_showNotifications) return;
    setState(() => _showNotifications = false);
    _reportUiState();
  }

  void _closeQuickSettings() {
    if (!_showSettings) return;
    setState(() {
      _showSettings = false;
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
                const Text(
                  'Notifications',
                  style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                ),
                GestureDetector(
                  onTap: _closeNotifications,
                  child: const Icon(Icons.keyboard_arrow_up, color: Colors.white70, size: 22),
                ),
              ],
            ),
            const Divider(color: Colors.white24, height: 16),
            const Expanded(
              child: Center(
                child: Text(
                  'No new alerts\n\nAll devices normal',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickSettingsSheet() {
    return _wrapVerticalDismiss(
      active: _showSettings,
      dismissDown: true,
      onDismiss: _closeQuickSettings,
      child: Container(
        color: const Color(0xF2121212),
        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Quick Settings',
                  style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                ),
                GestureDetector(
                  onTap: _closeQuickSettings,
                  child: const Icon(Icons.keyboard_arrow_down, color: Colors.white70, size: 22),
                ),
              ],
            ),
            const Divider(color: Colors.white24, height: 16),
            const Text('IP: 192.168.1.231', style: TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 6),
            const Text('Wi-Fi: Connected', style: TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 6),
            const Text('Display: 170x320 60Hz', style: TextStyle(color: Colors.white70, fontSize: 12)),
            const Spacer(),
            if (_rebooting)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 8.0),
                  child: Text(
                    'Committing & rebooting...',
                    style: TextStyle(color: Color(0xFFFCA5A5), fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                ),
              )
            else if (_confirmReboot)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Save dimmer state & reboot?',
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
                            child: const Text(
                              'Cancel',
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
                            child: const Text(
                              'Reboot',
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
                    children: const [
                      Icon(Icons.restart_alt, color: Color(0xFFFCA5A5), size: 15),
                      SizedBox(width: 5),
                      Text(
                        'Reboot Device',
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
                label: const Text('Close', style: TextStyle(color: Colors.white70, fontSize: 12)),
              ),
            ),
          ],
        ),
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

  const _PowerButtonGlowPainter({required this.image});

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
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      Rect.fromLTWH(-margin, -margin, size.width + 2 * margin, size.height + 2 * margin),
      Paint(),
    );
  }

  @override
  bool shouldRepaint(_PowerButtonGlowPainter oldDelegate) => oldDelegate.image != image;
}

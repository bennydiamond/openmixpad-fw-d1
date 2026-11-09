import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ui_ipc_service.dart';

class HardwareDimmerStatus {
  final bool powerState;
  final double brightness; // 0.0 to 1.0

  HardwareDimmerStatus({required this.powerState, required this.brightness});
}

class HardwareService {
  static final HardwareService instance = HardwareService._();
  HardwareService._();

  static final RegExp _uint32RegExp = RegExp(r'uint32\s+(\d+)');

  DateTime _lastBrightnessSend = DateTime.fromMillisecondsSinceEpoch(0);
  int? _pendingBrightness;
  Timer? _debounceTimer;

  Process? _monitorProcess;
  bool _isMonitoring = false;

  bool _currentPower = false;
  double _currentBrightness = 0.5;

  bool get currentPower => _currentPower;
  double get currentBrightness => _currentBrightness;

  /// Starts continuous real-time D-Bus signal monitoring.
  /// Fires whenever physical buttons, dimmer coordinator, HA, or web UI update state.
  void startMonitoring({
    required Function(bool isPowered, double brightness) onStateChanged,
  }) {
    if (_isMonitoring) return;
    _isMonitoring = true;
    _startDbusMonitor(onStateChanged);
  }

  void _startDbusMonitor(Function(bool isPowered, double brightness) onStateChanged) async {
    try {
      _monitorProcess?.kill();
      // Listen to both DimmerCoordinator and direct Dimmer paths
      _monitorProcess = await Process.start('/usr/bin/dbus-monitor', [
        '--system',
        "type='signal',path='/org/mixpad/DimmerCoordinator'",
        "type='signal',path='/org/mixpad/Dimmer'",
      ]);

      String? expectingMode;

      _monitorProcess!.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        final trimmed = line.trim();
        if (trimmed.startsWith('string "State"')) {
          expectingMode = 'State';
        } else if (trimmed.startsWith('string "Brightness"')) {
          expectingMode = 'Brightness';
        } else if (expectingMode == 'State' && trimmed.contains('boolean')) {
          final isTrue = trimmed.contains('true');
          expectingMode = null;
          if (_currentPower != isTrue) {
            _currentPower = isTrue;
            onStateChanged(_currentPower, _currentBrightness);
          }
        } else if (expectingMode == 'Brightness' && trimmed.contains('uint32')) {
          final match = _uint32RegExp.firstMatch(trimmed);
          if (match != null) {
            final pct = int.tryParse(match.group(1)!) ?? 50;
            final newB = (pct / 100.0).clamp(0.01, 1.0);
            expectingMode = null;
            if ((_currentBrightness - newB).abs() >= 0.005) {
              _currentBrightness = newB;
              onStateChanged(_currentPower, _currentBrightness);
            }
          } else {
            expectingMode = null;
          }
        }
      }, onError: (_) {
        _reconnect(onStateChanged);
      }, onDone: () {
        _reconnect(onStateChanged);
      });
    } catch (_) {
      // In host dev environment
    }
  }

  void _reconnect(Function(bool isPowered, double brightness) onStateChanged) {
    if (!_isMonitoring) return;
    Future.delayed(const Duration(seconds: 2), () {
      _startDbusMonitor(onStateChanged);
    });
  }

  /// Queries the current dimmer state directly from mixpad_dimmer CLI.
  Future<HardwareDimmerStatus?> getStatus() async {
    try {
      final res = await Process.run('/oem/mixpad_dimmer', ['status']);
      if (res.exitCode == 0) {
        final out = res.stdout.toString();
        bool isPowered = false;
        double brightness = 0.5;

        for (final line in out.split('\n')) {
          if (line.contains('Output State')) {
            isPowered = line.contains('ON');
          } else if (line.contains('Target Brightness')) {
            final match = RegExp(r'(\d+)%').firstMatch(line);
            if (match != null) {
              final pct = int.tryParse(match.group(1) ?? '50') ?? 50;
              brightness = (pct / 100.0).clamp(0.01, 1.0);
            }
          }
        }
        _currentPower = isPowered;
        _currentBrightness = brightness;
        return HardwareDimmerStatus(powerState: isPowered, brightness: brightness);
      }
    } catch (_) {
      // Hardware CLI not found in emulator/dev host
    }
    return null;
  }

  /// Sets power state (ON / OFF).
  Future<void> setPower(bool on) async {
    _currentPower = on;
    UiIpcService.instance.sendDimmerPower(on);
  }

  /// Sets brightness level (0.0 to 1.0), rate-limited to 4 updates/sec (250ms) during dragging.
  void setBrightness(double val, {bool immediate = false}) {
    final pct = (val * 100.0).round().clamp(1, 100);
    _pendingBrightness = pct;
    _currentBrightness = val;

    final now = DateTime.now();
    final elapsed = now.difference(_lastBrightnessSend).inMilliseconds;

    if (immediate) {
      _debounceTimer?.cancel();
      _sendBrightness(pct);
      return;
    }

    if (elapsed >= 250) {
      _debounceTimer?.cancel();
      _sendBrightness(pct);
    } else {
      // Schedule trailing emission so last dragged value within window is never missed
      if (_debounceTimer == null || !_debounceTimer!.isActive) {
        final remaining = 250 - elapsed;
        _debounceTimer = Timer(Duration(milliseconds: remaining > 0 ? remaining : 50), () {
          if (_pendingBrightness != null) {
            _sendBrightness(_pendingBrightness!);
          }
        });
      }
    }
  }

  void _sendBrightness(int pct) {
    _lastBrightnessSend = DateTime.now();
    _pendingBrightness = null;
    _debounceTimer?.cancel();
    UiIpcService.instance.sendDimmerBrightness(pct);
  }

  void dispose() {
    _isMonitoring = false;
    _monitorProcess?.kill();
    _debounceTimer?.cancel();
  }
}

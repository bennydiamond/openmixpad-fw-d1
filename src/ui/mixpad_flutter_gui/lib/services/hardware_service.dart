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

  DateTime _lastBrightnessSend = DateTime.fromMillisecondsSinceEpoch(0);
  int? _pendingBrightness;
  Timer? _debounceTimer;

  bool _currentPower = false;
  double _currentBrightness = 0.5;

  bool get currentPower => _currentPower;
  double get currentBrightness => _currentBrightness;

  void Function(bool isPowered, double brightness)? _onStateChanged;

  /// Registers listener for dimmer state changes (driven by in-process IPC from mixpad_uid).
  void startMonitoring({
    required Function(bool isPowered, double brightness) onStateChanged,
  }) {
    _onStateChanged = onStateChanged;
  }

  void updateState(bool isPowered, double brightness) {
    _currentPower = isPowered;
    _currentBrightness = brightness;
    _onStateChanged?.call(isPowered, brightness);
  }

  /// Queries the current dimmer state directly from mixpad_dimmer CLI at initial boot.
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

  /// Sets brightness level (0.0 to 1.0), rate-limited to 10 updates/sec (100ms) during dragging.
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

    if (elapsed >= 100) {
      _debounceTimer?.cancel();
      _sendBrightness(pct);
    } else {
      // Schedule trailing emission so last dragged value within window is never missed
      if (_debounceTimer == null || !_debounceTimer!.isActive) {
        final remaining = 100 - elapsed;
        _debounceTimer = Timer(Duration(milliseconds: remaining > 0 ? remaining : 20), () {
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
    _debounceTimer?.cancel();
    _onStateChanged = null;
  }
}

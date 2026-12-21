import 'dart:async';
import 'dart:convert';
import 'dart:io';

class UiIpcService {
  static final UiIpcService instance = UiIpcService._();
  UiIpcService._();

  Socket? _socket;
  bool _running = false;
  Timer? _reconnectTimer;
  bool _onScreen = false;

  void start({
    required Function(String cmd, Map<String, dynamic> params) onCommand,
  }) {
    if (_running) return;
    _running = true;
    _connect(onCommand);
  }

  void stop() {
    _running = false;
    _reconnectTimer?.cancel();
    _socket?.destroy();
    _socket = null;
  }

  /// Tells mixpad_uid, now and after every reconnection, that the UI's first frame is on the LCD. The web console does
  /// not capture the screen before that: until then the LCD shows the kernel's boot logo, and capturing it panics the
  /// kernel.
  void markOnScreen() {
    if (_onScreen) return;
    _onScreen = true;
    _sendReady();
  }

  void _sendReady() {
    try {
      _socket?.write(jsonEncode({'cmd': 'ui_ready'}) + '\n');
    } catch (_) {}
  }

  void sendState(int page, bool notifications, bool settings) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'type': 'state',
          'page': page,
          'notifications': notifications,
          'settings': settings,
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendDimmerBrightness(int pct) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'dimmer',
          'brightness': pct,
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendDimmerPower(bool on) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'dimmer',
          'state': on,
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendDisplayBrightness(int pct) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'display_brightness',
          'brightness': pct,
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendReboot() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'reboot',
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  /// The Wi-Fi setup buttons (docs/architecture/wifi_recovery_and_provisioning.md, section 6): the full setup mode,
  /// which takes the screen as 7 button presses do, and a try of the configured network now.
  void sendWifiSetupFull() => _sendWifiCommand('wifi_setup_full');

  void sendWifiTryNow() => _sendWifiCommand('wifi_try_now');

  void _sendWifiCommand(String cmd) {
    try {
      _socket?.write(jsonEncode({'cmd': cmd}) + '\n');
    } catch (_) {}
  }

  void sendWakeDisplay() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'wake_display',
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendSleepDisplay() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'sleep_display',
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendSetLcdDeghoster(bool enabled) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'set_lcd_deghoster',
          'state': enabled,
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  /// Asks to play a camera's stream in the video player. `mixpad_uid` passes it on to `mixpad_webd`, which gets the
  /// stream's address from Home Assistant; if all goes well the video overlay opens by itself.
  void sendCameraStream(String entityId) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'camera_stream',
          'entity_id': entityId,
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  /// Dispatches an interactive Home Assistant service call through mixpad_uid -> mixpad_webd -> openmixpad.
  void sendHaAction(String entityId, String domain, String service, [Map<String, dynamic>? data]) {
    _writeHaAction(entityId, domain, service, data);
  }

  final Map<String, Completer<bool>> _pendingActions = {};

  /// The same call, completing with whether Home Assistant did it: `true` when it answered ok, `false` when it refused,
  /// when it did not answer in time (the integration is not connected), or when the request could not be sent.
  Future<bool> sendHaActionForResult(String entityId, String domain, String service, [Map<String, dynamic>? data]) {
    final reqId = _writeHaAction(entityId, domain, service, data);
    if (reqId == null) return Future.value(false);
    final done = Completer<bool>();
    _pendingActions[reqId] = done;
    return done.future.timeout(const Duration(seconds: 6), onTimeout: () {
      _pendingActions.remove(reqId);
      return false;
    });
  }

  /// `mixpad_uid` forwards the integration's answer to a `ha_action` as `ha_action_result` (`req_id`, `ok`, `error`).
  void handleActionResult(Map<String, dynamic> result) {
    _pendingActions.remove(result['req_id']?.toString() ?? '')?.complete(result['ok'] == true);
  }

  /// Writes the request; its id, or null when there is no connection to send it on.
  String? _writeHaAction(String entityId, String domain, String service, Map<String, dynamic>? data) {
    try {
      final socket = _socket;
      if (socket == null) return null;
      final reqId = 'ha_${DateTime.now().microsecondsSinceEpoch}';
      final payload = jsonEncode({
        'cmd': 'ha_action',
        'req_id': reqId,
        'entity_id': entityId,
        'domain': domain,
        'service': service,
        'data': data ?? const <String, dynamic>{},
      }) + '\n';
      socket.write(payload);
      return reqId;
    } catch (_) {
      return null;
    }
  }

  void sendMediaVolume(int pct) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'media_volume',
          'volume_pct': pct.clamp(0, 100),
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaMute(bool muted) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({
          'cmd': 'media_mute',
          'muted': muted,
        }) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaStop() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_stop'}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaPlay() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_play'}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaPause() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_pause'}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaPlayPause() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_play_pause'}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaPrevious() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_previous'}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaNext() {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_next'}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaShuffle(bool shuffle) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_shuffle', 'shuffle': shuffle}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendMediaRepeat(String repeat) {
    try {
      if (_socket != null) {
        final payload = jsonEncode({'cmd': 'media_repeat', 'repeat': repeat}) + '\n';
        _socket!.write(payload);
      }
    } catch (_) {}
  }

  void sendNotifyMinimize(String id) {
    try {
      _socket?.write(jsonEncode({'cmd': 'notify_minimize', 'id': id}) + '\n');
    } catch (_) {}
  }

  void sendNotifyOpen(String id) {
    try {
      _socket?.write(jsonEncode({'cmd': 'notify_open', 'id': id}) + '\n');
    } catch (_) {}
  }

  void sendNotifyAction(String id, String actionId) {
    try {
      _socket?.write(jsonEncode({'cmd': 'notify_action', 'id': id, 'action': actionId}) + '\n');
    } catch (_) {}
  }

  void sendNotifyDismiss(String id) {
    try {
      _socket?.write(jsonEncode({'cmd': 'notify_dismiss', 'id': id}) + '\n');
    } catch (_) {}
  }

  void sendNotifyClearAll() {
    try {
      _socket?.write(jsonEncode({'cmd': 'notify_clear_all'}) + '\n');
    } catch (_) {}
  }

  void _connect(Function(String cmd, Map<String, dynamic> params) onCommand) async {
    if (!_running) return;

    try {
      Socket socket;
      // Try Unix domain socket first, fallback to loopback TCP :9090
      try {
        socket = await Socket.connect(
          InternetAddress('/tmp/mixpad_ui.sock', type: InternetAddressType.unix),
          0,
          timeout: const Duration(seconds: 2),
        );
      } catch (_) {
        socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          9090,
          timeout: const Duration(seconds: 2),
        );
      }

      _socket = socket;
      if (_onScreen) _sendReady();

      socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) return;
        try {
          final data = jsonDecode(trimmed) as Map<String, dynamic>;
          final cmd = data['cmd']?.toString() ?? data['target']?.toString() ?? '';
          onCommand(cmd, data);
        } catch (_) {}
      }, onDone: () {
        _socket = null;
        _scheduleReconnect(onCommand);
      }, onError: (_) {
        _socket = null;
        _scheduleReconnect(onCommand);
      });
    } catch (_) {
      _scheduleReconnect(onCommand);
    }
  }

  void _scheduleReconnect(Function(String cmd, Map<String, dynamic> params) onCommand) {
    if (!_running) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 2), () {
      _connect(onCommand);
    });
  }
}

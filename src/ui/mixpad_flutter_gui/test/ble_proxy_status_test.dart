import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/ble_proxy_status.dart';

/// The Quick Settings sheet's "BLE proxy:" line, from the ble_proxy_status message
/// (docs/architecture/ha_bluetooth_proxy_design.md, section 8.3).
void main() {
  BleProxyStatus s(String state,
          {int ha = 0,
          int conns = 0,
          bool scanFailed = false,
          String reason = '',
          bool reduced = false,
          bool paused = false}) =>
      BleProxyStatus.fromMessage({
        'state': state,
        'ha_clients': ha,
        'connections': conns,
        'scan_failed': scanFailed,
        'radio_pressure_reason': reason,
        'scan_reduced': reduced,
        'scan_paused': paused,
      });

  test('each state in words', () {
    expect(s('off').text, 'Off');
    expect(s('waiting_wifi').text, 'Waiting for Wi-Fi');
    expect(s('improv').text, 'Paused: Wi-Fi setup');
    expect(s('bluetoothd').text, 'Paused: Bluetooth in use');
    expect(s('starting').text, 'Starting');
    expect(s('stopping').text, 'Stopping');
    expect(s('restarting').text, 'Failed');
    expect(s('running').text, 'Waiting for Home Assistant');
    expect(s('running', ha: 1).text, 'Scanning');
    expect(s('running', ha: 1, conns: 2).text, 'Scanning · 2 connected');
    expect(s('running', ha: 1, reduced: true, reason: 'camera video').text, 'Reduced: camera video');
    expect(s('running', ha: 1, conns: 1, reduced: true, reason: 'camera video').text,
        'Reduced: camera video · 1 connected');
    expect(s('running', ha: 1, paused: true, reason: 'camera video').text, 'Paused: camera video');
    expect(s('running', ha: 1, scanFailed: true).text, 'Failed');
  });

  test('colours as the HA line: blue serving, red failed, grey off, orange in between', () {
    expect(s('running', ha: 1).color, const Color(0xFF18BCF2));
    expect(s('restarting').color, const Color(0xFFEF4444));
    expect(s('off').color, Colors.white38);
    expect(s('running').color, const Color(0xFFFF9500));
    expect(s('improv').color, const Color(0xFFFF9500));
  });

  test('nothing heard is unknown, and a message is known', () {
    expect(BleProxyStatus.unknown.known, isFalse);
    expect(s('off').known, isTrue);
    expect(s('running', ha: 1), s('running', ha: 1));
    expect(s('running', ha: 1) == s('running', ha: 1, conns: 1), isFalse);
  });
}

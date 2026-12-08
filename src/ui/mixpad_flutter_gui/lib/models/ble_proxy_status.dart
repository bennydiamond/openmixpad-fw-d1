import 'package:flutter/material.dart';

import '../l10n/strings.dart';

/// The Home Assistant Bluetooth proxy, as `mixpad_uid` sends it from `mixpad_btd` (the `ble_proxy_status` message,
/// docs/architecture/ha_bluetooth_proxy_design.md, section 8.3): the Quick Settings sheet's "BLE proxy:" line.
class BleProxyStatus {
  const BleProxyStatus({
    this.known = false,
    this.state = 'off',
    this.haClients = 0,
    this.connections = 0,
    this.scanFailed = false,
    this.radioPressure = 'normal',
    this.radioPressureReason = '',
    this.scanReduced = false,
    this.scanPaused = false,
  });

  /// Nothing heard (no mixpad_btd, or firmware without the proxy): the sheet shows no line.
  static const unknown = BleProxyStatus();

  factory BleProxyStatus.fromMessage(Map<String, dynamic> m) => BleProxyStatus(
        known: true,
        state: m['state']?.toString() ?? 'off',
        haClients: (m['ha_clients'] as num?)?.toInt() ?? 0,
        connections: (m['connections'] as num?)?.toInt() ?? 0,
        scanFailed: m['scan_failed'] == true,
        radioPressure: m['radio_pressure']?.toString() ?? 'normal',
        radioPressureReason: m['radio_pressure_reason']?.toString() ?? '',
        scanReduced: m['scan_reduced'] == true,
        scanPaused: m['scan_paused'] == true,
      );

  final bool known;

  /// off, waiting_wifi, improv, bluetoothd, starting, running, stopping or restarting.
  final String state;
  final int haClients;
  final int connections;
  final bool scanFailed;
  final String radioPressure;
  final String radioPressureReason;
  final bool scanReduced;
  final bool scanPaused;

  bool get _failed => state == 'restarting' || (state == 'running' && scanFailed);
  bool get _serving => state == 'running' && !scanFailed && haClients > 0;

  String get text {
    if (_failed) return t('main.ble_failed');
    switch (state) {
      case 'off':
        return t('main.ble_off');
      case 'waiting_wifi':
        return t('main.ble_waiting_wifi');
      case 'improv':
        return t('main.ble_paused_setup');
      case 'bluetoothd':
        return t('main.ble_paused_bluetooth');
      case 'starting':
        return t('main.ble_starting');
      case 'stopping':
        return t('main.ble_stopping');
      case 'running':
        if (haClients == 0) return t('main.ble_waiting_ha');
        if (scanPaused && radioPressureReason.isNotEmpty) {
          return t('main.ble_paused_coex', {'reason': radioPressureReason});
        }
        if (scanReduced && radioPressureReason.isNotEmpty) {
          return connections > 0
              ? t('main.ble_reduced_connected', {'reason': radioPressureReason, 'count': connections})
              : t('main.ble_reduced', {'reason': radioPressureReason});
        }
        return connections > 0 ? t('main.ble_scanning_connected', {'count': connections}) : t('main.ble_scanning');
    }
    return state;
  }

  /// As the HA line: blue when serving Home Assistant, red when failed, grey when off, orange in between.
  Color get color {
    if (_failed) return const Color(0xFFEF4444);
    if (_serving) return const Color(0xFF18BCF2);
    if (state == 'off') return Colors.white38;
    return const Color(0xFFFF9500);
  }

  @override
  bool operator ==(Object other) =>
      other is BleProxyStatus &&
      other.known == known &&
      other.state == state &&
      other.haClients == haClients &&
      other.connections == connections &&
      other.scanFailed == scanFailed &&
      other.radioPressure == radioPressure &&
      other.radioPressureReason == radioPressureReason &&
      other.scanReduced == scanReduced &&
      other.scanPaused == scanPaused;

  @override
  int get hashCode => Object.hash(
      known, state, haClients, connections, scanFailed, radioPressure, radioPressureReason, scanReduced, scanPaused);
}

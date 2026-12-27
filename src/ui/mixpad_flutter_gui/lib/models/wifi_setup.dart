/// What `wifi_failover.sh` is doing about the Wi-Fi, as `mixpad_uid` sends it (the `wifi_setup` message,
/// docs/architecture/wifi_recovery_and_provisioning.md, section 6).
class WifiSetup {
  const WifiSetup({
    this.known = false,
    this.mode = 'sta',
    this.page = false,
    this.configured = true,
    this.network = '',
    this.apSsid = 'MixPad-D1-Recovery',
    this.improvName = 'MixPad-D1-Improv',
    this.apIp = '10.201.126.1',
    this.nextProbe = -1,
    this.hotspotIn = -1,
    this.client = false,
  });

  /// Nothing heard yet (or a supervisor that sends no state): the UI shows nothing about the Wi-Fi.
  static const unknown = WifiSetup();

  factory WifiSetup.fromMessage(Map<String, dynamic> m) {
    int secs(Object? v) => v is num && v >= 0 ? v.toInt() : -1;
    return WifiSetup(
      known: true,
      mode: m['mode']?.toString() ?? 'sta',
      page: m['page'] == true,
      configured: m['configured'] != false,
      network: m['network']?.toString() ?? '',
      apSsid: m['ap_ssid']?.toString() ?? 'MixPad-D1-Recovery',
      improvName: m['improv_name']?.toString() ?? 'MixPad-D1-Improv',
      apIp: m['ap_ip']?.toString() ?? '10.201.126.1',
      nextProbe: secs(m['next_probe']),
      hotspotIn: secs(m['hotspot_in']),
      client: m['client'] == true,
    );
  }

  /// The same state in another mode (the screen shows a try of the network the moment it is asked for).
  WifiSetup withMode(String newMode) => WifiSetup(
        known: known,
        mode: newMode,
        page: page,
        configured: configured,
        network: network,
        apSsid: apSsid,
        improvName: improvName,
        apIp: apIp,
        nextProbe: -1,
        hotspotIn: -1,
        client: client,
      );

  /// sta, lost, silent_ap, probe or full_ap.
  final String mode;

  /// The Wi-Fi page is due (it joins the page ring, to the left of page 0).
  final bool page;

  /// A network is configured; false on a new or reset device.
  final bool configured;
  final String network;
  final String apSsid;

  /// The name BLE Improv advertises: a person matches it exactly in their phone's scan.
  final String improvName;
  final String apIp;

  /// Seconds until the next try of the network (silent_ap), or until the hotspot opens (lost); -1 when none.
  final int nextProbe;
  final int hotspotIn;

  /// A device is connected to the hotspot, so the next try of the network waits for it to leave.
  final bool client;
  final bool known;

  /// A new or reset device: a small icon on page 0 says where to start.
  bool get showSetupIcon => known && !configured && mode != 'sta';

  /// The hotspot is up and the touch UI is kept.
  bool get hotspotOpen => mode == 'silent_ap' || mode == 'full_ap';

  @override
  bool operator ==(Object other) =>
      other is WifiSetup &&
      other.known == known &&
      other.mode == mode &&
      other.page == page &&
      other.configured == configured &&
      other.network == network &&
      other.apSsid == apSsid &&
      other.improvName == improvName &&
      other.apIp == apIp &&
      other.nextProbe == nextProbe &&
      other.hotspotIn == hotspotIn &&
      other.client == client;

  @override
  int get hashCode => Object.hash(known, mode, page, configured, network, apSsid, improvName, apIp, nextProbe, hotspotIn, client);
}

/// m:ss, for the countdowns.
String wifiCountdown(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// Where the Wi-Fi page sits among the pages of the ring. Page 0 is the main page and pages 1..N those of the layout; the Wi-Fi
/// page, when due, comes after them, so that it is the page just to the left of page 0 in the endless ring. Adding or removing
/// it never changes which page is on screen.
class WifiPageRing {
  const WifiPageRing({required this.layoutPages, required this.wifiPage});

  final int layoutPages;
  final bool wifiPage;

  int get total => 1 + layoutPages + (wifiPage ? 1 : 0);

  /// The logical index of the Wi-Fi page (meaningful when [wifiPage]).
  int get wifiIndex => 1 + layoutPages;

  bool isWifi(int logical) => wifiPage && logical == wifiIndex;

  /// The page to be on screen after the ring changes from [before] to this one: the same page, except that the Wi-Fi page
  /// leaves for page 0 when it goes away while it is showing.
  int keep(int current, WifiPageRing before) {
    if (before.isWifi(current) && !wifiPage) return 0;
    return current.clamp(0, total - 1);
  }
}

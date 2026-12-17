import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/wifi_setup.dart';
import 'marquee_text.dart';

/// The Wi-Fi setup of the LCD (docs/architecture/wifi_recovery_and_provisioning.md, section 6): the page to the left of page 0,
/// the small icon on page 0 of a device with no Wi-Fi, and the row of the notification drawer. They only show what
/// `wifi_failover.sh` reports and pass the two buttons back; the state lives in `main.dart`.

/// The BLE Improv name the hotspot advertises (`mixpad_ble_improv`).
const String kImprovName = 'MixPad-D1-Improv';

typedef WifiClock = DateTime Function();

const Color _amber = Color(0xFFFF9500);
const Color _green = Color(0xFF22C55E);

/// Rebuilds its child every second, for the countdowns.
class _EverySecond extends StatefulWidget {
  const _EverySecond({required this.builder});
  final WidgetBuilder builder;

  @override
  State<_EverySecond> createState() => _EverySecondState();
}

class _EverySecondState extends State<_EverySecond> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// Seconds left of a countdown the supervisor reported [base] seconds for, [receivedAt] ago; -1 when there is none.
int wifiSecondsLeft(int base, DateTime receivedAt, DateTime now) {
  if (base < 0) return -1;
  final left = base - now.difference(receivedAt).inSeconds;
  return left < 0 ? 0 : left;
}

IconData _iconFor(WifiSetup s) {
  if (s.hotspotOpen) return Icons.wifi_tethering;
  return Icons.wifi_off;
}

Color _colorFor(WifiSetup s) {
  if (s.mode == 'probe') return Colors.white70;
  if (s.hotspotOpen) return _green;
  return _amber;
}

String _titleFor(WifiSetup s) {
  if (s.mode == 'probe') return t('wifi.trying', {'network': s.network});
  if (s.hotspotOpen) return t('wifi.hotspot_open');
  return s.network.isNotEmpty ? t('wifi.not_connected', {'network': s.network}) : t('wifi.drawer_lost');
}

Widget _button(String label, VoidCallback onTap, {required Key key, bool primary = false, bool danger = false}) {
  final Color bg = danger
      ? const Color(0xFFDC2626)
      : primary
          ? _amber
          : Colors.white12;
  return GestureDetector(
    key: key,
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: primary ? Colors.black : Colors.white,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// The question before the full setup mode, which takes the screen: what will happen, then Cancel or go. The note and the
/// buttons are apart so that the page can scroll the note and keep the buttons in reach.
class _ConfirmNote extends StatelessWidget {
  const _ConfirmNote();

  @override
  Widget build(BuildContext context) {
    return Text(
      t('wifi.confirm_note'),
      textAlign: TextAlign.center,
      style: const TextStyle(color: Colors.white70, fontSize: 10.5),
    );
  }
}

class _ConfirmButtons extends StatelessWidget {
  const _ConfirmButtons({required this.onCancel, required this.onGo});
  final VoidCallback onCancel;
  final VoidCallback onGo;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: _button(t('main.cancel'), onCancel, key: const Key('wifi_confirm_cancel'))),
        const SizedBox(width: 8),
        Expanded(child: _button(t('wifi.confirm_go'), onGo, key: const Key('wifi_confirm_go'), danger: true)),
      ],
    );
  }
}

class _ConfirmFull extends StatelessWidget {
  const _ConfirmFull({required this.onCancel, required this.onGo});
  final VoidCallback onCancel;
  final VoidCallback onGo;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _ConfirmNote(),
        const SizedBox(height: 6),
        _ConfirmButtons(onCancel: onCancel, onGo: onGo),
      ],
    );
  }
}

/// The Wi-Fi page: what is happening, how to set the device up, and the buttons. 170 x 320, like every page.
class WifiSetupPage extends StatefulWidget {
  const WifiSetupPage({
    super.key,
    required this.setup,
    required this.receivedAt,
    required this.onSetUpFull,
    required this.onTryNow,
    this.now = DateTime.now,
  });

  final WifiSetup setup;
  final DateTime receivedAt;
  final VoidCallback onSetUpFull;
  final VoidCallback onTryNow;
  final WifiClock now;

  @override
  State<WifiSetupPage> createState() => _WifiSetupPageState();
}

class _WifiSetupPageState extends State<WifiSetupPage> {
  bool _confirming = false;

  Widget _line(String text, {Color color = Colors.white70, double size = 11.5, FontWeight weight = FontWeight.w500}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: color, fontSize: size, fontWeight: weight)),
    );
  }

  List<Widget> _body(WifiSetup s) {
    int left(int base) => wifiSecondsLeft(base, widget.receivedAt, widget.now());
    final lines = <Widget>[];
    if (s.mode == 'lost') {
      final opens = left(s.hotspotIn);
      if (opens >= 0) lines.add(_line(t('wifi.hotspot_in', {'time': wifiCountdown(opens)})));
    } else if (s.hotspotOpen) {
      if (!s.configured) lines.add(_line(t('wifi.new_device'), color: Colors.white, weight: FontWeight.w600));
      lines.add(_line(t('wifi.join_network', {'ssid': s.apSsid}), color: Colors.white));
      lines.add(_line(t('wifi.open_address', {'ip': s.apIp}), color: Colors.white));
      lines.add(_line(t('wifi.or_bluetooth', {'name': kImprovName})));
      final next = left(s.nextProbe);
      if (s.configured && s.client) {
        lines.add(const SizedBox(height: 6));
        lines.add(_line(t('wifi.try_paused'), size: 11));
      } else if (s.configured && next >= 0) {
        lines.add(const SizedBox(height: 6));
        lines.add(_line(t('wifi.next_try', {'network': s.network, 'time': wifiCountdown(next)}), size: 11));
      }
    }
    return lines;
  }

  Widget _buttons(WifiSetup s) {
    if (s.mode == 'probe' || s.mode == 'full_ap') return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (s.mode == 'silent_ap' && s.configured) ...[
          _button(t('wifi.try_now'), widget.onTryNow, key: const Key('wifi_try_now'), primary: true),
          const SizedBox(height: 6),
        ],
        if (s.mode != 'silent_ap')
          _button(t('wifi.set_up_now'), () => setState(() => _confirming = true), key: const Key('wifi_set_up_now')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.setup;
    return Container(
      key: const Key('wifi_setup_page'),
      width: 170,
      height: 320,
      color: Colors.black,
      // The top 18 px belong to the notification swipe.
      padding: const EdgeInsets.fromLTRB(12, 26, 12, 12),
      child: Column(
        children: [
          Icon(_iconFor(s), color: _colorFor(s), size: 34),
          const SizedBox(height: 8),
          Text(
            _titleFor(s),
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
          ),
          if (s.mode == 'probe') ...[
            const SizedBox(height: 10),
            const SizedBox(
              key: Key('wifi_trying_progress'),
              width: 90,
              child: LinearProgressIndicator(minHeight: 3, color: Colors.white70, backgroundColor: Colors.white12),
            ),
          ],
          const SizedBox(height: 10),
          Expanded(
            // The question before the full mode takes the whole body, and scrolls if a language needs the room.
            child: _confirming
                ? const Center(child: SingleChildScrollView(child: _ConfirmNote()))
                : SingleChildScrollView(
                    child: _EverySecond(builder: (_) => Column(children: _body(s))),
                  ),
          ),
          const SizedBox(height: 8),
          if (_confirming)
            _ConfirmButtons(
              onCancel: () => setState(() => _confirming = false),
              onGo: () {
                setState(() => _confirming = false);
                widget.onSetUpFull();
              },
            )
          else
            _buttons(s),
        ],
      ),
    );
  }
}

/// The small icon on page 0 of a device with no Wi-Fi: it overlays a corner, moving nothing, and opens the Wi-Fi page.
class WifiSetupBadge extends StatelessWidget {
  const WifiSetupBadge({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('wifi_setup_badge'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 26,
        height: 26,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xCC000000),
          shape: BoxShape.circle,
          border: Border.all(color: _amber.withValues(alpha: 0.7), width: 1),
        ),
        child: const Icon(Icons.wifi_off, color: _amber, size: 15),
      ),
    );
  }
}

/// The Wi-Fi row of the notification drawer, shown while the Wi-Fi page exists: the state, and the buttons.
class WifiSetupShadeRow extends StatefulWidget {
  const WifiSetupShadeRow({
    super.key,
    required this.setup,
    required this.receivedAt,
    required this.onSetUpFull,
    required this.onTryNow,
    required this.onOpenPage,
    this.now = DateTime.now,
  });

  final WifiSetup setup;
  final DateTime receivedAt;
  final VoidCallback onSetUpFull;
  final VoidCallback onTryNow;

  /// Tapping the state goes to the Wi-Fi page.
  final VoidCallback onOpenPage;
  final WifiClock now;

  @override
  State<WifiSetupShadeRow> createState() => _WifiSetupShadeRowState();
}

class _WifiSetupShadeRowState extends State<WifiSetupShadeRow> {
  bool _confirming = false;

  String _title(WifiSetup s) {
    if (s.mode == 'probe') return s.network.isNotEmpty ? t('wifi.trying', {'network': s.network}) : t('wifi.drawer_trying');
    if (s.hotspotOpen) return t('wifi.hotspot_open');
    return t('wifi.drawer_lost');
  }

  String _subtitle(WifiSetup s) {
    int left(int base) => wifiSecondsLeft(base, widget.receivedAt, widget.now());
    if (s.mode == 'lost') {
      final opens = left(s.hotspotIn);
      return opens >= 0 ? t('wifi.hotspot_in', {'time': wifiCountdown(opens)}) : '';
    }
    if (s.hotspotOpen) {
      if (!s.configured) return t('wifi.new_device');
      if (s.client) return t('wifi.try_paused');
      final next = left(s.nextProbe);
      return next >= 0 ? t('wifi.next_try', {'network': s.network, 'time': wifiCountdown(next)}) : '';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.setup;
    final Color accent = _colorFor(s);
    return Container(
      key: const Key('notif_wifi_setup_row'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF1F1F24),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.45), width: 1),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            key: const Key('notif_wifi_setup_open'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onOpenPage,
            child: Row(
              children: [
                Icon(_iconFor(s), color: accent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: _EverySecond(
                    builder: (_) {
                      final sub = _subtitle(s);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          MarqueeText(
                            text: _title(s),
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                          if (sub.isNotEmpty)
                            MarqueeText(
                              text: sub,
                              style: const TextStyle(color: Colors.white60, fontSize: 10.5),
                            ),
                          if (s.mode == 'probe')
                            const Padding(
                              padding: EdgeInsets.only(top: 4),
                              child: LinearProgressIndicator(
                                key: Key('notif_wifi_trying_progress'),
                                minHeight: 2,
                                color: Colors.white70,
                                backgroundColor: Colors.white12,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          if (_confirming) ...[
            const SizedBox(height: 8),
            _ConfirmFull(
              onCancel: () => setState(() => _confirming = false),
              onGo: () {
                setState(() => _confirming = false);
                widget.onSetUpFull();
              },
            ),
          ] else if (s.mode != 'probe' && s.mode != 'full_ap') ...[
            const SizedBox(height: 8),
            if (s.mode == 'silent_ap' && s.configured) ...[
              _button(t('wifi.try_now'), widget.onTryNow, key: const Key('notif_wifi_try_now'), primary: true),
              const SizedBox(height: 6),
            ],
            if (s.mode != 'silent_ap')
              _button(t('wifi.set_up'), () => setState(() => _confirming = true), key: const Key('notif_wifi_set_up')),
          ],
        ],
      ),
    );
  }
}

/// Full-screen pulsating star overlay shown during BLE Improv `Identify` (5 s).
class BleImprovIdentifyOverlay extends StatefulWidget {
  final VoidCallback? onDismiss;

  const BleImprovIdentifyOverlay({super.key, this.onDismiss});

  @override
  State<BleImprovIdentifyOverlay> createState() => _BleImprovIdentifyOverlayState();
}

class _BleImprovIdentifyOverlayState extends State<BleImprovIdentifyOverlay> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('ble_improv_identify_overlay'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onDismiss,
      child: Container(
        color: const Color(0xE00B0E14),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _pulse,
                builder: (context, child) {
                  final scale = 0.88 + 0.24 * Curves.easeInOut.transform(_pulse.value);
                  return Transform.scale(
                    scale: scale,
                    child: child,
                  );
                },
                child: Container(
                  width: 112,
                  height: 112,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _amber.withValues(alpha: 0.16),
                    border: Border.all(color: _amber.withValues(alpha: 0.75), width: 2),
                  ),
                  child: const Icon(
                    Icons.star_rounded,
                    color: _amber,
                    size: 72,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                t('wifi.identifying'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                kImprovName,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

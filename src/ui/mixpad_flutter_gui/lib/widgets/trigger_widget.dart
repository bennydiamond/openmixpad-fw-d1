import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'marquee_text.dart';
import 'minute_ticker.dart';
import 'svg_icon.dart';
import 'timestamp_format.dart';
import '../l10n/strings.dart';

const Color _kTrigger = Color(0xFF38BDF8);
const Color _kFailed = Color(0xFFFB7185);

String _norm(String state) => state.trim().toLowerCase();

/// `button`, `input_button`, `scene` or `script`: the entities that do something once when told to.
String triggerDomain(String entityId) {
  final idx = entityId.indexOf('.');
  return idx > 0 ? entityId.substring(0, idx).toLowerCase() : '';
}

/// A script is `on` while it runs.
bool triggerIsRunning(HaEntityState e) => triggerDomain(e.entityId) == 'script' && _norm(e.state) == 'on';

/// A button that restarts something (a router, a server) does not fire on a tap that brushes past it: the tap opens the
/// popup instead, and the button there does it.
bool triggerNeedsPopup(HaEntityState e) => triggerDomain(e.entityId) == 'button' && _norm(e.deviceClass) == 'restart';

/// The word on the popup's button: Press for a button, Activate for a scene, Run for a script.
String triggerActionLabel(String entityId) {
  switch (triggerDomain(entityId)) {
    case 'scene':
      return t('trigger.activate');
    case 'script':
      return t('trigger.run');
    default:
      return t('trigger.press');
  }
}

/// When the entity last did its thing: a button's or a scene's state is that moment, a script keeps it in
/// `last_triggered`. Null when it never did (`unknown`, or no value).
DateTime? triggerLastActivity(HaEntityState e) {
  if (triggerDomain(e.entityId) == 'script') {
    return parseStateTimestamp((e.attributes['last_triggered'] ?? '').toString());
  }
  return parseStateTimestamp(e.state);
}

typedef TriggerActionSender = Future<bool> Function(String entityId, String domain, String service, Map<String, dynamic> data);

/// What a controllable trigger can be told to do. Each action completes with whether Home Assistant did it.
class TriggerControls {
  final Future<bool> Function()? onActivate;
  final Future<bool> Function()? onStop;
  final TriggerControls Function(HaEntityState ent)? forEntity;

  const TriggerControls({this.onActivate, this.onStop, this.forEntity});

  bool get hasAny => onActivate != null || onStop != null;

  factory TriggerControls.forHaEntity(HaEntityState ent, {TriggerActionSender? sendAction}) {
    final dispatch = sendAction ?? (id, domain, service, data) => UiIpcService.instance.sendHaActionForResult(id, domain, service, data);
    final domain = triggerDomain(ent.entityId);
    final caps = ent.capabilities;
    // A script is started with turn_on, which returns at once, and never with variables.
    final service = (domain == 'scene' || domain == 'script') ? 'turn_on' : 'press';
    return TriggerControls(
      forEntity: (next) => TriggerControls.forHaEntity(next, sendAction: sendAction),
      onActivate: (caps.contains('press') || caps.contains('activate'))
          ? () => dispatch(ent.entityId, domain, service, const {})
          : null,
      onStop: (domain == 'script' && caps.contains('stop')) ? () => dispatch(ent.entityId, domain, 'turn_off', const {}) : null,
    );
  }
}

enum _Flash { none, sent, failed }

/// A button, input button, scene or script that can be run from the screen: [child] is the read-only card of the same
/// entity, so what it shows and how it is laid out are the same. A tap does the thing, a long press opens
/// [TriggerDetailsPopup].
class TriggerCard extends StatefulWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final TriggerControls? controls;
  final Widget child;

  /// A second tap sooner than this after the first is ignored, so a bouncing finger does not run it twice.
  final Duration debounce;
  final DateTime Function() clock;

  const TriggerCard({
    super.key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    required this.child,
    this.entityListenable,
    this.controls,
    this.debounce = const Duration(milliseconds: 500),
    this.clock = DateTime.now,
  });

  @override
  State<TriggerCard> createState() => _TriggerCardState();
}

class _TriggerCardState extends State<TriggerCard> {
  _Flash _flash = _Flash.none;
  Timer? _flashTimer;
  DateTime? _lastTap;

  @override
  void dispose() {
    _flashTimer?.cancel();
    super.dispose();
  }

  void _showFlash(_Flash flash, Duration hold) {
    _flashTimer?.cancel();
    setState(() => _flash = flash);
    _flashTimer = Timer(hold, () {
      if (mounted) setState(() => _flash = _Flash.none);
    });
  }

  /// One short flash of the card's outline when the request is sent (no animation running), and a rose one if Home
  /// Assistant did not do it. The card itself only changes when Home Assistant says the entity changed.
  void _fire(Future<bool> Function()? action) {
    if (action == null) return;
    _showFlash(_Flash.sent, const Duration(milliseconds: 350));
    unawaited(action().then((ok) {
      if (!ok && mounted) _showFlash(_Flash.failed, const Duration(milliseconds: 1000));
    }));
  }

  void _onTap() {
    final ent = widget.entity;
    final ctrl = widget.controls;
    if (ent == null || ctrl == null) return;
    // `unknown` is fine (a button never pressed, a scene never activated); only an entity Home Assistant cannot reach is not.
    if (_norm(ent.state) == 'unavailable') return;
    final now = widget.clock();
    final last = _lastTap;
    if (last != null && now.difference(last) < widget.debounce) return;
    _lastTap = now;
    if (triggerNeedsPopup(ent)) {
      _openPopup();
      return;
    }
    _fire(ctrl.onActivate);
  }

  void _openPopup() {
    final ent = widget.entity;
    final ctrl = widget.controls;
    if (ent == null || ctrl == null) return;
    final String title = widget.slot.title.trim().isNotEmpty
        ? widget.slot.title.trim()
        : (ent.name.trim().isNotEmpty ? ent.name.trim() : ent.entityId);
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: t('main.close'),
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, __, ___) => TriggerDetailsPopup(
        title: title,
        entity: ent,
        accentColor: widget.accentColor,
        hasCustomAccent: widget.hasCustomAccent,
        controls: ctrl,
        entityListenable: widget.entityListenable,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ent = widget.entity;
    final ctrl = widget.controls;
    final bool interactive = !widget.isUnlisted && ent != null && ctrl != null && ctrl.hasAny;
    if (!interactive) return widget.child;

    final bool small = widget.slot.size == WidgetSize.small;
    final Color flashColor = _flash == _Flash.failed
        ? _kFailed
        : (widget.hasCustomAccent ? widget.accentColor : Colors.white);
    return GestureDetector(
      key: const Key('trigger_card_gesture'),
      behavior: HitTestBehavior.opaque,
      onTap: _onTap,
      onLongPress: _openPopup,
      // The card keeps the constraints its tile gives it, as when it is not a control.
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned(
            top: small ? 6 : 8,
            right: 8,
            child: IgnorePointer(
              child: Icon(Icons.tune, key: const Key('trigger_card_more_icon'), color: Colors.white54, size: small ? 13 : 16),
            ),
          ),
          if (_flash != _Flash.none)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  key: Key(_flash == _Flash.failed ? 'trigger_flash_failed' : 'trigger_flash_sent'),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14.0),
                    border: Border.all(color: flashColor, width: 3),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The popup of a trigger: what it is, when it last did its thing, and the button that does it (and, for a running
/// script, the one that stops it).
class TriggerDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final TriggerControls controls;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const TriggerDetailsPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<TriggerDetailsPopup> createState() => _TriggerDetailsPopupState();
}

class _TriggerDetailsPopupState extends State<TriggerDetailsPopup> {
  Timer? _inactivityTimer;
  Timer? _failedTimer;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    _failedTimer?.cancel();
    super.dispose();
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  void _run(Future<bool> Function()? action) {
    if (action == null) return;
    _resetInactivityTimer();
    unawaited(action().then((ok) {
      if (ok || !mounted) return;
      _failedTimer?.cancel();
      setState(() => _failed = true);
      _failedTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _failed = false);
      });
    }));
  }

  Widget _button({
    required Key key,
    required String label,
    required IconData icon,
    required Color color,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.75), width: 1.2),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final bool lostRemoteControl = widget.controls.forEntity != null && !ent.controllable;
    if (lostRemoteControl) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
    final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
    final bool isAvailable = _norm(ent.state) != 'unavailable';
    final bool running = triggerIsRunning(ent);
    final Color color = widget.hasCustomAccent ? widget.accentColor : _kTrigger;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('trigger_details_popup'),
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) < -250) Navigator.of(context).maybePop();
        },
        child: Material(
          color: Colors.black.withValues(alpha: 0.86),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('trigger_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : ent.entityId,
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      GestureDetector(
                        key: const Key('trigger_popup_close'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(context).maybePop(),
                        child: const Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(Icons.close, color: Colors.white70, size: 18),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      LightIcon(
                        iconSvgPath: ent.iconSvg,
                        color: running ? color : Colors.white70,
                        size: 56,
                        fallbackIcon: running ? Icons.play_circle_outline : Icons.touch_app_outlined,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        t('trigger.last_activity'),
                        style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      if (running)
                        MarqueeText(
                          key: const Key('trigger_popup_running'),
                          text: t('script.running'),
                          textAlign: TextAlign.center,
                          maxShrinkFactor: 0.8,
                          style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                        )
                      else
                        MinuteTicker(
                          builder: (_) {
                            final at = triggerLastActivity(ent);
                            return Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Text(
                                at == null ? t('sensor.never') : momentOneLine(relativeTimeParts(at, DateTime.now())),
                                key: const Key('trigger_popup_last_activity'),
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
                              ),
                            );
                          },
                        ),
                      SizedBox(
                        height: 22,
                        child: _failed
                            ? Center(
                                child: Text(
                                  t('trigger.failed'),
                                  key: const Key('trigger_popup_failed'),
                                  style: const TextStyle(color: _kFailed, fontSize: 12, fontWeight: FontWeight.w700),
                                ),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (ctrl.onActivate != null)
                        _button(
                          key: const Key('trigger_popup_action_btn'),
                          label: triggerActionLabel(ent.entityId),
                          icon: Icons.play_arrow_rounded,
                          color: color,
                          enabled: isAvailable,
                          onTap: () => _run(ctrl.onActivate),
                        ),
                      if (running && ctrl.onStop != null) ...[
                        const SizedBox(height: 8),
                        _button(
                          key: const Key('trigger_popup_stop_btn'),
                          label: t('trigger.stop'),
                          icon: Icons.stop_rounded,
                          color: _kFailed,
                          enabled: isAvailable,
                          onTap: () => _run(ctrl.onStop),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.entityListenable;
    if (listenable == null) return _buildWithEntity(widget.entity);
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (_, entities, __) => _buildWithEntity(entities[widget.entity.entityId] ?? widget.entity),
    );
  }
}

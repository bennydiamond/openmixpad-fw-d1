import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'card_backdrop.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

const Color _kSwitchOn = Color(0xFFFF9500);
const Color _kSwitchOff = Color(0xFF94A3B8);

String _norm(String state) => state.trim().toLowerCase();

String _domainOf(String entityId) {
  final idx = entityId.indexOf('.');
  return idx > 0 ? entityId.substring(0, idx).toLowerCase() : '';
}

/// Human-readable status label for `switch`, `input_boolean`, and `automation`.
String switchStatusLabel(String entityId, String state, [Map<String, String> labels = const {}]) {
  final s = _norm(state);
  final domain = _domainOf(entityId);
  if (s == 'unavailable') return t('state.offline');
  if (s == 'unknown' || s.isEmpty) return t('state.no_value');
  if (domain == 'automation') {
    if (s == 'on') return t('automation.enabled');
    if (s == 'off') return t('automation.disabled');
  }
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final prefix = domain.isNotEmpty ? '$domain.' : 'switch.';
  final english = haEnglishWord(prefix, '', 'state', s);
  if (english != null) return english;
  if (s == 'on') return t('state.on');
  if (s == 'off') return t('state.off');
  return state.trim();
}

/// Default status color for `switch`, `input_boolean`, and `automation`.
Color switchStatusColor(String state) {
  switch (_norm(state)) {
    case 'on':
      return _kSwitchOn;
    case 'off':
    default:
      return _kSwitchOff;
  }
}

/// Fallback Material icon when Home Assistant's `icon_svg` is not available.
IconData switchFallbackIcon(String entityId, String state, String deviceClass) {
  final isOn = _norm(state) == 'on';
  final domain = _domainOf(entityId);
  if (domain == 'automation') {
    return isOn ? Icons.smart_toy : Icons.smart_toy_outlined;
  }
  if (domain == 'switch' && _norm(deviceClass) == 'outlet') {
    return isOn ? Icons.power : Icons.power_off;
  }
  return isOn ? Icons.toggle_on : Icons.toggle_off;
}

/// Relative timestamp string for `automation.last_triggered` (e.g. `5 min ago`).
String formatLastTriggered(dynamic raw) {
  if (raw == null) return '';
  final text = raw.toString().trim();
  if (text.isEmpty || text.toLowerCase() == 'none' || text.toLowerCase() == 'null') return '';
  final parsed = DateTime.tryParse(text);
  if (parsed == null) return '';
  final diff = DateTime.now().toUtc().difference(parsed.toUtc());
  if (diff.isNegative || diff.inSeconds < 60) return t('calendar.now');
  if (diff.inMinutes < 60) return t('lock.minutes_ago', {'n': diff.inMinutes});
  if (diff.inHours < 24) return t('lock.hours_ago', {'n': diff.inHours});
  return t('lock.days_ago', {'n': diff.inDays});
}

/// Normalized capability set for remote binary toggle entities (`switch`, `input_boolean`, `automation`).
class SwitchCapabilities {
  final Set<String> capabilities;

  const SwitchCapabilities(this.capabilities);

  factory SwitchCapabilities.fromHaEntity(HaEntityState ent) => SwitchCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canTurnOn => has('turn_on');
  bool get canTurnOff => has('turn_off');
  bool get canToggle => has('toggle');
  bool get canTrigger => has('trigger');
  bool get hasAnyInteractive => canTurnOn || canTurnOff || canToggle || canTrigger;
}

/// Action callbacks for a controllable [SwitchCard] and [SwitchDetailsPopup].
class SwitchControls {
  final SwitchCapabilities capabilities;
  final SwitchControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onTurnOn;
  final VoidCallback? onTurnOff;
  final VoidCallback? onToggle;
  final VoidCallback? onTrigger;

  const SwitchControls({
    required this.capabilities,
    this.forEntity,
    this.onTurnOn,
    this.onTurnOff,
    this.onToggle,
    this.onTrigger,
  });

  factory SwitchControls.forHaEntity(
    HaEntityState ent, {
    Future<bool> Function(String entityId, String domain, String service, Map<String, dynamic> data)? sendAction,
  }) {
    final dispatch = sendAction ?? UiIpcService.instance.sendHaAction;
    final caps = SwitchCapabilities.fromHaEntity(ent);
    final domain = _domainOf(ent.entityId);

    void send(String service, [Map<String, dynamic> data = const {}]) {
      unawaited(dispatch(ent.entityId, domain, service, data));
    }

    return SwitchControls(
      capabilities: caps,
      forEntity: (next) => SwitchControls.forHaEntity(next, sendAction: sendAction),
      onTurnOn: caps.canTurnOn ? () => send('turn_on') : (caps.canToggle ? () => send('toggle') : null),
      onTurnOff: caps.canTurnOff ? () => send('turn_off') : (caps.canToggle ? () => send('toggle') : null),
      onToggle: caps.canToggle
          ? () => send('toggle')
          : ((caps.canTurnOn && caps.canTurnOff)
              ? () => send(_norm(ent.state) == 'on' ? 'turn_off' : 'turn_on')
              : null),
      onTrigger: caps.canTrigger ? () => send('trigger', const {'skip_condition': false}) : null,
    );
  }
}

/// Interactive card for `switch`, `input_boolean`, and `automation` entities.
/// Single tap toggles the entity; long press opens [SwitchDetailsPopup].
class SwitchCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final SwitchControls? controls;

  const SwitchCard({
    super.key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
  });

  void _openDetailsPopup(BuildContext context, HaEntityState ent, SwitchControls ctrl) {
    final String title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (ent.name.trim().isNotEmpty ? ent.name.trim() : ent.entityId);
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: t('main.close'),
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, __, ___) => SwitchDetailsPopup(
        title: title,
        entity: ent,
        accentColor: accentColor,
        hasCustomAccent: hasCustomAccent,
        controls: ctrl,
        entityListenable: entityListenable,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String state = isUnlisted ? 'unavailable' : (entity?.state ?? '');
    final String stateLower = _norm(state);
    final bool isAvailable = !isUnlisted && stateLower != 'unavailable' && stateLower != 'unknown' && stateLower.isNotEmpty;
    final bool isOn = !isUnlisted && stateLower == 'on';
    final String entityId = entity?.entityId ?? slot.entityId;
    final String dc = isUnlisted ? '' : (entity?.deviceClass ?? '');
    final String svgPath = isUnlisted ? '' : (entity?.iconSvg ?? '');
    final String title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.trim().isNotEmpty == true ? entity!.name.trim() : (isUnlisted ? slot.entityId : entityId));

    final Color activeColor = hasCustomAccent ? accentColor : _kSwitchOn;
    final Color color = isUnlisted
        ? const Color(0xFFFB7185)
        : (isOn ? activeColor : (hasCustomAccent ? accentColor.withValues(alpha: 0.72) : _kSwitchOff));
    final String statusText = isUnlisted
        ? t('sensor.badge_not_in_allowlist')
        : switchStatusLabel(entityId, state, entity?.labels ?? const {});
    final IconData fallbackIcon = isUnlisted ? Icons.lock_outline : switchFallbackIcon(entityId, state, dc);
    final SwitchControls? ctrl = controls;
    final bool isInteractive = !isUnlisted && entity != null && ctrl != null && ctrl.capabilities.hasAnyInteractive;

    final String lastTrig = (!isUnlisted && _domainOf(entityId) == 'automation')
        ? formatLastTriggered(entity?.attributes['last_triggered'])
        : '';

    Widget card;
    if (slot.size == WidgetSize.small) {
      card = Container(
        key: const Key('switch_card'),
        width: double.infinity,
        decoration: cardBackdrop(isOn || isUnlisted || hasCustomAccent ? color : null, strong: isOn),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
        child: withPopupCornerBadge(
          show: isInteractive,
          isSmall: true,
          icon: Icons.tune,
          badgeKey: const Key('switch_card_more_icon'),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MarqueeText(
                text: title,
                style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  LightIcon(
                    iconSvgPath: svgPath,
                    color: color,
                    size: 36,
                    fallbackIcon: fallbackIcon,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: MarqueeText(
                      text: statusText,
                      style: TextStyle(color: isOn ? color : Colors.white, fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    } else {
      final bool isLarge = slot.size == WidgetSize.large;
      final double iconSize = lastTrig.isNotEmpty ? (isLarge ? 88 : 56) : (isLarge ? 104 : 72);
      card = Container(
        key: const Key('switch_card'),
        width: double.infinity,
        decoration: cardBackdrop(isOn || isUnlisted || hasCustomAccent ? color : null, strong: isOn),
        padding: EdgeInsets.symmetric(horizontal: 12.0, vertical: isLarge ? 14.0 : 10.0),
        child: withPopupCornerBadge(
          show: isInteractive,
          isSmall: false,
          icon: Icons.tune,
          badgeKey: const Key('switch_card_more_icon'),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              LightIcon(
                iconSvgPath: svgPath,
                color: color,
                size: iconSize,
                fallbackIcon: fallbackIcon,
              ),
              SizedBox(height: isLarge ? 8 : 5),
              MarqueeText(
                text: title,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: isLarge ? 14 : 12, fontWeight: FontWeight.w500),
              ),
              SizedBox(height: isLarge ? 6 : 4),
              MarqueeText(
                text: statusText,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: isOn ? color : Colors.white,
                  fontSize: isLarge ? 26 : 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (lastTrig.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  lastTrig,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w500),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (!isInteractive) return card;
    return GestureDetector(
      key: const Key('switch_card_gesture'),
      behavior: HitTestBehavior.opaque,
      onTap: isAvailable ? ctrl.onToggle : null,
      onLongPress: () => _openDetailsPopup(context, entity!, ctrl),
      child: card,
    );
  }
}

/// Home Assistant-style vertical capsule toggle switch used in [SwitchDetailsPopup].
class VerticalToggleSwitch extends StatelessWidget {
  final bool isOn;
  final bool enabled;
  final Color activeColor;
  final String iconSvgPath;
  final IconData fallbackIcon;
  final VoidCallback? onTurnOn;
  final VoidCallback? onTurnOff;

  const VerticalToggleSwitch({
    super.key,
    required this.isOn,
    this.enabled = true,
    required this.activeColor,
    required this.iconSvgPath,
    required this.fallbackIcon,
    this.onTurnOn,
    this.onTurnOff,
  });

  void _toggle() {
    if (!enabled) return;
    if (isOn) {
      onTurnOff?.call();
    } else {
      onTurnOn?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final Color trackFill = isOn ? activeColor.withValues(alpha: 0.24) : const Color(0xFF25252A);
    final Color trackBorder = isOn ? activeColor.withValues(alpha: 0.85) : const Color(0xFF3E3E46);
    final Color thumbFill = isOn ? activeColor : const Color(0xFF71717A);

    return GestureDetector(
      key: const Key('switch_popup_toggle'),
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? _toggle : null,
      onVerticalDragEnd: enabled
          ? (details) {
              final vy = details.primaryVelocity ?? 0;
              if (vy < -150 && !isOn) {
                onTurnOn?.call();
              } else if (vy > 150 && isOn) {
                onTurnOff?.call();
              }
            }
          : null,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: Container(
          width: 82,
          height: 176,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: trackFill,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: trackBorder, width: 1.5),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            alignment: isOn ? Alignment.topCenter : Alignment.bottomCenter,
            child: Container(
              key: const Key('switch_popup_thumb'),
              width: double.infinity,
              height: 82,
              decoration: BoxDecoration(
                color: thumbFill,
                borderRadius: BorderRadius.circular(18),
                boxShadow: const [
                  BoxShadow(color: Color(0x38000000), blurRadius: 6, offset: Offset(0, 2)),
                ],
              ),
              child: Center(
                child: LightIcon(
                  iconSvgPath: iconSvgPath,
                  color: Colors.white,
                  size: 30,
                  fallbackIcon: fallbackIcon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Reusable 1-page popup for binary toggle entities (`switch`, `input_boolean`, `automation`).
class SwitchDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final SwitchControls controls;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  const SwitchDetailsPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<SwitchDetailsPopup> createState() => _SwitchDetailsPopupState();
}

class _SwitchDetailsPopupState extends State<SwitchDetailsPopup> {
  Timer? _inactivityTimer;
  late final SwitchCapabilities _caps;

  @override
  void initState() {
    super.initState();
    _caps = widget.controls.capabilities;
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    super.dispose();
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  Widget _buildWithEntity(HaEntityState ent) {
    final bool lostRemoteControl = widget.controls.forEntity != null && !ent.controllable;
    if (lostRemoteControl) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
    final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
    final stateLower = _norm(ent.state);
    final bool isAvailable = stateLower != 'unavailable' && stateLower != 'unknown' && stateLower.isNotEmpty;
    final bool isOn = stateLower == 'on';
    final Color activeColor = widget.hasCustomAccent ? widget.accentColor : _kSwitchOn;
    final Color statusColor = isOn ? activeColor : _kSwitchOff;
    final String statusText = switchStatusLabel(ent.entityId, ent.state, ent.labels);
    final String lastTrig = _domainOf(ent.entityId) == 'automation'
        ? formatLastTriggered(ent.attributes['last_triggered'])
        : '';

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('switch_details_popup'),
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) < -250) {
            Navigator.of(context).maybePop();
          }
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
                          key: const Key('switch_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : ent.entityId,
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      GestureDetector(
                        key: const Key('switch_popup_close'),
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
                MarqueeText(
                  key: const Key('switch_popup_status'),
                  text: statusText,
                  textAlign: TextAlign.center,
                  maxShrinkFactor: 0.8,
                  style: TextStyle(color: statusColor, fontSize: 18, fontWeight: FontWeight.w700),
                ),
                if (_domainOf(ent.entityId) == 'automation') ...[
                  const SizedBox(height: 2),
                  Text(
                    '${t('automation.last_triggered')}: ${lastTrig.isNotEmpty ? lastTrig : t('automation.never_run')}',
                    key: const Key('switch_popup_last_triggered'),
                    style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w500),
                  ),
                ],
                Expanded(
                  child: Center(
                    child: VerticalToggleSwitch(
                      isOn: isOn,
                      enabled: isAvailable && (ctrl.onTurnOn != null || ctrl.onTurnOff != null || ctrl.onToggle != null),
                      activeColor: activeColor,
                      iconSvgPath: ent.iconSvg,
                      fallbackIcon: switchFallbackIcon(ent.entityId, ent.state, ent.deviceClass),
                      onTurnOn: ctrl.onTurnOn == null
                          ? null
                          : () {
                              _resetInactivityTimer();
                              ctrl.onTurnOn!();
                            },
                      onTurnOff: ctrl.onTurnOff == null
                          ? null
                          : () {
                              _resetInactivityTimer();
                              ctrl.onTurnOff!();
                            },
                    ),
                  ),
                ),
                if (_caps.canTrigger && ctrl.onTrigger != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: GestureDetector(
                      key: const Key('switch_popup_run_btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: isAvailable
                          ? () {
                              _resetInactivityTimer();
                              ctrl.onTrigger!();
                            }
                          : null,
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: activeColor.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: activeColor.withValues(alpha: 0.75), width: 1.2),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.play_arrow_rounded, color: activeColor, size: 18),
                            const SizedBox(width: 6),
                            Text(
                              t('automation.run_now'),
                              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  const SizedBox(height: 10),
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
    if (listenable == null) {
      return _buildWithEntity(widget.entity);
    }
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (_, entities, __) => _buildWithEntity(entities[widget.entity.entityId] ?? widget.entity),
    );
  }
}

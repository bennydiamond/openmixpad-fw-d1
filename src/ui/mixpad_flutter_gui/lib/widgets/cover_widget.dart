import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import '../services/ui_ipc_service.dart';
import 'card_backdrop.dart';
import 'dimmer_slider.dart';
import 'marquee_text.dart';
import 'popup_swipe.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'small_card.dart';
import '../l10n/ha_words.dart';
import '../l10n/strings.dart';

/// [labels] are Home Assistant's own words for the entity (empty: the built-in English below).
String coverStatusLabel(String state, [Map<String, String> labels = const {}]) {
  final word = labels['state'];
  if (word != null && word.isNotEmpty) return word;
  final english = haEnglishWord('cover.', '', 'state', state.trim().toLowerCase());
  if (english != null) return english;
  switch (state.trim().toLowerCase()) {
    default:
      return rawStateWord(state);
  }
}

IconMotion? coverIconMotion(String state) {
  switch (state.trim().toLowerCase()) {
    case 'opening':
      return IconMotion.rise;
    case 'closing':
      return IconMotion.fall;
    default:
      return null;
  }
}

bool coverIsHorizontal(String deviceClass) {
  switch (deviceClass.trim().toLowerCase()) {
    case 'curtain':
    case 'door':
    case 'gate':
      return true;
    default:
      return false;
  }
}

/// All covers invert the fill (`1 - openFraction`) to represent the covered/closed
/// portion: left-to-right for horizontal covers, top-to-bottom for vertical covers.
double coverFillFraction(double openFraction, [String deviceClass = '']) {
  return 1.0 - openFraction.clamp(0.0, 1.0);
}

Color coverStatusColor(String state, String deviceClass) {
  switch (state.trim().toLowerCase()) {
    case 'closed':
      return const Color(0xFF34D399);
    case 'opening':
    case 'closing':
      return const Color(0xFF38BDF8);
    case 'open':
      final dc = deviceClass.trim().toLowerCase();
      if (dc == 'garage' || dc == 'gate' || dc == 'door') {
        return const Color(0xFFFB7185);
      }
      return const Color(0xFFFF9500);
    default:
      return const Color(0xFF94A3B8);
  }
}

IconData coverStatusIcon(String state, String deviceClass) {
  final isClosed = state.trim().toLowerCase() == 'closed';
  switch (deviceClass.trim().toLowerCase()) {
    case 'garage':
      return isClosed ? Icons.garage : Icons.garage_outlined;
    case 'curtain':
      return isClosed ? Icons.curtains_closed : Icons.curtains;
    case 'blind':
    case 'shade':
    case 'shutter':
      return isClosed ? Icons.blinds_closed : Icons.blinds;
    case 'door':
    case 'gate':
      return isClosed ? Icons.door_front_door : Icons.meeting_room;
    case 'window':
      return Icons.window;
    default:
      return isClosed ? Icons.roller_shades_closed : Icons.roller_shades;
  }
}

/// Normalized capability set for a remote Home Assistant `cover` entity.
class CoverCapabilities {
  final Set<String> capabilities;

  const CoverCapabilities(this.capabilities);

  factory CoverCapabilities.fromHaEntity(HaEntityState ent) => CoverCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);
  bool get canOpen => has('open');
  bool get canClose => has('close');
  bool get canStop => has('stop');
  bool get canSetPosition => has('set_position');
  bool get canOpenTilt => has('open_tilt');
  bool get canCloseTilt => has('close_tilt');
  bool get canStopTilt => has('stop_tilt');
  bool get canSetTiltPosition => has('set_tilt_position');
  bool get hasMainPage => canOpen || canClose || canStop || canSetPosition;
  bool get hasTiltPage => canOpenTilt || canCloseTilt || canStopTilt || canSetTiltPosition;
  bool get hasAnyInteractive => hasMainPage || hasTiltPage;
}

/// Action callbacks for a controllable [CoverCard] and [CoverDetailsPopup].
class CoverControls {
  final CoverCapabilities capabilities;
  final CoverControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;
  final VoidCallback? onStop;
  final ValueChanged<int>? onSetPosition;
  final VoidCallback? onOpenTilt;
  final VoidCallback? onCloseTilt;
  final VoidCallback? onStopTilt;
  final ValueChanged<int>? onSetTiltPosition;
  final VoidCallback? onQuickToggle;

  const CoverControls({
    required this.capabilities,
    this.forEntity,
    this.onOpen,
    this.onClose,
    this.onStop,
    this.onSetPosition,
    this.onOpenTilt,
    this.onCloseTilt,
    this.onStopTilt,
    this.onSetTiltPosition,
    this.onQuickToggle,
  });

  factory CoverControls.forHaEntity(
    HaEntityState ent, {
    CoverCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? CoverCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'cover', service, data);
      }
    }

    final rawPos = ent.attributes['current_position'];
    final int? pos = rawPos is num ? rawPos.round().clamp(0, 100) : null;
    final stateLower = ent.state.trim().toLowerCase();
    final bool isOpen = stateLower == 'open' || stateLower == 'opening' || (pos != null && pos > 0);

    return CoverControls(
      capabilities: caps,
      forEntity: (nextEnt) => CoverControls.forHaEntity(nextEnt, capabilities: caps, dispatch: dispatch),
      onOpen: caps.canOpen ? () => send('open_cover') : null,
      onClose: caps.canClose ? () => send('close_cover') : null,
      onStop: caps.canStop ? () => send('stop_cover') : null,
      onSetPosition: caps.canSetPosition
          ? (p) => send('set_cover_position', {'position': p.clamp(0, 100)})
          : null,
      onOpenTilt: caps.canOpenTilt ? () => send('open_cover_tilt') : null,
      onCloseTilt: caps.canCloseTilt ? () => send('close_cover_tilt') : null,
      onStopTilt: caps.canStopTilt ? () => send('stop_cover_tilt') : null,
      onSetTiltPosition: caps.canSetTiltPosition
          ? (p) => send('set_cover_tilt_position', {'tilt_position': p.clamp(0, 100)})
          : null,
      onQuickToggle: () {
        if (isOpen) {
          if (caps.canClose) send('close_cover');
        } else if (caps.canOpen) {
          send('open_cover');
        }
      },
    );
  }
}

bool _coverNeedsOpenSafety(String deviceClass, String state) {
  final dc = deviceClass.trim().toLowerCase();
  return (dc == 'garage' || dc == 'gate' || dc == 'door') && state.trim().toLowerCase() == 'closed';
}

/// 1u/2u/3u card for Home Assistant `cover.*` entities: single press toggles open/close (safety-guarded for
/// closed garage/gate/door) and long press opens [CoverDetailsPopup].
class CoverCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final CoverControls? controls;

  const CoverCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
  }) : super(key: key);

  void _openDetailsPopup(BuildContext context, HaEntityState ent, CoverControls ctrl) {
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (ent.name.isNotEmpty ? ent.name : t('name.cover'));
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => CoverDetailsPopup(
          title: title,
          entity: ent,
          accentColor: accentColor,
          hasCustomAccent: hasCustomAccent,
          entityListenable: entityListenable,
          controls: ctrl,
        ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rawState = entity?.state ?? '';
    final dc = entity?.deviceClass ?? '';
    final statusColor = isUnlisted
        ? const Color(0xFFFB7185)
        : (hasCustomAccent ? accentColor : coverStatusColor(rawState, dc));
    final title = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.cover'));

    if (isUnlisted || entity == null) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.10) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(
            color: isUnlisted ? const Color(0xFFFB7185).withValues(alpha: 0.72) : const Color(0xFF26262A),
          ),
        ),
        padding: slot.size == WidgetSize.small
            ? kSmallCardPadding
            : const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: slot.size == WidgetSize.small
            ? SmallCardNotice(
                icon: isUnlisted ? Icons.lock_outline : Icons.blinds_closed,
                color: statusColor,
                title: title,
                isUnlisted: isUnlisted,
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(isUnlisted ? Icons.lock_outline : Icons.blinds_closed, color: statusColor, size: 24),
                  const SizedBox(height: 4),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
                    style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
      );
    }

    final attrs = entity!.attributes;
    final rawPos = attrs['current_position'];
    final int? posPct = rawPos is num ? rawPos.round().clamp(0, 100) : null;
    final double openFraction = posPct != null
        ? posPct / 100.0
        : (rawState.trim().toLowerCase() == 'open'
            ? 1.0
            : (rawState.trim().toLowerCase() == 'closed' ? 0.0 : 0.5));
    final bool isHorizontal = coverIsHorizontal(dc);
    final double fillFraction = coverFillFraction(openFraction, dc);
    final bool hasFill = fillFraction > 0.0;
    final bool isActive = hasFill || openFraction > 0.0;
    final Color activeBorder = Color.lerp(statusColor, Colors.white, 0.25) ?? statusColor;
    const Color fg = Colors.white;
    const Color subFg = Colors.white70;

    final rawTilt = attrs['current_tilt_position'];
    final String tiltStr = rawTilt is num ? t('cover.tilt', {'pct': rawTilt.round().clamp(0, 100)}) : '';
    final String statusLabel = coverStatusLabel(rawState, wordsOf(entity));
    final String valueLabel = posPct != null ? '$statusLabel • $posPct%' : statusLabel;
    final IconData icon = coverStatusIcon(rawState, dc);

    final ctrl = controls;
    final bool isInteractive = ctrl != null && ctrl.capabilities.hasAnyInteractive;
    final card = CustomPaint(
      key: const Key('cover_card'),
      painter: _CoverBackdropPainter(
        isActive: isActive,
        fillFraction: fillFraction,
        fillColor: statusColor,
        borderColor: isActive ? activeBorder : const Color(0xFF38383F),
        horizontal: isHorizontal,
      ),
      child: Container(
        width: double.infinity,
        padding: slot.size == WidgetSize.small ? kSmallCardPadding : const EdgeInsets.symmetric(horizontal: 10.0, vertical: 10.0),
        child: withPopupCornerBadge(
          show: isInteractive,
          isSmall: slot.size == WidgetSize.small,
          icon: Icons.tune,
          badgeKey: const Key('cover_card_more_icon'),
          child: _buildBody(
            hasBadge: isInteractive,
            title: title,
            icon: icon,
            iconSvg: entity!.iconSvg,
            fg: fg,
            subFg: subFg,
            statusLabel: statusLabel,
            posPct: posPct,
            valueLabel: valueLabel,
            tiltStr: tiltStr,
          ),
        ),
      ),
    );
    if (!isInteractive) return card;
    final bool isClosedSafety = _coverNeedsOpenSafety(dc, rawState);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: isClosedSafety ? () => _openDetailsPopup(context, entity!, ctrl) : ctrl.onQuickToggle,
      onLongPress: () => _openDetailsPopup(context, entity!, ctrl),
      child: card,
    );
  }

  Widget _buildBody({
    required bool hasBadge,
    required String title,
    required IconData icon,
    required String iconSvg,
    required Color fg,
    required Color subFg,
    required String statusLabel,
    required int? posPct,
    required String valueLabel,
    required String tiltStr,
  }) {
    if (slot.size == WidgetSize.small) {
      return SmallCardBody(
        icon: (size) => StatusIconAnimator(
          motion: coverIconMotion(entity!.state),
          child: LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: fg, size: size),
        ),
        figure: posPct != null ? '$posPct%' : null,
        figureKey: const Key('cover_card_percent'),
        hasBadge: hasBadge,
        title: title,
        titleColor: fg,
        value: SmallCardValue(statusLabel, color: subFg, underFigure: posPct != null),
      );
    }

    final double iconSize = slot.size == WidgetSize.large ? 64 : 46;
    final double valueFont = slot.size == WidgetSize.large ? 22 : 18;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        StatusIconAnimator(
          motion: coverIconMotion(entity!.state),
          child: LightIcon(iconSvgPath: iconSvg, fallbackIcon: icon, color: fg, size: iconSize),
        ),
        const SizedBox(height: 6),
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        MarqueeText(
          text: valueLabel,
          textAlign: TextAlign.center,
          style: TextStyle(color: subFg, fontSize: valueFont, fontWeight: FontWeight.w700),
        ),
        if (tiltStr.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            tiltStr,
            maxLines: 1,
            style: TextStyle(color: subFg, fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ],
    );
  }
}

class _CoverBackdropPainter extends CustomPainter {
  final bool isActive;
  final double fillFraction;
  final Color fillColor;
  final Color borderColor;
  final bool horizontal;

  const _CoverBackdropPainter({
    required this.isActive,
    required this.fillFraction,
    required this.fillColor,
    required this.borderColor,
    required this.horizontal,
  });

  @override
  void paint(Canvas canvas, Size size) {
    paintProportionalBackdrop(
      canvas,
      size,
      isActive: isActive,
      fillFraction: fillFraction,
      fillColor: fillColor,
      borderColor: borderColor,
      horizontal: horizontal,
      fromTop: true,
    );
  }

  @override
  bool shouldRepaint(_CoverBackdropPainter oldDelegate) {
    return oldDelegate.isActive != isActive ||
        oldDelegate.fillFraction != fillFraction ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.borderColor != borderColor ||
        oldDelegate.horizontal != horizontal;
  }
}

/// Multi-page popup for remote `cover` entities (Position + Open/Stop/Close, and Tilt if supported).
class CoverDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final CoverControls controls;

  const CoverDetailsPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<CoverDetailsPopup> createState() => _CoverDetailsPopupState();
}

class _CoverDetailsPopupState extends State<CoverDetailsPopup> {
  Timer? _inactivityTimer;
  final ValueNotifier<double?> _previewPos = ValueNotifier<double?>(null);
  final ValueNotifier<double?> _previewTilt = ValueNotifier<double?>(null);
  late final CoverCapabilities _caps;
  late final PageController _pageController;
  VoidCallback? _unregisterPopupNav;
  int _pageIndex = 0;

  int get _pageCount => (_caps.hasMainPage ? 1 : 0) + (_caps.hasTiltPage ? 1 : 0);

  @override
  void initState() {
    super.initState();
    _caps = widget.controls.capabilities;
    _pageController = LoopingPageView.newController();
    _unregisterPopupNav = PopupNavigation.register(_handleRemotePageStep);
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _unregisterPopupNav?.call();
    _inactivityTimer?.cancel();
    _previewPos.dispose();
    _previewTilt.dispose();
    _pageController.dispose();
    super.dispose();
  }

  bool _handleRemotePageStep(int delta) {
    if (!mounted) return false;
    _resetInactivityTimer();
    final next = PopupNavigation.stepLooping(_pageController, pageCount: _pageCount, delta: delta);
    if (next != _pageIndex) {
      setState(() => _pageIndex = next);
    }
    return true;
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  Widget _actionBtn({
    required Key key,
    required IconData icon,
    required String label,
    required Color color,
    required bool highlighted,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap == null
          ? null
          : () {
              _resetInactivityTimer();
              onTap();
            },
      onLongPress: onLongPress == null
          ? null
          : () {
              _resetInactivityTimer();
              onLongPress();
            },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: highlighted ? color.withValues(alpha: 0.28) : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: highlighted ? color : Colors.white24),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(height: 4),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildButtons({
    required List<Widget> buttons,
    required double spacing,
  }) {
    return Column(
      children: [
        for (var i = 0; i < buttons.length; i++) ...[
          if (i > 0) SizedBox(height: spacing),
          Expanded(child: buttons[i]),
        ],
      ],
    );
  }

  Widget _buildMainPage(HaEntityState ent, CoverControls ctrl, Color statusColor) {
    final stateLower = ent.state.trim().toLowerCase();
    final isHorizontal = coverIsHorizontal(ent.deviceClass);
    final rawPos = ent.attributes['current_position'];
    final int? reportedPos = rawPos is num ? rawPos.round().clamp(0, 100) : null;
    final bool isMoving = stateLower == 'opening' || stateLower == 'closing';
    final bool requireHoldToOpen = _coverNeedsOpenSafety(ent.deviceClass, ent.state);

    final buttons = <Widget>[
      if (_caps.canOpen)
        _actionBtn(
          key: const Key('cover_popup_open_btn'),
          icon: isHorizontal ? Icons.unfold_more : Icons.keyboard_arrow_up,
          label: requireHoldToOpen ? t('safety.hold_to_open') : t('cover.open'),
          color: statusColor,
          highlighted: stateLower == 'open',
          onTap: requireHoldToOpen ? null : ctrl.onOpen,
          onLongPress: requireHoldToOpen ? ctrl.onOpen : null,
        ),
      if (_caps.canStop)
        _actionBtn(
          key: const Key('cover_popup_stop_btn'),
          icon: Icons.stop,
          label: t('cover.stop'),
          color: const Color(0xFF2DD4BF),
          highlighted: isMoving,
          onTap: ctrl.onStop,
        ),
      if (_caps.canClose)
        _actionBtn(
          key: const Key('cover_popup_close_btn'),
          icon: isHorizontal ? Icons.unfold_less : Icons.keyboard_arrow_down,
          label: t('cover.close'),
          color: const Color(0xFF64748B),
          highlighted: stateLower == 'closed',
          onTap: ctrl.onClose,
        ),
    ];

    return Column(
      key: const Key('cover_popup_main_page'),
      children: [
        ValueListenableBuilder<double?>(
          valueListenable: _previewPos,
          builder: (_, preview, __) {
            final int? displayPos = preview != null
                ? (preview <= 0.015 ? 0 : (preview * 100).round().clamp(1, 100))
                : reportedPos;
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  coverStatusLabel(ent.state, wordsOf(ent)),
                  style: TextStyle(color: statusColor, fontSize: 14, fontWeight: FontWeight.w700),
                ),
                if (displayPos != null) ...[
                  const SizedBox(width: 8),
                  Text('$displayPos%', style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _caps.canSetPosition
              ? Row(
                  children: [
                    Expanded(
                      child: ValueListenableBuilder<double?>(
                        valueListenable: _previewPos,
                        builder: (_, preview, __) {
                          final double val = (preview ?? ((reportedPos ?? (stateLower == 'open' ? 100 : 0)) / 100.0)).clamp(0.01, 1.0);
                          return RepaintBoundary(
                            child: VerticalDimmerSlider(
                              key: const Key('cover_popup_position_slider'),
                              value: val,
                              isPowered: (reportedPos ?? 0) > 0 || preview != null,
                              accentColor: statusColor,
                              onChanged: (v) {
                                _resetInactivityTimer();
                                _previewPos.value = v;
                              },
                              onChangeEnd: (v) {
                                _resetInactivityTimer();
                                final pct = v <= 0.015 ? 0 : (v * 100).round().clamp(1, 100);
                                _previewPos.value = null;
                                ctrl.onSetPosition?.call(pct);
                              },
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: _buildButtons(buttons: buttons, spacing: 8)),
                  ],
                )
              : _buildButtons(buttons: buttons, spacing: 10),
        ),
      ],
    );
  }

  Widget _buildTiltPage(HaEntityState ent, CoverControls ctrl, Color statusColor) {
    final rawTilt = ent.attributes['current_tilt_position'];
    final int? reportedTilt = rawTilt is num ? rawTilt.round().clamp(0, 100) : null;
    final buttons = <Widget>[
      if (_caps.canOpenTilt)
        _actionBtn(
          key: const Key('cover_popup_tilt_open_btn'),
          icon: Icons.keyboard_arrow_up,
          label: t('cover.open'),
          color: statusColor,
          highlighted: false,
          onTap: ctrl.onOpenTilt,
        ),
      if (_caps.canStopTilt)
        _actionBtn(
          key: const Key('cover_popup_tilt_stop_btn'),
          icon: Icons.stop,
          label: t('cover.stop'),
          color: const Color(0xFF2DD4BF),
          highlighted: false,
          onTap: ctrl.onStopTilt,
        ),
      if (_caps.canCloseTilt)
        _actionBtn(
          key: const Key('cover_popup_tilt_close_btn'),
          icon: Icons.keyboard_arrow_down,
          label: t('cover.close'),
          color: const Color(0xFF64748B),
          highlighted: false,
          onTap: ctrl.onCloseTilt,
        ),
    ];

    return Column(
      key: const Key('cover_popup_tilt_page'),
      children: [
        ValueListenableBuilder<double?>(
          valueListenable: _previewTilt,
          builder: (_, preview, __) {
            final int displayTilt = preview != null
                ? (preview <= 0.015 ? 0 : (preview * 100).round().clamp(1, 100))
                : (reportedTilt ?? 0);
            return Text(
              t('cover.tilt', {'pct': displayTilt}),
              style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
            );
          },
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _caps.canSetTiltPosition
              ? Row(
                  children: [
                    Expanded(
                      child: ValueListenableBuilder<double?>(
                        valueListenable: _previewTilt,
                        builder: (_, preview, __) {
                          final double val = (preview ?? ((reportedTilt ?? 0) / 100.0)).clamp(0.01, 1.0);
                          return RepaintBoundary(
                            child: VerticalDimmerSlider(
                              key: const Key('cover_popup_tilt_slider'),
                              value: val,
                              isPowered: (reportedTilt ?? 0) > 0 || preview != null,
                              accentColor: statusColor,
                              style: DimmerSliderStyle.slattedTilt,
                              onChanged: (v) {
                                _resetInactivityTimer();
                                _previewTilt.value = v;
                              },
                              onChangeEnd: (v) {
                                _resetInactivityTimer();
                                final pct = v <= 0.015 ? 0 : (v * 100).round().clamp(1, 100);
                                _previewTilt.value = null;
                                ctrl.onSetTiltPosition?.call(pct);
                              },
                            ),
                          );
                        },
                      ),
                    ),
                    if (buttons.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Expanded(child: _buildButtons(buttons: buttons, spacing: 8)),
                    ],
                  ],
                )
              : _buildButtons(buttons: buttons, spacing: 10),
        ),
      ],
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
    final statusColor = widget.hasCustomAccent ? widget.accentColor : coverStatusColor(ent.state, ent.deviceClass);
    final pages = <Widget>[
      if (_caps.hasMainPage) _buildMainPage(ent, ctrl, statusColor),
      if (_caps.hasTiltPage) _buildTiltPage(ent, ctrl, statusColor),
    ];

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('cover_details_popup'),
        onClose: () => Navigator.of(context).maybePop(),
        child: Material(
          color: Colors.black.withValues(alpha: 0.86),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('cover_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.cover'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      GestureDetector(
                        key: const Key('cover_popup_close'),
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
                  child: pages.isEmpty
                      ? const SizedBox.shrink()
                      : LoopingPageView(
                          key: const Key('cover_popup_pageview'),
                          controller: _pageController,
                          onPageChanged: (idx) {
                            _resetInactivityTimer();
                            setState(() => _pageIndex = idx);
                          },
                          children: [
                            for (final page in pages)
                              Container(
                                width: double.infinity,
                                margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [statusColor.withValues(alpha: 0.16), const Color(0xFF141418)],
                                  ),
                                  borderRadius: BorderRadius.circular(14.0),
                                  border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                                ),
                                padding: const EdgeInsets.all(10),
                                child: page,
                              ),
                          ],
                        ),
                ),
                if (pages.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < pages.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _pageIndex == i ? statusColor : Colors.white24,
                            ),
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
      builder: (_, map, __) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }
}

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import 'marquee_text.dart';
import 'popup_swipe.dart';
import '../services/popup_navigation.dart';
import 'svg_icon.dart';

/// The pieces the control popups are built from (climate, humidifier, water heater, and the ones to come), so that they
/// look and behave alike and the design rules (`docs/architecture/ui_design_guidelines.md`) are kept in one place.

/// The tallest the `-` and `+` buttons get: big enough for a finger, and no taller when a page has little else on it.
const double kStepButtonMaxHeight = 110;

/// A big `-` or `+` button: a tap steps once, holding steps on repeat. Taps are `onTap` / `onLongPress`, so a swipe
/// between pages that starts on it does not step.
class StepButton extends StatefulWidget {
  final IconData icon;
  final Color color;
  final VoidCallback? onStep;

  const StepButton({super.key, required this.icon, required this.color, required this.onStep});

  @override
  State<StepButton> createState() => _StepButtonState();
}

class _StepButtonState extends State<StepButton> {
  Timer? _repeat;

  void _stop() {
    _repeat?.cancel();
    _repeat = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onStep = widget.onStep;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onStep,
      onLongPressStart: onStep == null
          ? null
          : (_) {
              onStep();
              _repeat = Timer.periodic(const Duration(milliseconds: 140), (_) => onStep());
            },
      onLongPressEnd: (_) => _stop(),
      onLongPressCancel: _stop,
      child: Container(
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: onStep == null ? 0.06 : 0.20),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: onStep == null ? Colors.white12 : widget.color.withValues(alpha: 0.7)),
        ),
        child: Center(child: Icon(widget.icon, color: onStep == null ? Colors.white30 : Colors.white, size: 30)),
      ),
    );
  }
}

/// A value with a big `-` and a big `+` under it. The value changes on the screen at once and is sent 600 ms after the
/// last tap (and when the popup closes), so stepping from 20 to 22.5 sends one call, not five.
class SetpointStepper extends StatefulWidget {
  final double value;
  final double min;
  final double max;
  final double step;
  final String Function(double) format;
  final ValueChanged<double> onCommit;
  final VoidCallback onTouch;
  final Color color;
  final String? label;
  final double valueSize;
  final String keyName;

  const SetpointStepper({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.format,
    required this.onCommit,
    required this.onTouch,
    required this.color,
    required this.keyName,
    this.label,
    this.valueSize = 40,
  });

  @override
  State<SetpointStepper> createState() => _SetpointStepperState();
}

class _SetpointStepperState extends State<SetpointStepper> {
  double? _pending;
  Timer? _commitTimer;
  Timer? _clearTimer;

  @override
  void didUpdateWidget(covariant SetpointStepper old) {
    super.didUpdateWidget(old);
    // Home Assistant has answered with the value we sent: show its value again.
    final p = _pending;
    if (p != null && _commitTimer?.isActive != true && (widget.value - p).abs() < widget.step / 2) {
      _pending = null;
    }
  }

  @override
  void dispose() {
    if (_commitTimer?.isActive == true) {
      _commitTimer!.cancel();
      final p = _pending;
      if (p != null) widget.onCommit(p);
    }
    _clearTimer?.cancel();
    super.dispose();
  }

  double get _shown => _pending ?? widget.value;

  void _bump(int dir) {
    widget.onTouch();
    final next = ((_shown + dir * widget.step) * 100).round() / 100;
    final clamped = next.clamp(widget.min, widget.max).toDouble();
    if (clamped == _shown) return;
    setState(() => _pending = clamped);
    _clearTimer?.cancel();
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(milliseconds: 600), _commit);
  }

  void _commit() {
    final p = _pending;
    if (p == null) return;
    widget.onCommit(p);
    // Keep showing what was asked for until Home Assistant echoes it, but not for ever.
    _clearTimer?.cancel();
    _clearTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _pending = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final canDown = _shown - widget.step >= widget.min - 1e-9;
    final canUp = _shown + widget.step <= widget.max + 1e-9;
    return Column(
      // The label, the value and the buttons are one group, centred in what the page has: with nothing else on the page
      // the buttons stay a sensible size instead of filling it.
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.label != null)
          Text(widget.label!, style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            widget.format(_shown),
            key: Key('${widget.keyName}_value'),
            style: TextStyle(color: Colors.white, fontSize: widget.valueSize, fontWeight: FontWeight.w700, height: 1.1),
          ),
        ),
        const SizedBox(height: 6),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: kStepButtonMaxHeight),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
              Expanded(
                child: StepButton(
                  key: Key('${widget.keyName}_minus'),
                  icon: Icons.remove,
                  color: widget.color,
                  onStep: canDown ? () => _bump(-1) : null,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: StepButton(
                  key: Key('${widget.keyName}_plus'),
                  icon: Icons.add,
                  color: widget.color,
                  onStep: canUp ? () => _bump(1) : null,
                ),
              ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// [base] brightened toward white while [pressed]: the fill of a button under a finger.
Color _pressedFill(Color base, bool pressed) =>
    pressed ? Color.alphaBlend(Colors.white.withValues(alpha: 0.30), base.withValues(alpha: (base.a + 0.25).clamp(0, 1))) : base;

/// Touch feedback for a popup button: while a finger is down, and for a moment after a quick tap (an instant action such
/// as Locate changes nothing else on screen), [builder] is told it is pressed so the button can show it. A button with no
/// [onTap] is never pressed.
class PressFeedback extends StatefulWidget {
  final VoidCallback? onTap;
  final Widget Function(BuildContext context, bool pressed) builder;

  const PressFeedback({super.key, required this.onTap, required this.builder});

  @override
  State<PressFeedback> createState() => _PressFeedbackState();
}

class _PressFeedbackState extends State<PressFeedback> {
  bool _down = false;
  bool _flash = false;
  Timer? _flashTimer;

  @override
  void dispose() {
    _flashTimer?.cancel();
    super.dispose();
  }

  void _setDown(bool v) {
    if (widget.onTap == null || _down == v) return;
    setState(() => _down = v);
  }

  void _tapped() {
    final onTap = widget.onTap;
    if (onTap == null) return;
    _flashTimer?.cancel();
    setState(() => _flash = true);
    _flashTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted) setState(() => _flash = false);
    });
    onTap();
  }

  @override
  Widget build(BuildContext context) {
    final pressed = widget.onTap != null && (_down || _flash);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _setDown(true),
      onTapUp: (_) => _setDown(false),
      onTapCancel: () => _setDown(false),
      onTap: widget.onTap == null ? null : _tapped,
      child: AnimatedScale(
        scale: pressed ? 0.95 : 1,
        duration: const Duration(milliseconds: 80),
        child: widget.builder(context, pressed),
      ),
    );
  }
}

/// One button of a popup: an icon over a short label, filled and outlined in [color] when [lit] (clearly: a fill that
/// shows on any accent, a brighter two-pixel outline). Big enough for a finger. With [scrollLabel] a label that does not
/// fit scrolls (a name in a list); otherwise it shrinks to fit (a short word in a row of buttons).
class ChoiceCell extends StatelessWidget {
  final String label;
  final IconData? icon;
  final String? iconSvg;
  final bool lit;
  final Color color;
  final VoidCallback? onTap;
  final bool scrollLabel;

  /// The label wraps onto a second line instead of shrinking or scrolling (the Clean button, whose text can be long).
  final bool wrapLabel;

  const ChoiceCell({
    super.key,
    required this.label,
    required this.lit,
    required this.color,
    required this.onTap,
    this.icon,
    this.iconSvg,
    this.scrollLabel = false,
    this.wrapLabel = false,
  });

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: onTap == null ? Colors.white38 : Colors.white,
      fontSize: 12,
      fontWeight: lit ? FontWeight.w800 : FontWeight.w700,
    );
    final glyph = icon == null ? null : LightIcon(iconSvgPath: iconSvg, color: Colors.white, size: 18, fallbackIcon: icon!);
    final Widget content = wrapLabel
        ? Row(
            children: [
              if (glyph != null) ...[glyph, const SizedBox(width: 8)],
              Expanded(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: style)),
            ],
          )
        : scrollLabel
        // A list entry is wide: the icon beside the name, which scrolls when it does not fit.
        ? Row(
            children: [
              if (glyph != null) ...[glyph, const SizedBox(width: 10)],
              Expanded(child: MarqueeText(text: label, style: style)),
            ],
          )
        : FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (glyph != null) ...[glyph, const SizedBox(height: 2)],
                Text(label, maxLines: 1, style: style),
              ],
            ),
          );
    return PressFeedback(
      onTap: onTap,
      builder: (context, pressed) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: _pressedFill(
            lit ? color.withValues(alpha: 0.55) : Colors.white.withValues(alpha: onTap == null ? 0.04 : 0.08),
            pressed,
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: lit ? (Color.lerp(color, Colors.white, 0.4) ?? color) : Colors.white24,
            width: lit ? 2 : 1,
          ),
        ),
        child: Center(child: content),
      ),
    );
  }
}

/// The one big button of a page: the primary action (Start, Pause, Turn on) filling the space a page has for it, an icon
/// over a label. [lit] fills it with [color] (the action is the thing to do); otherwise it is a plain outlined button.
class BigButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool lit;
  final VoidCallback? onTap;

  const BigButton({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
    this.lit = true,
  });

  @override
  Widget build(BuildContext context) {
    return PressFeedback(
      onTap: onTap,
      builder: (context, pressed) => Container(
        decoration: BoxDecoration(
          color: _pressedFill(
            lit ? color.withValues(alpha: onTap == null ? 0.10 : 0.28) : Colors.white.withValues(alpha: 0.08),
            pressed,
          ),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: lit ? color.withValues(alpha: onTap == null ? 0.3 : 1) : Colors.white24),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: onTap == null ? Colors.white38 : Colors.white, size: 34),
                const SizedBox(height: 6),
                Text(
                  label,
                  style: TextStyle(
                    color: onTap == null ? Colors.white38 : Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row of at most three big buttons (52 px high) under a setpoint: a power button, the modes, an away switch.
class ButtonRow extends StatelessWidget {
  final List<Widget> children;

  const ButtonRow({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(child: children[i]),
          ],
        ],
      ),
    );
  }
}

/// The order choices are listed in: what is `off` (or `none`) last, and, for [levels] (speeds, in the order Home Assistant
/// lists them, slowest first), the highest first, so a list reads Max, High, Medium, Min, Off from the top. The other
/// choices keep the order the entity gives them.
List<String> orderChoices(List<String> items, {bool levels = false}) {
  bool isOff(String s) {
    final v = s.trim().toLowerCase();
    return v == 'off' || v == 'none';
  }

  final rest = [for (final i in items) if (!isOff(i)) i];
  final offs = [for (final i in items) if (isOff(i)) i];
  return [...(levels ? rest.reversed : rest), ...offs];
}

/// The page of a popup that is one choice among several: a vertical list of full-width buttons, the active one lit, that
/// scrolls when there are more than fit (see [CellList]). The list's key is `<keyPrefix>_list`, a button's `<keyPrefix>_<i>`.
class OptionList extends StatelessWidget {
  final String keyPrefix;
  final List<String> items;
  final String active;
  final String Function(String) labelOf;
  final IconData Function(String)? iconOf;
  final String? Function(String)? iconSvgOf;
  final ValueChanged<String>? onPick;
  final VoidCallback onTouch;
  final Color color;

  /// The choices are levels (speeds): list the highest first. `off` is last either way (see [orderChoices]).
  final bool levels;

  const OptionList({
    super.key,
    required this.keyPrefix,
    required this.items,
    required this.active,
    required this.labelOf,
    required this.onPick,
    required this.onTouch,
    required this.color,
    this.iconOf,
    this.iconSvgOf,
    this.levels = false,
  });

  @override
  Widget build(BuildContext context) {
    final shown = orderChoices(items, levels: levels);
    return CellList(
      keyName: keyPrefix,
      cells: [
        for (var i = 0; i < shown.length; i++)
          ChoiceCell(
            key: Key('${keyPrefix}_$i'),
            label: labelOf(shown[i]),
            icon: iconOf?.call(shown[i]),
            iconSvg: iconSvgOf?.call(shown[i]),
            scrollLabel: true,
            lit: shown[i] == active,
            color: color,
            onTap: onPick == null
                ? null
                : () {
                    onTouch();
                    onPick!(shown[i]);
                  },
          ),
      ],
    );
  }
}

/// Cells one under the other, each the full width and [itemHeight] high, from the top, in a list that scrolls vertically
/// when there are more than fit (the speeds of a vacuum, the areas it can clean, the presets of a fan), with a scrollbar
/// in a gutter of its own, clear of the buttons. Few cells do not stretch over the page. The key is `<keyName>_list`.
class CellList extends StatefulWidget {
  final String keyName;
  final List<Widget> cells;
  final double itemHeight;

  const CellList({super.key, required this.keyName, required this.cells, this.itemHeight = 48});

  @override
  State<CellList> createState() => _CellListState();
}

class _CellListState extends State<CellList> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 6.0;
        final n = widget.cells.length;
        final total = n * widget.itemHeight + (n > 0 ? (n - 1) * gap : 0);
        final scrolls = total > box.maxHeight + 0.5;
        // Nothing to scroll: the buttons take the whole width. With a scrollbar they leave it a gutter of its own.
        final list = ListView.separated(
          key: Key('${widget.keyName}_list'),
          controller: _scroll,
          padding: EdgeInsets.only(right: scrolls ? 14 : 0),
          physics: scrolls ? null : const NeverScrollableScrollPhysics(),
          itemCount: n,
          separatorBuilder: (_, __) => const SizedBox(height: gap),
          itemBuilder: (_, i) => SizedBox(height: widget.itemHeight, child: widget.cells[i]),
        );
        if (!scrolls) return list;
        return ScrollbarTheme(
          data: const ScrollbarThemeData(thickness: WidgetStatePropertyAll(4), radius: Radius.circular(2)),
          child: Scrollbar(controller: _scroll, thumbVisibility: true, child: list),
        );
      },
    );
  }
}

/// The frame of a control popup: the title and the close button, the pages (edge to edge, endless, each in its own
/// backdrop), the dots, the swipes (`PopupSwipe`), prev / next from the web console, and the 12 s inactivity close. The
/// popup closes itself if remote control of the entity is withdrawn. The number of pages is fixed when it opens.
///
/// Keys: `<keyPrefix>_details_popup`, `<keyPrefix>_popup_pages`, `<keyPrefix>_popup_title`, `<keyPrefix>_popup_close`.
class ControlPopupShell extends StatefulWidget {
  final String keyPrefix;
  final String title;
  final String fallbackTitle;
  final HaEntityState entity;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;

  /// True when the popup was opened with controls, so that losing the entity's `controllable` closes it.
  final bool watchControl;
  final Color Function(HaEntityState ent) colorOf;
  final int pageCount;

  /// Builds page [page]; call [touch] on every tap or drag so the inactivity timer restarts.
  final Widget Function(int page, HaEntityState ent, Color color, VoidCallback touch) pageBuilder;

  const ControlPopupShell({
    super.key,
    required this.keyPrefix,
    required this.title,
    required this.fallbackTitle,
    required this.entity,
    required this.colorOf,
    required this.pageCount,
    required this.pageBuilder,
    this.entityListenable,
    this.watchControl = true,
  });

  @override
  State<ControlPopupShell> createState() => _ControlPopupShellState();
}

class _ControlPopupShellState extends State<ControlPopupShell> {
  Timer? _inactivityTimer;
  final PageController _pages = LoopingPageView.newController();
  VoidCallback? _unregisterPopupNav;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _unregisterPopupNav = PopupNavigation.register(_handleRemotePageStep);
    _touch();
  }

  @override
  void dispose() {
    _unregisterPopupNav?.call();
    _inactivityTimer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  bool _handleRemotePageStep(int delta) {
    if (!mounted) return false;
    _touch();
    final next = PopupNavigation.stepLooping(_pages, pageCount: widget.pageCount, delta: delta);
    if (next != _page) setState(() => _page = next);
    return true;
  }

  void _touch() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), _close);
  }

  void _close() {
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.entityListenable;
    if (listenable == null) return _buildWithEntity(widget.entity);
    return ValueListenableBuilder<Map<String, HaEntityState>>(
      valueListenable: listenable,
      builder: (context, map, _) => _buildWithEntity(map[widget.entity.entityId] ?? widget.entity),
    );
  }

  Widget _buildWithEntity(HaEntityState ent) {
    if (widget.watchControl && !ent.controllable) {
      // Remote control was withdrawn while the popup was open: leave rather than show dead buttons.
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
    final color = widget.colorOf(ent);
    final p = widget.keyPrefix;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _touch(),
      child: PopupSwipe(
        key: Key('${p}_details_popup'),
        onClose: _close,
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            // The pages reach from edge to edge, so a swipe can start anywhere; the side margin belongs to the title and
            // to each page, whose backdrop swipes with it.
            child: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 10),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: MarqueeText(
                            key: Key('${p}_popup_title'),
                            text: widget.title.isNotEmpty ? widget.title : widget.fallbackTitle,
                            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          key: Key('${p}_popup_close'),
                          onTap: _close,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(Icons.close, color: Colors.white70, size: 16),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: LoopingPageView(
                      key: Key('${p}_popup_pages'),
                      controller: _pages,
                      onPageChanged: (i) {
                        _touch();
                        setState(() => _page = i);
                      },
                      children: [
                        for (var i = 0; i < widget.pageCount; i++)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Container(
                              width: double.infinity,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [color.withValues(alpha: 0.18), const Color(0xFF141418)],
                                ),
                                borderRadius: BorderRadius.circular(14.0),
                                border: Border.all(color: color.withValues(alpha: 0.45)),
                              ),
                              padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                              child: widget.pageBuilder(i, ent, color, _touch),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (widget.pageCount > 1) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < widget.pageCount; i++)
                          Container(
                            width: 6,
                            height: 6,
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: i == _page ? Colors.white : Colors.white24,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Hold-to-confirm button for high-impact actions (e.g. disarming an alarm, unlocking or opening a lock).
/// Uses [GestureDetector.onLongPressStart] so vertical/horizontal page swipes always win; holding for 800 ms
/// fills the button and triggers [onConfirm].
class HoldConfirmButton extends StatefulWidget {
  final Color color;
  final IconData icon;
  final String label;
  final String hint;
  final VoidCallback? onConfirm;
  final VoidCallback onTouch;
  final bool compact;

  const HoldConfirmButton({
    super.key,
    required this.color,
    required this.icon,
    required this.label,
    required this.hint,
    required this.onConfirm,
    required this.onTouch,
    this.compact = false,
  });

  @override
  State<HoldConfirmButton> createState() => _HoldConfirmButtonState();
}

class _HoldConfirmButtonState extends State<HoldConfirmButton> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );
  bool _holding = false;

  @override
  void initState() {
    super.initState();
    _hold.addStatusListener((status) {
      if (status == AnimationStatus.completed && _holding) {
        _holding = false;
        _hold.reset();
        widget.onTouch();
        widget.onConfirm?.call();
      }
    });
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  void _start() {
    if (widget.onConfirm == null) return;
    widget.onTouch();
    setState(() => _holding = true);
    _hold.forward(from: 0);
  }

  void _cancel() {
    if (!_holding && _hold.value == 0) return;
    setState(() => _holding = false);
    _hold.reset();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onConfirm != null;
    final borderColor = enabled ? widget.color : Colors.white24;
    final fillColor = widget.color.withValues(alpha: enabled ? 0.22 : 0.08);
    final progressColor = widget.color.withValues(alpha: 0.48);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: enabled ? (_) => _start() : null,
      onLongPressEnd: (_) => _cancel(),
      onLongPressCancel: _cancel,
      child: AnimatedBuilder(
        animation: _hold,
        builder: (context, child) {
          return Container(
            decoration: BoxDecoration(
              color: fillColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor, width: _holding ? 2 : 1),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_hold.value > 0)
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: _hold.value,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: progressColor,
                        borderRadius: BorderRadius.horizontal(
                          left: const Radius.circular(11),
                          right: Radius.circular(_hold.value >= 0.98 ? 11 : 0),
                        ),
                      ),
                    ),
                  ),
                child!,
              ],
            ),
          );
        },
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: widget.compact
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(widget.icon, color: enabled ? Colors.white : Colors.white38, size: 22),
                      const SizedBox(width: 8),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.label,
                            style: TextStyle(
                              color: enabled ? Colors.white : Colors.white38,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            widget.hint,
                            style: TextStyle(
                              color: enabled ? Colors.white70 : Colors.white30,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(widget.icon, color: enabled ? Colors.white : Colors.white38, size: 34),
                      const SizedBox(height: 6),
                      Text(
                        widget.label,
                        style: TextStyle(
                          color: enabled ? Colors.white : Colors.white38,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.hint,
                        style: TextStyle(
                          color: enabled ? Colors.white70 : Colors.white30,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

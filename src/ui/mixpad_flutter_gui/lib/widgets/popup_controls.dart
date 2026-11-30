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

/// The tallest the `-` and `+` buttons get, and the tallest a row of choices gets: big enough for a finger, and no taller
/// when a page has little else on it.
const double kStepButtonMaxHeight = 110;
const double kCellRowMaxHeight = 64;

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

/// One button of a popup: an icon over a short label, filled and outlined in [color] when [lit]. Big enough for a finger.
class ChoiceCell extends StatelessWidget {
  final String label;
  final IconData? icon;
  final String? iconSvg;
  final bool lit;
  final Color color;
  final VoidCallback? onTap;

  const ChoiceCell({
    super.key,
    required this.label,
    required this.lit,
    required this.color,
    required this.onTap,
    this.icon,
    this.iconSvg,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        decoration: BoxDecoration(
          color: lit ? color.withValues(alpha: 0.28) : Colors.white.withValues(alpha: onTap == null ? 0.04 : 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: lit ? color : Colors.white24),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  LightIcon(iconSvgPath: iconSvg, color: Colors.white, size: 18, fallbackIcon: icon!),
                  const SizedBox(height: 2),
                ],
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: onTap == null ? Colors.white38 : Colors.white,
                    fontSize: 12,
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

/// The page of a popup that is one choice among several: a grid of 2 columns by up to 5 rows of big buttons, the active
/// one lit. More than 10 choices scroll, in a list of their own with a scrollbar in a gutter clear of the buttons.
class OptionGrid extends StatefulWidget {
  final String keyPrefix;
  final List<String> items;
  final String active;
  final String Function(String) labelOf;
  final IconData Function(String)? iconOf;
  final String? Function(String)? iconSvgOf;
  final ValueChanged<String>? onPick;
  final VoidCallback onTouch;
  final Color color;

  const OptionGrid({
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
  });

  @override
  State<OptionGrid> createState() => _OptionGridState();
}

class _OptionGridState extends State<OptionGrid> {
  @override
  Widget build(BuildContext context) {
    return CellGrid(
      keyName: widget.keyPrefix,
      cells: [
        for (var i = 0; i < widget.items.length; i++)
          ChoiceCell(
            key: Key('${widget.keyPrefix}_$i'),
            label: widget.labelOf(widget.items[i]),
            icon: widget.iconOf?.call(widget.items[i]),
            iconSvg: widget.iconSvgOf?.call(widget.items[i]),
            lit: widget.items[i] == widget.active,
            color: widget.color,
            onTap: widget.onPick == null
                ? null
                : () {
                    widget.onTouch();
                    widget.onPick!(widget.items[i]);
                  },
          ),
      ],
    );
  }
}

/// Cells laid out two to a row, from the top. A row is at most [kCellRowMaxHeight] high (a page with two choices does not
/// stretch them over its height) and shrinks to fit when there are five rows; more than five scroll, in a list of their own
/// with a scrollbar in a gutter clear of the buttons. The grid's key is `<keyName>_grid`.
class CellGrid extends StatefulWidget {
  final String keyName;
  final List<Widget> cells;

  const CellGrid({super.key, required this.keyName, required this.cells});

  @override
  State<CellGrid> createState() => _CellGridState();
}

class _CellGridState extends State<CellGrid> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _row(int r) => Row(
        children: [
          Expanded(child: widget.cells[r * 2]),
          const SizedBox(width: 6),
          Expanded(child: r * 2 + 1 < widget.cells.length ? widget.cells[r * 2 + 1] : const SizedBox.shrink()),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final rows = (widget.cells.length + 1) ~/ 2;
    if (rows <= 5) {
      return LayoutBuilder(
        builder: (context, box) {
          const gap = 6.0;
          final fit = (box.maxHeight - gap * (rows - 1)) / rows;
          final rowH = fit.clamp(0.0, kCellRowMaxHeight);
          return Align(
            alignment: Alignment.topCenter,
            child: Column(
              key: Key('${widget.keyName}_grid'),
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var r = 0; r < rows; r++) ...[
                  if (r > 0) const SizedBox(height: gap),
                  SizedBox(height: rowH, child: _row(r)),
                ],
              ],
            ),
          );
        },
      );
    }
    return ScrollbarTheme(
      data: const ScrollbarThemeData(thickness: WidgetStatePropertyAll(4), radius: Radius.circular(2)),
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: ListView.separated(
          key: Key('${widget.keyName}_grid'),
          controller: _scroll,
          padding: const EdgeInsets.only(right: 14),
          itemCount: rows,
          separatorBuilder: (_, __) => const SizedBox(height: 6),
          itemBuilder: (_, r) => SizedBox(height: 44, child: _row(r)),
        ),
      ),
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

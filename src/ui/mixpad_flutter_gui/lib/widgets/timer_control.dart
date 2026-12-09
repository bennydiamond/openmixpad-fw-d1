import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'popup_controls.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'timer_widget.dart' show timerIconMotion;

/// Parses a Home Assistant timer duration string (`H:MM:SS` or `HH:MM:SS`) or integer seconds.
Duration? parseTimerDuration(dynamic raw) {
  if (raw == null) return null;
  if (raw is num) {
    final secs = raw.round();
    return secs <= 0 ? Duration.zero : Duration(seconds: secs);
  }
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  final parts = text.split(':');
  if (parts.length != 3) return null;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final s = double.tryParse(parts[2])?.round();
  if (h == null || m == null || s == null || h < 0 || m < 0 || s < 0) return null;
  return Duration(hours: h, minutes: m, seconds: s);
}

/// Formats [d] as `MM:SS` under 1 hour, or `H:MM:SS` at or above 1 hour.
String formatTimerCountdown(Duration d) {
  final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:${two(minutes)}:${two(seconds)}';
  return '${two(minutes)}:${two(seconds)}';
}

/// Formats [d] as `HH:MM:SS` for Home Assistant `timer.start` / `timer.change`.
String formatTimerHms(Duration d) {
  final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(hours)}:${two(minutes)}:${two(seconds)}';
}

/// Formats a preset [Duration] into a short localized label (e.g. `30s`, `5m`, `1h30`).
String formatTimerPresetLabel(Duration d) {
  final secs = d.inSeconds;
  if (secs < 60) return t('timer.unit_s', {'n': '$secs'});
  final mins = secs ~/ 60;
  if (mins < 60) return t('timer.unit_m', {'n': '$mins'});
  final hours = mins ~/ 60;
  final remMins = mins % 60;
  if (remMins == 0) return t('timer.unit_h', {'n': '$hours'});
  return t('timer.unit_hm', {'h': '$hours', 'm': '$remMins'});
}

/// Returns 5 preset `(label, HH:MM:SS)` pairs scaled around the timer's [initial] duration.
List<(String, String)> timerPresetsFor(Duration initial) {
  final secs = initial.inSeconds <= 0 ? 300 : initial.inSeconds;
  final List<Duration> durations;
  if (secs <= 45) {
    durations = const [
      Duration(seconds: 10),
      Duration(seconds: 15),
      Duration(seconds: 30),
      Duration(seconds: 45),
      Duration(minutes: 1),
    ];
  } else if (secs <= 120) {
    durations = const [
      Duration(seconds: 15),
      Duration(seconds: 30),
      Duration(minutes: 1),
      Duration(minutes: 2),
      Duration(minutes: 5),
    ];
  } else if (secs <= 600) {
    durations = const [
      Duration(seconds: 30),
      Duration(minutes: 1),
      Duration(minutes: 2),
      Duration(minutes: 5),
      Duration(minutes: 10),
    ];
  } else if (secs <= 1800) {
    durations = const [
      Duration(minutes: 5),
      Duration(minutes: 10),
      Duration(minutes: 15),
      Duration(minutes: 20),
      Duration(minutes: 30),
    ];
  } else if (secs <= 3600) {
    durations = const [
      Duration(minutes: 5),
      Duration(minutes: 15),
      Duration(minutes: 30),
      Duration(minutes: 45),
      Duration(hours: 1),
    ];
  } else if (secs <= 7200) {
    durations = const [
      Duration(minutes: 15),
      Duration(minutes: 30),
      Duration(hours: 1),
      Duration(hours: 1, minutes: 30),
      Duration(hours: 2),
    ];
  } else {
    durations = const [
      Duration(minutes: 30),
      Duration(hours: 1),
      Duration(hours: 2),
      Duration(hours: 3),
      Duration(hours: 4),
    ];
  }
  return [for (final d in durations) (formatTimerPresetLabel(d), formatTimerHms(d))];
}

/// Computes `(remaining, total)` for a Home Assistant `timer` entity at [now].
({Duration remaining, Duration total}) computeTimerProgress(HaEntityState? entity, {DateTime? now}) {
  if (entity == null) {
    return (remaining: Duration.zero, total: Duration.zero);
  }
  final attrs = entity.attributes;
  final total = parseTimerDuration(attrs['duration']) ?? Duration.zero;
  final state = entity.state.trim().toLowerCase();
  if (state == 'active') {
    final finishesAtRaw = attrs['finishes_at']?.toString().trim() ?? '';
    final finishesAt = finishesAtRaw.isNotEmpty ? DateTime.tryParse(finishesAtRaw) : null;
    if (finishesAt != null) {
      final ref = (now ?? DateTime.now()).toUtc();
      final diff = finishesAt.toUtc().difference(ref);
      final rem = diff.isNegative ? Duration.zero : diff;
      return (remaining: rem, total: total > rem ? total : rem);
    }
  }
  if (state == 'paused') {
    final rem = parseTimerDuration(attrs['remaining']) ?? total;
    return (remaining: rem, total: total > rem ? total : rem);
  }
  return (remaining: total, total: total);
}

/// Capabilities sent by the Home Assistant integration for `timer.*` entities.
class TimerCapabilities {
  final Set<String> capabilities;

  const TimerCapabilities(this.capabilities);

  factory TimerCapabilities.fromHaEntity(HaEntityState ent) => TimerCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canStart => has('start');
  bool get canPause => has('pause');
  bool get canCancel => has('cancel');
  bool get canFinish => has('finish');
  bool get canChange => has('change');
  bool get hasAnyInteractive => canStart || canPause || canCancel || canFinish || canChange;
}

/// Action callbacks for [TimerCard] and [TimerControlPopup].
class TimerControls {
  final TimerCapabilities capabilities;
  final TimerControls Function(HaEntityState ent)? forEntity;
  final void Function({String? duration})? onStart;
  final VoidCallback? onPause;
  final VoidCallback? onCancel;
  final VoidCallback? onFinish;
  final void Function(String duration)? onChange;

  const TimerControls({
    required this.capabilities,
    this.forEntity,
    this.onStart,
    this.onPause,
    this.onCancel,
    this.onFinish,
    this.onChange,
  });

  factory TimerControls.forHaEntity(
    HaEntityState ent, {
    TimerCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? TimerCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'timer', service, data);
      }
    }

    return TimerControls(
      capabilities: caps,
      forEntity: (next) => TimerControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onStart: caps.canStart
          ? ({String? duration}) =>
              send('start', duration != null ? {'duration': duration} : const {})
          : null,
      onPause: caps.canPause ? () => send('pause') : null,
      onCancel: caps.canCancel ? () => send('cancel') : null,
      onFinish: caps.canFinish ? () => send('finish') : null,
      onChange: caps.canChange ? (duration) => send('change', {'duration': duration}) : null,
    );
  }
}

String timerStatusLabel(String state) {
  switch (state.trim().toLowerCase()) {
    case 'active':
      return t('timer.active');
    case 'paused':
      return t('timer.paused');
    case 'idle':
      return t('timer.idle');
    default:
      return state;
  }
}

Color timerStatusColor(String state) {
  switch (state.trim().toLowerCase()) {
    case 'active':
      return const Color(0xFF34D399);
    case 'paused':
      return const Color(0xFFFBBF24);
    default:
      return const Color(0xFF94A3B8);
  }
}

IconData timerStatusIcon(String state) {
  switch (state.trim().toLowerCase()) {
    case 'active':
      return Icons.timer_outlined;
    case 'paused':
      return Icons.pause_circle_outline;
    default:
      return Icons.hourglass_empty;
  }
}

/// Interactive popup for a controllable `timer` entity using [ControlPopupShell].
class TimerControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final TimerControls? controls;

  const TimerControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<TimerControlPopup> createState() => _TimerControlPopupState();
}

class _TimerControlPopupState extends State<TimerControlPopup> {
  Timer? _ticker;
  String _lastState = '';

  void _syncTicker(String state) {
    final active = state.trim().toLowerCase() == 'active';
    if (active && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!active && _ticker != null) {
      _ticker?.cancel();
      _ticker = null;
    }
    _lastState = state;
  }

  @override
  void initState() {
    super.initState();
    _syncTicker(widget.entity.state);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _ticker = null;
    super.dispose();
  }

  Color _colorOf(HaEntityState ent) =>
      widget.hasCustomAccent ? widget.accentColor : timerStatusColor(ent.state);

  @override
  Widget build(BuildContext context) {
    final bool readOnly = widget.controls == null;
    return ControlPopupShell(
      keyPrefix: 'timer',
      title: widget.title,
      fallbackTitle: t('name.timer'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: !readOnly,
      colorOf: _colorOf,
      pageCount: 1,
      pageBuilder: (page, ent, color, touch) {
        if (ent.state != _lastState) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _syncTicker(ent.state);
          });
        }
        final ctrls = widget.controls?.forEntity?.call(ent) ?? widget.controls;
        final state = ent.state.trim().toLowerCase();
        final durationAttr = ent.attributes['duration']?.toString() ?? '';

        return Column(
          children: [
            Expanded(
              child: Center(
                child: RepaintBoundary(
                  child: Builder(
                    builder: (context) {
                      final prog = computeTimerProgress(ent);
                      return FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            StatusIconAnimator(
                              motion: timerIconMotion(state),
                              child: LightIcon(
                                iconSvgPath: ent.iconSvg,
                                color: color,
                                size: 28,
                                fallbackIcon: timerStatusIcon(state),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              formatTimerCountdown(prog.remaining),
                              key: const Key('timer_popup_countdown'),
                              maxLines: 1,
                              style: TextStyle(
                                color: color,
                                fontSize: 36,
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              durationAttr.isNotEmpty && state != 'idle'
                                  ? '${timerStatusLabel(state)} · $durationAttr'
                                  : timerStatusLabel(state),
                              key: const Key('timer_popup_status'),
                              maxLines: 1,
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            if (!readOnly && ctrls != null) ..._buildActions(state, ent, ctrls, color, touch),
          ],
        );
      },
    );
  }

  List<Widget> _buildActions(String state, HaEntityState ent, TimerControls ctrls, Color color, VoidCallback touch) {
    if (state == 'active') {
      return [
        ButtonRow(
          children: [
            if (ctrls.onPause != null)
              BigButton(
                key: const Key('timer_btn_pause'),
                label: t('timer.pause'),
                icon: Icons.pause,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onPause!();
                },
              ),
            if (ctrls.onChange != null)
              ChoiceCell(
                key: const Key('timer_btn_minus_1m'),
                label: t('timer.minus_1m'),
                lit: false,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onChange!('-00:01:00');
                },
              ),
            if (ctrls.onChange != null)
              ChoiceCell(
                key: const Key('timer_btn_plus_1m'),
                label: t('timer.plus_1m'),
                lit: false,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onChange!('+00:01:00');
                },
              ),
          ],
        ),
        const SizedBox(height: 10),
        ButtonRow(
          children: [
            if (ctrls.onCancel != null)
              ChoiceCell(
                key: const Key('timer_btn_cancel'),
                label: t('timer.cancel'),
                icon: Icons.close,
                lit: false,
                color: const Color(0xFFFB7185),
                onTap: () {
                  touch();
                  ctrls.onCancel!();
                },
              ),
            if (ctrls.onFinish != null)
              ChoiceCell(
                key: const Key('timer_btn_finish'),
                label: t('timer.finish'),
                icon: Icons.check,
                lit: false,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onFinish!();
                },
              ),
          ],
        ),
      ];
    }

    if (state == 'paused') {
      return [
        ButtonRow(
          children: [
            if (ctrls.onStart != null)
              BigButton(
                key: const Key('timer_btn_resume'),
                label: t('timer.resume'),
                icon: Icons.play_arrow,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onStart!();
                },
              ),
            if (ctrls.onCancel != null)
              ChoiceCell(
                key: const Key('timer_btn_cancel'),
                label: t('timer.cancel'),
                icon: Icons.close,
                lit: false,
                color: const Color(0xFFFB7185),
                onTap: () {
                  touch();
                  ctrls.onCancel!();
                },
              ),
            if (ctrls.onFinish != null)
              ChoiceCell(
                key: const Key('timer_btn_finish'),
                label: t('timer.finish'),
                icon: Icons.check,
                lit: false,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onFinish!();
                },
              ),
          ],
        ),
        if (ctrls.onChange != null) ...[
          const SizedBox(height: 10),
          ButtonRow(
            children: [
              ChoiceCell(
                key: const Key('timer_btn_minus_1m'),
                label: t('timer.minus_1m'),
                lit: false,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onChange!('-00:01:00');
                },
              ),
              ChoiceCell(
                key: const Key('timer_btn_plus_1m'),
                label: t('timer.plus_1m'),
                lit: false,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onChange!('+00:01:00');
                },
              ),
            ],
          ),
        ],
      ];
    }

    // Idle (or unknown): Start with default duration + dynamic presets scaled to initial duration.
    final initial = parseTimerDuration(ent.attributes['duration']) ?? const Duration(minutes: 5);
    final presets = timerPresetsFor(initial);
    return [
      if (ctrls.onStart != null) ...[
        ButtonRow(
          children: [
            BigButton(
              key: const Key('timer_btn_start'),
              label: t('timer.start'),
              icon: Icons.play_arrow,
              color: color,
              onTap: () {
                touch();
                ctrls.onStart!();
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 44,
          child: Row(
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: ChoiceCell(
                    key: Key('timer_preset_${presets[i].$2}'),
                    label: presets[i].$1,
                    lit: false,
                    color: color,
                    onTap: () {
                      touch();
                      ctrls.onStart!(duration: presets[i].$2);
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 44,
          child: Row(
            children: [
              for (var i = 3; i < presets.length; i++) ...[
                if (i > 3) const SizedBox(width: 6),
                Expanded(
                  child: ChoiceCell(
                    key: Key('timer_preset_${presets[i].$2}'),
                    label: presets[i].$1,
                    lit: false,
                    color: color,
                    onTap: () {
                      touch();
                      ctrls.onStart!(duration: presets[i].$2);
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ];
  }
}

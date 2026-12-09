import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'marquee_text.dart';
import 'popup_controls.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';
import 'vacuum_widget.dart';

/// What a remote Home Assistant `vacuum` entity can do, from the capabilities the integration sends.
class VacuumCapabilities {
  final Set<String> capabilities;

  const VacuumCapabilities(this.capabilities);

  factory VacuumCapabilities.fromHaEntity(HaEntityState ent) => VacuumCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  /// A vacuum without `start` is started with `turn_on`, and stopped with `turn_off` when it has no `stop`.
  bool get canStart => has('start') || has('turn_on');
  bool get canPause => has('pause');
  bool get canStop => has('stop') || has('turn_off');
  bool get canDock => has('return_home');
  bool get canSetFanSpeed => has('fan_speed');
  bool get canLocate => has('locate');
  bool get canSpot => has('clean_spot');
  bool get canCleanAreas => has('clean_area');
  bool get hasAnyInteractive =>
      canStart || canPause || canStop || canDock || canSetFanSpeed || canLocate || canSpot || canCleanAreas;
}

/// Action callbacks for a controllable [VacuumCard] and [VacuumControlPopup].
class VacuumControls {
  final VacuumCapabilities capabilities;
  final VacuumControls Function(HaEntityState ent)? forEntity;
  final VoidCallback? onStart;
  final VoidCallback? onPause;
  final VoidCallback? onStop;
  final VoidCallback? onDock;
  final VoidCallback? onLocate;
  final VoidCallback? onSpot;
  final ValueChanged<String>? onSetFanSpeed;
  final ValueChanged<List<String>>? onCleanAreas;

  const VacuumControls({
    required this.capabilities,
    this.forEntity,
    this.onStart,
    this.onPause,
    this.onStop,
    this.onDock,
    this.onLocate,
    this.onSpot,
    this.onSetFanSpeed,
    this.onCleanAreas,
  });

  factory VacuumControls.forHaEntity(
    HaEntityState ent, {
    VacuumCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? VacuumCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'vacuum', service, data);
      }
    }

    return VacuumControls(
      capabilities: caps,
      forEntity: (next) => VacuumControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onStart: caps.canStart ? () => send(caps.has('start') ? 'start' : 'turn_on') : null,
      onPause: caps.canPause ? () => send('pause') : null,
      onStop: caps.canStop ? () => send(caps.has('stop') ? 'stop' : 'turn_off') : null,
      onDock: caps.canDock ? () => send('return_to_base') : null,
      onLocate: caps.canLocate ? () => send('locate') : null,
      onSpot: caps.canSpot ? () => send('clean_spot') : null,
      onSetFanSpeed: caps.canSetFanSpeed ? (s) => send('set_fan_speed', {'fan_speed': s}) : null,
      onCleanAreas: caps.canCleanAreas ? (ids) => send('clean_area', {'cleaning_area_id': ids}) : null,
    );
  }
}

bool vacuumIsCleaning(String state) => state.trim().toLowerCase() == 'cleaning';

/// The fan speeds the vacuum lists, empty when it lists none.
List<String> vacuumFanSpeeds(Map<String, dynamic> attrs) {
  final raw = attrs['fan_speed_list'];
  if (raw is! List) return const [];
  return [for (final m in raw) if (m is String && m.trim().isNotEmpty) m];
}

/// The Home Assistant areas the vacuum can clean (its rooms mapped to areas), as `(id, name)`; empty when it has none.
List<({String id, String name})> vacuumCleaningAreas(Map<String, dynamic> attrs) {
  final raw = attrs['cleaning_areas'];
  if (raw is! List) return const [];
  final out = <({String id, String name})>[];
  for (final a in raw) {
    if (a is! Map) continue;
    final id = a['id'];
    final name = a['name'];
    if (id is String && id.isNotEmpty && name is String && name.trim().isNotEmpty) out.add((id: id, name: name.trim()));
  }
  return out;
}

/// A fan speed as it is shown: uses Home Assistant's localized word from `attrs['fan_speed_labels']` when
/// available, otherwise formats the raw key (`high` is `High`, `auto_clean` is `Auto clean`).
String vacuumFanSpeedLabel(String raw, [Map<String, dynamic>? attrs]) {
  final labels = attrs?['fan_speed_labels'];
  if (labels is Map) {
    final word = labels[raw];
    if (word is String && word.trim().isNotEmpty) return word.trim();
  }
  final p = raw.trim().replaceAll('_', ' ');
  if (p.isEmpty) return p;
  return p == p.toLowerCase() ? p[0].toUpperCase() + p.substring(1) : p;
}

/// The `status` and `error` text a vacuum sends when it differs from its state, as lines of text.
List<String> vacuumStatusLines(String state, Map<String, dynamic> attrs) {
  final out = <String>[];
  for (final key in ['status', 'error']) {
    final v = (attrs[key] ?? '').toString().trim();
    if (v.isNotEmpty && v.toLowerCase() != state.trim().toLowerCase() && !out.contains(v)) out.add(v);
  }
  return out;
}

enum _Page { controls, areas, fan, tools, info }

/// Popup for a controllable vacuum. Page 1 is the state and what to do now: one big button that is Pause while it cleans
/// and Start (Resume when paused) otherwise, and under it Dock and Stop. Then, each only when the vacuum has it: the
/// areas it can clean (a list that scrolls vertically, tick some and press Clean), the fan speeds (a list that scrolls
/// vertically), Locate and Spot clean, and the details a vacuum reports (area, time, room, filter).
class VacuumControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final VacuumControls controls;

  const VacuumControlPopup({
    Key? key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.controls,
    this.entityListenable,
  }) : super(key: key);

  @override
  State<VacuumControlPopup> createState() => _VacuumControlPopupState();
}

class _VacuumControlPopupState extends State<VacuumControlPopup> {
  late final VacuumCapabilities _caps;
  late final List<_Page> _order;
  VoidCallback _touch = () {};
  final Set<String> _selectedAreas = {}; // ticked on the Areas page; gone when the popup closes

  @override
  void initState() {
    super.initState();
    _caps = widget.controls.capabilities;
    final attrs = widget.entity.attributes;
    final speeds = _caps.canSetFanSpeed ? vacuumFanSpeeds(attrs).length : 0;
    final tools = (_caps.canLocate ? 1 : 0) + (_caps.canSpot ? 1 : 0);
    final areas = _caps.canCleanAreas ? vacuumCleaningAreas(attrs).length : 0;
    _order = [
      _Page.controls,
      if (areas > 0) _Page.areas,
      if (speeds > 0) _Page.fan,
      if (tools > 0) _Page.tools,
      if (vacuumExtraAttributes(attrs).isNotEmpty) _Page.info,
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'vacuum',
      title: widget.title,
      fallbackTitle: t('name.vacuum'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => widget.hasCustomAccent ? widget.accentColor : vacuumStatusColor(ent.state),
      pageCount: _order.length,
      pageBuilder: (i, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        switch (_order[i]) {
          case _Page.controls:
            return _controlsPage(ent, ctrl, color);
          case _Page.areas:
            return _areasPage(ent, ctrl, color);
          case _Page.fan:
            return _fanPage(ent, ctrl, color);
          case _Page.tools:
            return _toolsPage(ent, ctrl, color);
          case _Page.info:
            return _infoPage(ent, color);
        }
      },
    );
  }

  bool _unavailable(String state) {
    final s = state.trim().toLowerCase();
    return s.isEmpty || s == 'unknown' || s == 'unavailable';
  }

  VoidCallback? _tap(HaEntityState ent, VoidCallback? action) {
    if (action == null || _unavailable(ent.state)) return null;
    return () {
      _touch();
      action();
    };
  }

  Widget _controlsPage(HaEntityState ent, VacuumControls ctrl, Color color) {
    final state = ent.state;
    final s = state.trim().toLowerCase();
    final cleaning = vacuumIsCleaning(state);
    final lines = vacuumStatusLines(state, ent.attributes);

    // The primary action follows the state: Pause while it cleans (Stop when it cannot pause), Start otherwise (Resume
    // when it is paused).
    String label;
    IconData icon;
    VoidCallback? action;
    if (cleaning) {
      if (ctrl.onPause != null) {
        label = t('vacuum.pause');
        icon = Icons.pause;
        action = ctrl.onPause;
      } else {
        label = t('vacuum.stop');
        icon = Icons.stop;
        action = ctrl.onStop;
      }
    } else {
      label = s == 'paused' ? t('vacuum.resume') : t('vacuum.start');
      icon = Icons.play_arrow;
      action = ctrl.onStart;
    }
    final hasPrimary = cleaning ? (ctrl.onPause != null || ctrl.onStop != null) : ctrl.onStart != null;
    final canStopToo = !cleaning || ctrl.onPause != null; // Stop is its own button unless it is the primary one
    final secondary = <Widget>[
      if (ctrl.onDock != null)
        ChoiceCell(
          key: const Key('vacuum_popup_dock'),
          label: t('vacuum.dock'),
          icon: Icons.home,
          lit: s == 'returning',
          color: color,
          // Nowhere to go when it is already docked or on its way.
          onTap: (s == 'docked' || s == 'returning') ? null : _tap(ent, ctrl.onDock),
        ),
      if (ctrl.onStop != null && canStopToo)
        ChoiceCell(
          key: const Key('vacuum_popup_stop'),
          label: t('vacuum.stop'),
          icon: Icons.stop,
          lit: false,
          color: color,
          // Nothing to stop while it sits docked.
          onTap: (s == 'docked') ? null : _tap(ent, ctrl.onStop),
        ),
    ];

    return Column(
      children: [
        Row(
          children: [
            StatusIconAnimator(
              motion: vacuumIconMotion(state),
              child: LightIcon(
                key: const Key('vacuum_popup_icon'),
                iconSvgPath: ent.iconSvg,
                fallbackIcon: vacuumStatusIcon(state),
                color: color,
                size: 34,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MarqueeText(
                    key: const Key('vacuum_popup_state'),
                    text: vacuumStatusLabel(state, ent.labels),
                    maxShrinkFactor: 0.8,
                    style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  if (lines.isNotEmpty)
                    Text(
                      lines.first,
                      key: const Key('vacuum_popup_status_line'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: hasPrimary
              ? BigButton(
                  key: const Key('vacuum_popup_primary'),
                  label: label,
                  icon: icon,
                  color: color,
                  onTap: _tap(ent, action),
                )
              : const SizedBox.shrink(),
        ),
        if (secondary.isNotEmpty) ...[const SizedBox(height: 8), ButtonRow(children: secondary)],
      ],
    );
  }

  /// The areas the vacuum can clean: a list that scrolls vertically, one button each, ticked or not, and a Clean button
  /// pinned under it that stays dimmed until at least one is ticked. Pressing it sends the ticked areas, in the list's
  /// order, and clears the ticks.
  Widget _areasPage(HaEntityState ent, VacuumControls ctrl, Color color) {
    final areas = vacuumCleaningAreas(ent.attributes);
    final ids = {for (final a in areas) a.id};
    _selectedAreas.removeWhere((id) => !ids.contains(id)); // an area that went away cannot stay ticked
    final ticked = [for (final a in areas) if (_selectedAreas.contains(a.id)) a.id];
    return Column(
      children: [
        Text(t('vacuum.areas'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Expanded(
          child: CellList(
            keyName: 'vacuum_popup_areas',
            cells: [
              for (var i = 0; i < areas.length; i++)
                ChoiceCell(
                  key: Key('vacuum_popup_area_$i'),
                  scrollLabel: true,
                  label: areas[i].name,
                  icon: _selectedAreas.contains(areas[i].id) ? Icons.check_box : Icons.check_box_outline_blank,
                  lit: _selectedAreas.contains(areas[i].id),
                  color: color,
                  onTap: _unavailable(ent.state)
                      ? null
                      : () {
                          _touch();
                          setState(() {
                            if (!_selectedAreas.remove(areas[i].id)) _selectedAreas.add(areas[i].id);
                          });
                        },
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        ButtonRow(
          children: [
            ChoiceCell(
              key: const Key('vacuum_popup_clean_areas'),
              wrapLabel: true,
              // One area is named (`Clean Kitchen`); several are `Clean multiple areas`. A long text goes onto a second line.
              label: ticked.isEmpty
                  ? t('vacuum.select_areas')
                  : (ticked.length == 1
                      ? t('vacuum.clean_named', {'names': areas.firstWhere((a) => a.id == ticked.first).name})
                      : t('vacuum.clean_multiple')),
              icon: Icons.play_arrow,
              lit: ticked.isNotEmpty,
              color: color,
              onTap: (ticked.isEmpty || ctrl.onCleanAreas == null)
                  ? null
                  : _tap(ent, () {
                      ctrl.onCleanAreas!(ticked);
                      setState(_selectedAreas.clear);
                    }),
            ),
          ],
        ),
      ],
    );
  }

  /// The fan speeds, one choice (the current one lit): a list that scrolls vertically, as many as the vacuum has.
  Widget _fanPage(HaEntityState ent, VacuumControls ctrl, Color color) {
    final attrs = ent.attributes;
    final list = orderChoices(vacuumFanSpeeds(attrs), levels: true); // highest first, off last
    final active = (attrs['fan_speed'] ?? '').toString();
    return Column(
      children: [
        Text(t('vacuum.fan_speed'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Expanded(
          child: CellList(
            keyName: 'vacuum_popup_fan',
            cells: [
              for (var i = 0; i < list.length; i++)
                ChoiceCell(
                  key: Key('vacuum_popup_fan_$i'),
                  scrollLabel: true,
                  label: vacuumFanSpeedLabel(list[i], attrs),
                  icon: Icons.air,
                  lit: list[i] == active,
                  color: color,
                  onTap: ctrl.onSetFanSpeed == null ? null : _tap(ent, () => ctrl.onSetFanSpeed!(list[i])),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Locate and Spot clean, the one-shot tools.
  Widget _toolsPage(HaEntityState ent, VacuumControls ctrl, Color color) {
    return Column(
      children: [
        Text(t('vacuum.tools'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Expanded(
          child: CellList(
            keyName: 'vacuum_popup_tools',
            cells: [
              if (ctrl.onLocate != null)
                ChoiceCell(
                  key: const Key('vacuum_popup_locate'),
                  label: t('vacuum.locate'),
                  icon: Icons.volume_up,
                  lit: false,
                  color: color,
                  onTap: _tap(ent, ctrl.onLocate),
                ),
              if (ctrl.onSpot != null)
                ChoiceCell(
                  key: const Key('vacuum_popup_spot'),
                  label: t('vacuum.spot'),
                  icon: Icons.my_location,
                  lit: false,
                  color: color,
                  onTap: _tap(ent, ctrl.onSpot),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _infoPage(HaEntityState ent, Color color) {
    final details = vacuumExtraAttributes(ent.attributes);
    return Column(
      children: [
        Text(t('vacuum.details'), style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        for (final d in details.take(7))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                // What does not fit scrolls, so a long label or value can always be read in full.
                Flexible(
                  flex: 3,
                  child: MarqueeText(
                    text: d.key,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: MarqueeText(
                    key: Key('vacuum_popup_${d.key.toLowerCase().replaceAll(' ', '_')}'),
                    text: d.value,
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

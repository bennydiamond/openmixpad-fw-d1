import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'marquee_text.dart';
import 'popup_controls.dart';
import 'status_icon_animator.dart';
import 'svg_icon.dart';

// ---------------------------------------------------------------------------
// Siren
// ---------------------------------------------------------------------------

class SirenCapabilities {
  final Set<String> capabilities;

  const SirenCapabilities(this.capabilities);

  factory SirenCapabilities.fromHaEntity(HaEntityState ent) => SirenCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canTurnOn => has('turn_on');
  bool get canTurnOff => has('turn_off');
  bool get canTones => has('tones');
  bool get canVolumeSet => has('volume_set');
  bool get canDuration => has('duration');
  bool get hasAnyInteractive => canTurnOn || canTurnOff;
  bool get hasVolOrDur => canVolumeSet || canDuration;
  bool get hasOptions => hasVolOrDur || canTones;
}

class SirenControls {
  final SirenCapabilities capabilities;
  final SirenControls Function(HaEntityState ent)? forEntity;
  final void Function({String? tone, double? volumeLevel, int? duration})? onTurnOn;
  final VoidCallback? onTurnOff;

  const SirenControls({
    required this.capabilities,
    this.forEntity,
    this.onTurnOn,
    this.onTurnOff,
  });

  factory SirenControls.forHaEntity(
    HaEntityState ent, {
    SirenCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? SirenCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'siren', service, data);
      }
    }

    return SirenControls(
      capabilities: caps,
      forEntity: (next) => SirenControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onTurnOn: caps.canTurnOn
          ? ({String? tone, double? volumeLevel, int? duration}) {
              final data = <String, dynamic>{
                if (tone != null && tone.isNotEmpty) 'tone': tone,
                if (volumeLevel != null) 'volume_level': volumeLevel,
                if (duration != null) 'duration': duration,
              };
              send('turn_on', data);
            }
          : null,
      onTurnOff: caps.canTurnOff ? () => send('turn_off') : null,
    );
  }
}

class SirenControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final SirenControls controls;

  const SirenControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.controls,
    this.hasCustomAccent = false,
    this.entityListenable,
  });

  @override
  State<SirenControlPopup> createState() => _SirenControlPopupState();
}

class _SirenControlPopupState extends State<SirenControlPopup> {
  String? _selectedTone;
  double _volumeLevel = 1.0;
  int _durationSecs = 15;

  @override
  Widget build(BuildContext context) {
    final caps = widget.controls.capabilities;
    final bool hasVolOrDur = caps.hasVolOrDur;
    final bool hasTones = caps.canTones;
    final int pageCount = 1 + (hasVolOrDur ? 1 : 0) + (hasTones ? 1 : 0);

    return ControlPopupShell(
      keyPrefix: 'siren',
      title: widget.title,
      fallbackTitle: t('name.siren'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: true,
      colorOf: (ent) => widget.hasCustomAccent
          ? widget.accentColor
          : (ent.state.trim().toLowerCase() == 'on' ? const Color(0xFFFB7185) : const Color(0xFF34D399)),
      pageCount: pageCount,
      pageBuilder: (page, ent, color, touch) {
        final ctrls = widget.controls.forEntity?.call(ent) ?? widget.controls;
        if (page == 1 && hasVolOrDur) {
          return _buildVolDurPage(color, touch);
        }
        if ((page == 2 && hasVolOrDur && hasTones) || (page == 1 && !hasVolOrDur && hasTones)) {
          return _buildTonePage(ent, color, touch);
        }
        final isOn = ent.state.trim().toLowerCase() == 'on';
        return Column(
          children: [
            Row(
              children: [
                StatusIconAnimator(
                  motion: isOn ? IconMotion.alert : null,
                  child: LightIcon(
                    iconSvgPath: ent.iconSvg,
                    color: color,
                    size: 32,
                    fallbackIcon: isOn ? Icons.campaign : Icons.notifications_off_outlined,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MarqueeText(
                        key: const Key('siren_popup_state'),
                        text: isOn ? t('siren.sounding') : t('siren.silent'),
                        maxShrinkFactor: 0.8,
                        style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                      if (!isOn && _selectedTone != null)
                        Text(
                          _selectedTone!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white60, fontSize: 11),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: isOn && ctrls.onTurnOff != null
                  ? BigButton(
                      key: const Key('siren_btn_silence'),
                      label: t('siren.silence'),
                      icon: Icons.volume_off,
                      color: const Color(0xFFFB7185),
                      onTap: () {
                        touch();
                        ctrls.onTurnOff!();
                      },
                    )
                  : (ctrls.onTurnOn != null
                      ? HoldConfirmButton(
                          key: const Key('siren_btn_sound'),
                          color: color,
                          icon: Icons.campaign,
                          label: t('siren.hold_to_sound'),
                          hint: t('siren.hold_to_sound'),
                          onTouch: touch,
                          onConfirm: () => ctrls.onTurnOn!(
                            tone: ctrls.capabilities.canTones ? _selectedTone : null,
                            volumeLevel: ctrls.capabilities.canVolumeSet ? _volumeLevel : null,
                            duration: ctrls.capabilities.canDuration ? _durationSecs : null,
                          ),
                        )
                      : const SizedBox.shrink()),
            ),
          ],
        );
      },
    );
  }

  Widget _buildVolDurPage(Color color, VoidCallback touch) {
    final caps = widget.controls.capabilities;
    final pct = (_volumeLevel * 100).round();

    return Column(
      children: [
        if (caps.canVolumeSet) ...[
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              t('siren.volume', {'pct': '$pct'}),
              key: const Key('siren_vol_label'),
              maxLines: 1,
              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            flex: 5,
            child: Row(
              children: [
                Expanded(
                  child: _VolumeStepBox(
                    key: const Key('siren_vol_down'),
                    icon: Icons.remove,
                    enabled: _volumeLevel > 0.0,
                    color: color,
                    onTap: () {
                      touch();
                      setState(() => _volumeLevel = (_volumeLevel - 0.1).clamp(0.0, 1.0));
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _VolumeStepBox(
                    key: const Key('siren_vol_up'),
                    icon: Icons.add,
                    enabled: _volumeLevel < 1.0,
                    color: color,
                    onTap: () {
                      touch();
                      setState(() => _volumeLevel = (_volumeLevel + 0.1).clamp(0.0, 1.0));
                    },
                  ),
                ),
              ],
            ),
          ),
          if (caps.canDuration) ...[
            const SizedBox(height: 10),
            const Divider(height: 1, thickness: 1, color: Colors.white12),
            const SizedBox(height: 10),
          ],
        ],
        if (caps.canDuration) ...[
          Expanded(
            flex: 4,
            child: Row(
              children: [
                for (final (i, secs) in [5, 15].indexed) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceCell(
                      key: Key('siren_dur_$secs'),
                      label: t('timer.unit_s', {'n': '$secs'}),
                      lit: _durationSecs == secs,
                      color: color,
                      onTap: () {
                        touch();
                        setState(() => _durationSecs = secs);
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            flex: 4,
            child: Row(
              children: [
                for (final (i, secs) in [30, 60].indexed) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceCell(
                      key: Key('siren_dur_$secs'),
                      label: t('timer.unit_s', {'n': '$secs'}),
                      lit: _durationSecs == secs,
                      color: color,
                      onTap: () {
                        touch();
                        setState(() => _durationSecs = secs);
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTonePage(HaEntityState ent, Color color, VoidCallback touch) {
    final rawTones = ent.attributes['available_tones'];
    final tones = rawTones is List ? rawTones.map((e) => e.toString()).where((s) => s.isNotEmpty).toList() : <String>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t('siren.tone'),
          style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: CellList(
            keyName: 'siren_tone',
            cells: [
              for (final tone in tones)
                ChoiceCell(
                  label: tone,
                  lit: _selectedTone == tone,
                  color: color,
                  onTap: () {
                    touch();
                    setState(() => _selectedTone = tone);
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VolumeStepBox extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final Color color;
  final VoidCallback onTap;

  const _VolumeStepBox({
    super.key,
    required this.icon,
    required this.enabled,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return PressFeedback(
      onTap: enabled ? onTap : null,
      builder: (_, pressed) => Container(
        decoration: BoxDecoration(
          color: enabled
              ? color.withValues(alpha: pressed ? 0.34 : 0.20)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: enabled ? color.withValues(alpha: pressed ? 0.90 : 0.70) : Colors.white.withValues(alpha: 0.14),
            width: enabled ? 1.5 : 1.0,
          ),
        ),
        alignment: Alignment.center,
        child: Icon(icon, color: enabled ? Colors.white : Colors.white30, size: 28),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Remote
// ---------------------------------------------------------------------------

class RemoteCapabilities {
  final Set<String> capabilities;

  const RemoteCapabilities(this.capabilities);

  factory RemoteCapabilities.fromHaEntity(HaEntityState ent) => RemoteCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canOnOff => has('on_off');
  bool get canActivity => has('activity');
  bool get hasAnyInteractive => canOnOff || canActivity;
}

class RemoteControls {
  final RemoteCapabilities capabilities;
  final RemoteControls Function(HaEntityState ent)? forEntity;
  final void Function({String? activity})? onTurnOn;
  final VoidCallback? onTurnOff;
  final VoidCallback? onToggle;

  const RemoteControls({
    required this.capabilities,
    this.forEntity,
    this.onTurnOn,
    this.onTurnOff,
    this.onToggle,
  });

  factory RemoteControls.forHaEntity(
    HaEntityState ent, {
    RemoteCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? RemoteCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'remote', service, data);
      }
    }

    return RemoteControls(
      capabilities: caps,
      forEntity: (next) => RemoteControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onTurnOn: caps.canOnOff || caps.canActivity
          ? ({String? activity}) =>
              send('turn_on', activity != null && activity.isNotEmpty ? {'activity': activity} : const {})
          : null,
      onTurnOff: caps.canOnOff ? () => send('turn_off') : null,
      onToggle: caps.canOnOff ? () => send('toggle') : null,
    );
  }
}

class RemoteControlPopup extends StatelessWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final RemoteControls controls;

  const RemoteControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.controls,
    this.hasCustomAccent = false,
    this.entityListenable,
  });

  @override
  Widget build(BuildContext context) {
    final rawList = entity.attributes['activity_list'];
    final hasActivities = controls.capabilities.canActivity &&
        rawList is List &&
        rawList.any((e) => e.toString().isNotEmpty);

    return ControlPopupShell(
      keyPrefix: 'remote',
      title: title,
      fallbackTitle: t('name.remote'),
      entity: entity,
      entityListenable: entityListenable,
      watchControl: true,
      colorOf: (ent) {
        if (hasCustomAccent) return accentColor;
        final running = ent.state.trim().toLowerCase() == 'on' &&
            (ent.attributes['current_activity'] ?? '').toString().trim().toLowerCase() != 'poweroff';
        return running ? const Color(0xFF38BDF8) : const Color(0xFF64748B);
      },
      pageCount: hasActivities ? 2 : 1,
      pageBuilder: (page, ent, color, touch) {
        final ctrls = controls.forEntity?.call(ent) ?? controls;
        final isOn = ent.state.trim().toLowerCase() == 'on';
        final assumed = ent.attributes['assumed_state'] == true;
        final currentActivity = ent.attributes['current_activity']?.toString().trim() ?? '';
        final entRawList = ent.attributes['activity_list'];
        final activities = entRawList is List
            ? entRawList.map((e) => e.toString()).where((s) => s.isNotEmpty).toList()
            : <String>[];

        if (page == 1 && hasActivities) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t('remote.activities'),
                style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: CellList(
                  keyName: 'remote_activity',
                  cells: [
                    for (final act in activities)
                      ChoiceCell(
                        label: act,
                        lit: currentActivity == act,
                        color: color,
                        onTap: () {
                          touch();
                          ctrls.onTurnOn?.call(activity: act);
                        },
                      ),
                  ],
                ),
              ),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                LightIcon(
                  iconSvgPath: ent.iconSvg,
                  color: color,
                  size: 32,
                  fallbackIcon: Icons.settings_remote,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MarqueeText(
                        key: const Key('remote_popup_state'),
                        text: isOn ? t('state.on') : t('state.off'),
                        maxShrinkFactor: 0.8,
                        style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                      if (currentActivity.isNotEmpty)
                        Text(
                          currentActivity,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white60, fontSize: 12),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (assumed) ...[
              Expanded(
                child: BigButton(
                  key: const Key('remote_btn_turn_on'),
                  label: t('water_heater.turn_on'),
                  icon: Icons.power_settings_new,
                  color: color,
                  lit: false,
                  onTap: () {
                    touch();
                    ctrls.onTurnOn?.call();
                  },
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: BigButton(
                  key: const Key('remote_btn_turn_off'),
                  label: t('water_heater.turn_off'),
                  icon: Icons.power_off_outlined,
                  color: color,
                  lit: false,
                  onTap: () {
                    touch();
                    ctrls.onTurnOff?.call();
                  },
                ),
              ),
            ] else
              Expanded(
                child: BigButton(
                  key: const Key('remote_btn_power'),
                  label: t('remote.power'),
                  icon: Icons.power_settings_new,
                  color: color,
                  lit: isOn,
                  onTap: () {
                    touch();
                    if (isOn) {
                      ctrls.onTurnOff?.call();
                    } else {
                      ctrls.onTurnOn?.call();
                    }
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Update
// ---------------------------------------------------------------------------

class UpdateCapabilities {
  final Set<String> capabilities;

  const UpdateCapabilities(this.capabilities);

  factory UpdateCapabilities.fromHaEntity(HaEntityState ent) => UpdateCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canInstall => has('install');
  bool get canBackup => has('backup');
  bool get canSkip => has('skip');
  bool get hasAnyInteractive => canInstall || canSkip;
}

class UpdateControls {
  final UpdateCapabilities capabilities;
  final UpdateControls Function(HaEntityState ent)? forEntity;
  final void Function({bool? backup})? onInstall;
  final VoidCallback? onSkip;
  final VoidCallback? onClearSkipped;

  const UpdateControls({
    required this.capabilities,
    this.forEntity,
    this.onInstall,
    this.onSkip,
    this.onClearSkipped,
  });

  factory UpdateControls.forHaEntity(
    HaEntityState ent, {
    UpdateCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? UpdateCapabilities.fromHaEntity(ent);
    void send(String service, [Map<String, dynamic> data = const {}]) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'update', service, data);
      }
    }

    return UpdateControls(
      capabilities: caps,
      forEntity: (next) => UpdateControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onInstall: caps.canInstall
          ? ({bool? backup}) => send('install', (caps.canBackup && backup != null) ? {'backup': backup} : const {})
          : null,
      onSkip: caps.canSkip ? () => send('skip') : null,
      onClearSkipped: caps.canSkip ? () => send('clear_skipped') : null,
    );
  }
}

class UpdateControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final UpdateControls controls;

  const UpdateControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.controls,
    this.hasCustomAccent = false,
    this.entityListenable,
  });

  @override
  State<UpdateControlPopup> createState() => _UpdateControlPopupState();
}

class _UpdateControlPopupState extends State<UpdateControlPopup> {
  bool _confirming = false;
  bool _backup = true;

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'update',
      title: widget.title,
      fallbackTitle: t('name.update'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: true,
      colorOf: (ent) {
        if (widget.hasCustomAccent) return widget.accentColor;
        if (ent.attributes['in_progress'] == true) return const Color(0xFF38BDF8);
        return ent.state.trim().toLowerCase() == 'on' ? const Color(0xFFFF9500) : const Color(0xFF34D399);
      },
      pageCount: 1,
      pageBuilder: (page, ent, color, touch) {
        final ctrls = widget.controls.forEntity?.call(ent) ?? widget.controls;
        final isOn = ent.state.trim().toLowerCase() == 'on';
        final inProgress = ent.attributes['in_progress'] == true;
        final pct = ent.attributes['update_percentage'];
        final installed = ent.attributes['installed_version']?.toString().trim() ?? '';
        final latest = ent.attributes['latest_version']?.toString().trim() ?? '';
        final skipped = ent.attributes['skipped_version']?.toString().trim() ?? '';
        final subTitle = ent.attributes['title']?.toString().trim() ?? '';

        final String statusText;
        if (inProgress) {
          statusText = pct is num ? t('sensor.installing_pct', {'pct': '${pct.round()}'}) : t('sensor.installing');
        } else if (isOn) {
          statusText = t('sensor.update_available');
        } else {
          statusText = t('sensor.up_to_date');
        }

        final String versions = (installed.isNotEmpty && latest.isNotEmpty && installed != latest)
            ? '$installed → $latest'
            : (installed.isNotEmpty ? installed : latest);

        return Column(
          children: [
            Expanded(
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      StatusIconAnimator(
                        motion: inProgress ? IconMotion.spin : null,
                        child: LightIcon(
                          iconSvgPath: ent.iconSvg,
                          color: color,
                          size: 32,
                          fallbackIcon: inProgress
                              ? Icons.downloading
                              : (isOn ? Icons.system_update : Icons.check_circle_outline),
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (subTitle.isNotEmpty)
                        Text(
                          subTitle,
                          maxLines: 1,
                          style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
                        ),
                      Text(
                        statusText,
                        key: const Key('update_popup_status'),
                        maxLines: 1,
                        style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                      if (versions.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          versions,
                          key: const Key('update_popup_versions'),
                          maxLines: 1,
                          style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w500),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (!inProgress) ..._buildActions(isOn, latest, skipped, ctrls, color, touch),
          ],
        );
      },
    );
  }

  List<Widget> _buildActions(
    bool isOn,
    String latest,
    String skipped,
    UpdateControls ctrls,
    Color color,
    VoidCallback touch,
  ) {
    if (_confirming && isOn && ctrls.onInstall != null) {
      return [
        Text(
          t('update.confirm_install', {'version': latest.isNotEmpty ? latest : t('name.update')}),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        if (ctrls.capabilities.canBackup) ...[
          SizedBox(
            height: 44,
            child: ChoiceCell(
              key: const Key('update_btn_backup'),
              label: t('update.backup'),
              icon: _backup ? Icons.check_box : Icons.check_box_outline_blank,
              lit: _backup,
              color: color,
              onTap: () {
                touch();
                setState(() => _backup = !_backup);
              },
            ),
          ),
          const SizedBox(height: 8),
        ],
        ButtonRow(
          children: [
            ChoiceCell(
              key: const Key('update_btn_cancel'),
              label: t('update.cancel'),
              lit: false,
              color: Colors.white54,
              onTap: () {
                touch();
                setState(() => _confirming = false);
              },
            ),
            BigButton(
              key: const Key('update_btn_confirm'),
              label: t('update.confirm'),
              icon: Icons.check,
              color: color,
              onTap: () {
                touch();
                setState(() => _confirming = false);
                ctrls.onInstall!(backup: ctrls.capabilities.canBackup ? _backup : null);
              },
            ),
          ],
        ),
      ];
    }

    if (isOn) {
      return [
        ButtonRow(
          children: [
            if (ctrls.onInstall != null)
              BigButton(
                key: const Key('update_btn_install'),
                label: t('update.install'),
                icon: Icons.download,
                color: color,
                onTap: () {
                  touch();
                  setState(() => _confirming = true);
                },
              ),
            if (ctrls.onSkip != null)
              ChoiceCell(
                key: const Key('update_btn_skip'),
                label: t('update.skip'),
                lit: false,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onSkip!();
                },
              ),
          ],
        ),
      ];
    }

    if (skipped.isNotEmpty && ctrls.onClearSkipped != null) {
      return [
        ButtonRow(
          children: [
            BigButton(
              key: const Key('update_btn_clear_skipped'),
              label: t('update.clear_skipped'),
              icon: Icons.restore,
              color: color,
              onTap: () {
                touch();
                ctrls.onClearSkipped!();
              },
            ),
          ],
        ),
      ];
    }

    return const [];
  }
}

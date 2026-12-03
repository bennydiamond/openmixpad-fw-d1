import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'dimmer_slider.dart';
import 'popup_controls.dart';

// ---------------------------------------------------------------------------
// Number / Input Number
// ---------------------------------------------------------------------------

class NumberControls {
  final void Function(double value) onSetValue;
  final NumberControls Function(HaEntityState ent)? forEntity;

  const NumberControls({required this.onSetValue, this.forEntity});

  factory NumberControls.forHaEntity(
    HaEntityState ent, {
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final domain = ent.entityId.split('.').first;
    void send(double value) {
      if (dispatch != null) {
        dispatch('set_value', {'value': value});
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, domain, 'set_value', {'value': value});
      }
    }

    return NumberControls(
      onSetValue: send,
      forEntity: (next) => NumberControls.forHaEntity(next, dispatch: dispatch),
    );
  }
}

class NumberControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final NumberControls controls;

  const NumberControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<NumberControlPopup> createState() => _NumberControlPopupState();
}

class _NumberControlPopupState extends State<NumberControlPopup> {
  double? _pendingValue;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  double _snap(double raw, double min, double max, double step) {
    final clamped = raw.clamp(min, max);
    if (step <= 0) return clamped;
    final steps = ((clamped - min) / step).round();
    final snapped = (min + steps * step).clamp(min, max);
    return double.parse(snapped.toStringAsFixed(6));
  }

  String _formatVal(double v, double step) {
    if (step >= 1 && (v - v.roundToDouble()).abs() < 1e-6) {
      return '${v.round()}';
    }
    final s = v.toStringAsFixed(step < 0.1 ? 2 : 1);
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  void _scheduleCommit(double value, NumberControls ctrls) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      ctrls.onSetValue(value);
      setState(() => _pendingValue = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'number',
      title: widget.title,
      fallbackTitle: t('name.number'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: true,
      colorOf: (_) => widget.accentColor,
      pageCount: 1,
      pageBuilder: (page, ent, color, touch) {
        final ctrls = widget.controls.forEntity?.call(ent) ?? widget.controls;
        final double min = (ent.attributes['min'] as num?)?.toDouble() ?? 0.0;
        final double max = (ent.attributes['max'] as num?)?.toDouble() ?? 100.0;
        final double step = (ent.attributes['step'] as num?)?.toDouble() ?? 1.0;
        final String mode = ent.attributes['mode']?.toString().trim().toLowerCase() ?? 'auto';
        final String unit = ent.unit.trim();
        final double entityVal = double.tryParse(ent.state.trim()) ?? min;
        final double current = (_pendingValue ?? entityVal).clamp(min, max);
        final bool useSlider = mode == 'slider' && max > min && ((max - min) / (step > 0 ? step : 1)) >= 5;

        return Column(
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                unit.isNotEmpty ? '${_formatVal(current, step)} $unit' : _formatVal(current, step),
                key: const Key('number_popup_value'),
                maxLines: 1,
                style: TextStyle(
                  color: color,
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Text(
              t('counter.bounds', {'min': _formatVal(min, step), 'max': _formatVal(max, step)}),
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
            const SizedBox(height: 8),
            if (useSlider)
              Expanded(
                child: Center(
                  child: SizedBox(
                    width: 68,
                    child: VerticalDimmerSlider(
                      key: const Key('number_popup_slider'),
                      value: max > min ? ((current - min) / (max - min)).clamp(0.0, 1.0) : 0.0,
                      accentColor: color,
                      onChanged: (norm) {
                        touch();
                        setState(() => _pendingValue = _snap(min + norm * (max - min), min, max, step));
                      },
                      onChangeEnd: (norm) {
                        touch();
                        _debounce?.cancel();
                        final snapped = _snap(min + norm * (max - min), min, max, step);
                        setState(() => _pendingValue = null);
                        ctrls.onSetValue(snapped);
                      },
                    ),
                  ),
                ),
              )
            else
              const Spacer(),
            const SizedBox(height: 8),
            ButtonRow(
              children: [
                BigButton(
                  key: const Key('number_btn_dec'),
                  label: '-${_formatVal(step, step)}',
                  icon: Icons.remove,
                  color: color,
                  lit: current > min,
                  onTap: current <= min
                      ? null
                      : () {
                          touch();
                          final next = _snap(current - step, min, max, step);
                          setState(() => _pendingValue = next);
                          _scheduleCommit(next, ctrls);
                        },
                ),
                BigButton(
                  key: const Key('number_btn_inc'),
                  label: '+${_formatVal(step, step)}',
                  icon: Icons.add,
                  color: color,
                  lit: current < max,
                  onTap: current >= max
                      ? null
                      : () {
                          touch();
                          final next = _snap(current + step, min, max, step);
                          setState(() => _pendingValue = next);
                          _scheduleCommit(next, ctrls);
                        },
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Select / Input Select
// ---------------------------------------------------------------------------

class SelectControls {
  final void Function(String option) onSelectOption;
  final SelectControls Function(HaEntityState ent)? forEntity;

  const SelectControls({required this.onSelectOption, this.forEntity});

  factory SelectControls.forHaEntity(
    HaEntityState ent, {
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final domain = ent.entityId.split('.').first;
    void send(String option) {
      if (dispatch != null) {
        dispatch('select_option', {'option': option});
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, domain, 'select_option', {'option': option});
      }
    }

    return SelectControls(
      onSelectOption: send,
      forEntity: (next) => SelectControls.forHaEntity(next, dispatch: dispatch),
    );
  }
}

class SelectControlPopup extends StatelessWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final SelectControls controls;

  const SelectControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.controls,
    this.entityListenable,
  });

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'select',
      title: title,
      fallbackTitle: t('name.select'),
      entity: entity,
      entityListenable: entityListenable,
      watchControl: true,
      colorOf: (_) => accentColor,
      pageCount: 1,
      pageBuilder: (page, ent, color, touch) {
        final ctrls = controls.forEntity?.call(ent) ?? controls;
        final rawOpts = ent.attributes['options'];
        final options = rawOpts is List
            ? rawOpts.map((e) => e.toString()).where((s) => s.isNotEmpty).toList()
            : <String>[];
        final current = ent.state.trim();

        return CellList(
          keyName: 'select_options',
          cells: [
            for (final opt in options)
              ChoiceCell(
                label: opt,
                lit: opt == current,
                color: color,
                onTap: () {
                  touch();
                  ctrls.onSelectOption(opt);
                },
              ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Date / Time / Datetime / Input Datetime
// ---------------------------------------------------------------------------

class DateTimeControls {
  final void Function({String? date, String? time}) onSet;
  final DateTimeControls Function(HaEntityState ent)? forEntity;

  const DateTimeControls({required this.onSet, this.forEntity});

  factory DateTimeControls.forHaEntity(
    HaEntityState ent, {
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final domain = ent.entityId.split('.').first;
    void send({String? date, String? time}) {
      late final String service;
      late final Map<String, dynamic> data;
      if (domain == 'date') {
        service = 'set_value';
        data = {'date': date};
      } else if (domain == 'time') {
        service = 'set_value';
        data = {'time': time};
      } else if (domain == 'datetime') {
        service = 'set_value';
        data = {'datetime': '${date}T$time'};
      } else {
        service = 'set_datetime';
        data = {
          if (date != null) 'date': date,
          if (time != null) 'time': time,
        };
      }
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, domain, service, data);
      }
    }

    return DateTimeControls(
      onSet: send,
      forEntity: (next) => DateTimeControls.forHaEntity(next, dispatch: dispatch),
    );
  }
}

class DateTimeControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final Color accentColor;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final DateTimeControls controls;

  const DateTimeControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.accentColor,
    required this.controls,
    this.entityListenable,
  });

  @override
  State<DateTimeControlPopup> createState() => _DateTimeControlPopupState();
}

class _DateTimeControlPopupState extends State<DateTimeControlPopup> {
  late int _year;
  late int _month;
  late int _day;
  late int _hour;
  late int _minute;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _year = now.year;
    _month = now.month;
    _day = now.day;
    _hour = now.hour;
    _minute = now.minute;
    _parseInitial(widget.entity.state);
  }

  void _parseInitial(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return;
    final dt = DateTime.tryParse(s.replaceFirst(' ', 'T'));
    if (dt != null) {
      _year = dt.year;
      _month = dt.month;
      _day = dt.day;
      _hour = dt.hour;
      _minute = dt.minute;
      return;
    }
    final timeMatch = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(s);
    if (timeMatch != null) {
      _hour = (int.tryParse(timeMatch.group(1)!) ?? _hour).clamp(0, 23);
      _minute = (int.tryParse(timeMatch.group(2)!) ?? _minute).clamp(0, 59);
    }
  }

  static int daysInMonth(int year, int month) => DateTime(year, month + 1, 0).day;

  void _stepDate({int dy = 0, int dm = 0, int dd = 0}) {
    setState(() {
      _year = (_year + dy).clamp(2000, 2099);
      _month = ((_month - 1 + dm) % 12 + 12) % 12 + 1;
      final maxDay = daysInMonth(_year, _month);
      if (dd != 0) {
        _day = ((_day - 1 + dd) % maxDay + maxDay) % maxDay + 1;
      } else if (_day > maxDay) {
        _day = maxDay;
      }
    });
  }

  void _stepTime({int dh = 0, int dm = 0}) {
    setState(() {
      _hour = ((_hour + dh) % 24 + 24) % 24;
      _minute = ((_minute + dm) % 60 + 60) % 60;
    });
  }

  String _two(int n) => n.toString().padLeft(2, '0');

  String get _dateIso => '$_year-${_two(_month)}-${_two(_day)}';
  String get _timeIso => '${_two(_hour)}:${_two(_minute)}:00';

  @override
  Widget build(BuildContext context) {
    final bool hasDate = widget.entity.capabilities.contains('set_date');
    final bool hasTime = widget.entity.capabilities.contains('set_time');
    final int pageCount = (hasDate ? 1 : 0) + (hasTime ? 1 : 0);

    return ControlPopupShell(
      keyPrefix: 'datetime',
      title: widget.title,
      fallbackTitle: hasDate && hasTime ? t('name.datetime') : (hasDate ? t('name.date') : t('name.time')),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: true,
      colorOf: (_) => widget.accentColor,
      pageCount: pageCount > 0 ? pageCount : 1,
      pageBuilder: (page, ent, color, touch) {
        final ctrls = widget.controls.forEntity?.call(ent) ?? widget.controls;
        final bool showDatePage = hasDate && (page == 0);
        return Column(
          children: [
            Expanded(
              child: showDatePage ? _buildDatePage(color, touch) : _buildTimePage(color, touch),
            ),
            const SizedBox(height: 8),
            ButtonRow(
              children: [
                BigButton(
                  key: const Key('datetime_btn_set'),
                  label: t('control.set'),
                  icon: Icons.check,
                  color: color,
                  onTap: () {
                    touch();
                    ctrls.onSet(
                      date: hasDate ? _dateIso : null,
                      time: hasTime ? _timeIso : null,
                    );
                  },
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildDatePage(Color color, VoidCallback touch) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          t('datetime.date'),
          style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        _DateRow(
          keyPrefix: 'dt_year',
          label: '$_year',
          color: color,
          onDec: () {
            touch();
            _stepDate(dy: -1);
          },
          onInc: () {
            touch();
            _stepDate(dy: 1);
          },
        ),
        const SizedBox(height: 8),
        _DateRow(
          keyPrefix: 'dt_month',
          label: _two(_month),
          color: color,
          onDec: () {
            touch();
            _stepDate(dm: -1);
          },
          onInc: () {
            touch();
            _stepDate(dm: 1);
          },
        ),
        const SizedBox(height: 8),
        _DateRow(
          keyPrefix: 'dt_day',
          label: _two(_day),
          color: color,
          onDec: () {
            touch();
            _stepDate(dd: -1);
          },
          onInc: () {
            touch();
            _stepDate(dd: 1);
          },
        ),
      ],
    );
  }

  Widget _buildTimePage(Color color, VoidCallback touch) {
    return Column(
      children: [
        Text(
          t('datetime.time'),
          style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: _TimeColumn(
                  keyPrefix: 'dt_hour',
                  value: _two(_hour),
                  color: color,
                  onUp: () {
                    touch();
                    _stepTime(dh: 1);
                  },
                  onDown: () {
                    touch();
                    _stepTime(dh: -1);
                  },
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Text(':', style: TextStyle(color: Colors.white54, fontSize: 24, fontWeight: FontWeight.w700)),
              ),
              Expanded(
                child: _TimeColumn(
                  keyPrefix: 'dt_min',
                  value: _two(_minute),
                  color: color,
                  onUp: () {
                    touch();
                    _stepTime(dm: 5);
                  },
                  onDown: () {
                    touch();
                    _stepTime(dm: -5);
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DateRow extends StatelessWidget {
  final String keyPrefix;
  final String label;
  final Color color;
  final VoidCallback onDec;
  final VoidCallback onInc;

  const _DateRow({
    required this.keyPrefix,
    required this.label,
    required this.color,
    required this.onDec,
    required this.onInc,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        StepButton(key: Key('${keyPrefix}_dec'), icon: Icons.remove, color: color, onStep: onDec),
        Expanded(
          child: Center(
            child: Text(
              label,
              key: Key('${keyPrefix}_val'),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        StepButton(key: Key('${keyPrefix}_inc'), icon: Icons.add, color: color, onStep: onInc),
      ],
    );
  }
}

class _TimeColumn extends StatelessWidget {
  final String keyPrefix;
  final String value;
  final Color color;
  final VoidCallback onUp;
  final VoidCallback onDown;

  const _TimeColumn({
    required this.keyPrefix,
    required this.value,
    required this.color,
    required this.onUp,
    required this.onDown,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: PressFeedback(
            key: Key('${keyPrefix}_up'),
            onTap: onUp,
            builder: (_, pressed) => Container(
              decoration: BoxDecoration(
                color: color.withValues(alpha: pressed ? 0.30 : 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: color.withValues(alpha: 0.45)),
              ),
              alignment: Alignment.center,
              child: const Icon(Icons.keyboard_arrow_up, color: Colors.white, size: 28),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            value,
            key: Key('${keyPrefix}_val'),
            style: TextStyle(
              color: color,
              fontSize: 28,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        Expanded(
          child: PressFeedback(
            key: Key('${keyPrefix}_down'),
            onTap: onDown,
            builder: (_, pressed) => Container(
              decoration: BoxDecoration(
                color: color.withValues(alpha: pressed ? 0.30 : 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: color.withValues(alpha: 0.45)),
              ),
              alignment: Alignment.center,
              child: const Icon(Icons.keyboard_arrow_down, color: Colors.white, size: 28),
            ),
          ),
        ),
      ],
    );
  }
}

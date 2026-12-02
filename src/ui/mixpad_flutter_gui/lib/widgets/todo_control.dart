import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../models/layout_config.dart';
import '../services/ui_ipc_service.dart';
import 'marquee_text.dart';
import 'popup_controls.dart';
import 'todo_widget.dart';

const Color _kTodoOpen = Color(0xFF38BDF8);
const Color _kTodoAllDone = Color(0xFF34D399);

/// What a remote Home Assistant `todo` entity can do, from the capabilities the integration sends.
class TodoCapabilities {
  final Set<String> capabilities;

  const TodoCapabilities(this.capabilities);

  factory TodoCapabilities.fromHaEntity(HaEntityState ent) => TodoCapabilities(ent.capabilities);

  bool has(String cap) => capabilities.contains(cap);

  bool get canToggleItem => has('toggle_item');
  bool get hasAnyInteractive => canToggleItem;
}

/// Action callbacks for a controllable [TodoCard] and [TodoControlPopup].
class TodoControls {
  final TodoCapabilities capabilities;
  final TodoControls Function(HaEntityState ent)? forEntity;
  final void Function(String itemId, bool completed)? onToggleItem;

  const TodoControls({
    required this.capabilities,
    this.forEntity,
    this.onToggleItem,
  });

  factory TodoControls.forHaEntity(
    HaEntityState ent, {
    TodoCapabilities? capabilities,
    void Function(String service, Map<String, dynamic> data)? dispatch,
  }) {
    final caps = capabilities ?? TodoCapabilities.fromHaEntity(ent);
    void send(String service, Map<String, dynamic> data) {
      if (dispatch != null) {
        dispatch(service, data);
      } else {
        UiIpcService.instance.sendHaAction(ent.entityId, 'todo', service, data);
      }
    }

    return TodoControls(
      capabilities: caps,
      forEntity: (next) => TodoControls.forHaEntity(next, capabilities: caps, dispatch: dispatch),
      onToggleItem: caps.canToggleItem
          ? (itemId, completed) => send('update_item', {
                'item': itemId,
                'status': completed ? 'completed' : 'needs_action',
              })
          : null,
    );
  }
}

/// Interactive 2-page popup for a controllable `todo` list:
/// - Page 1: **To do** (open items, 48 px touchable rows with checkbox + scrolling title + due line)
/// - Page 2: **Done** (completed items, tap to re-open as immediate undo)
class TodoControlPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final TodoControls controls;
  final DateTime Function() clock;

  const TodoControlPopup({
    super.key,
    required this.title,
    required this.entity,
    required this.controls,
    this.entityListenable,
    this.clock = DateTime.now,
  });

  @override
  State<TodoControlPopup> createState() => _TodoControlPopupState();
}

class _TodoControlPopupState extends State<TodoControlPopup> {
  final Map<String, bool> _pendingTargetDone = <String, bool>{};
  final Map<String, Timer> _pendingTimers = <String, Timer>{};
  VoidCallback _touch = () {};

  @override
  void dispose() {
    for (final t in _pendingTimers.values) {
      t.cancel();
    }
    _pendingTimers.clear();
    super.dispose();
  }

  void _reconcilePending(List<TodoItem> items) {
    if (_pendingTargetDone.isEmpty) return;
    final byId = <String, bool>{for (final it in items) it.actionId: it.done};
    final resolved = <String>[];
    _pendingTargetDone.forEach((id, targetDone) {
      final current = byId[id];
      if (current == null || current == targetDone) {
        resolved.add(id);
      }
    });
    if (resolved.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          for (final id in resolved) {
            _pendingTargetDone.remove(id);
            _pendingTimers.remove(id)?.cancel();
          }
        });
      });
    }
  }

  void _toggle(TodoItem item, TodoControls ctrl, bool targetDone) {
    final fn = ctrl.onToggleItem;
    if (fn == null) return;
    final id = item.actionId;
    if (_pendingTargetDone.containsKey(id)) return;
    _touch();
    setState(() => _pendingTargetDone[id] = targetDone);
    _pendingTimers[id]?.cancel();
    _pendingTimers[id] = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() {
        _pendingTargetDone.remove(id);
        _pendingTimers.remove(id);
      });
    });
    fn(id, targetDone);
  }

  @override
  Widget build(BuildContext context) {
    return ControlPopupShell(
      keyPrefix: 'todo',
      title: widget.title,
      fallbackTitle: t('name.todo'),
      entity: widget.entity,
      entityListenable: widget.entityListenable,
      watchControl: widget.controls.forEntity != null,
      colorOf: (ent) => todoOpenCount(ent) <= 0 ? _kTodoAllDone : _kTodoOpen,
      pageCount: 2,
      pageBuilder: (page, ent, color, touch) {
        _touch = touch;
        final ctrl = widget.controls.forEntity?.call(ent) ?? widget.controls;
        final items = todoItems(ent.attributes) ?? const <TodoItem>[];
        _reconcilePending(items);
        final open = items.where((i) => !i.done).toList();
        final done = items.where((i) => i.done).toList();
        final count = todoOpenCount(ent);
        final now = widget.clock();
        final isDonePage = page == 1;
        final list = isDonePage ? done : open;
        final heading = isDonePage ? t('todo.done') : t('todo.to_do');
        final total = isDonePage ? done.length : count;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$heading · $total',
              key: Key(isDonePage ? 'todo_page_done_heading' : 'todo_page_open_heading'),
              style: TextStyle(
                color: isDonePage ? Colors.white54 : Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: list.isEmpty
                  ? Center(
                      child: Text(
                        isDonePage ? t('todo.nothing_done') : t('todo.nothing_to_do'),
                        key: const Key('todo_page_empty'),
                        style: const TextStyle(color: Colors.white54, fontSize: 14),
                      ),
                    )
                  : CellList(
                      keyName: isDonePage ? 'todo_done' : 'todo_open',
                      itemHeight: 48,
                      cells: [
                        for (var i = 0; i < list.length; i++)
                          _itemCell(list[i], i, isDonePage, now, color, ctrl),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _itemCell(TodoItem item, int index, bool isDonePage, DateTime now, Color color, TodoControls ctrl) {
    final pending = _pendingTargetDone.containsKey(item.actionId);
    final dueText = isDonePage ? '' : todoDueText(item, now);
    final status = todoDueStatus(item, now);
    final targetDone = !isDonePage;

    return PressFeedback(
      key: Key('todo_${isDonePage ? 'done' : 'open'}_item_$index'),
      onTap: pending || ctrl.onToggleItem == null ? null : () => _toggle(item, ctrl, targetDone),
      builder: (context, pressed) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: pending
              ? color.withValues(alpha: 0.24)
              : Colors.white.withValues(alpha: pressed ? 0.16 : 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: pending ? color : Colors.white24,
            width: pending ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              isDonePage ? Icons.check_box : Icons.check_box_outline_blank,
              size: 20,
              color: isDonePage ? Colors.white54 : color,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MarqueeText(
                    text: item.summary,
                    style: TextStyle(
                      color: isDonePage ? Colors.white54 : Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      decoration: isDonePage ? TextDecoration.lineThrough : TextDecoration.none,
                      decorationColor: Colors.white38,
                    ),
                  ),
                  if (dueText.isNotEmpty)
                    Text(
                      dueText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: todoDueColor(status), fontSize: 10, fontWeight: FontWeight.w600),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

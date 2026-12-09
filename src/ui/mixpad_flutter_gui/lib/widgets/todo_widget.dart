import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'calendar_widget.dart' show parseCalendarTime;
import 'moment_format.dart' show dayLabel;
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'card_backdrop.dart';
import 'popup_swipe.dart';
import 'todo_control.dart';
import '../l10n/strings.dart';

const Color _kAllDone = Color(0xFF34D399);
const Color _kOpen = Color(0xFF38BDF8);
const Color _kToday = Color(0xFFFF9500);
const Color _kOverdue = Color(0xFFFB7185);

/// One to-do item. `due` is the local time of the Home Assistant that sent it (no timezone), read as the device's.
class TodoItem {
  final String uid;
  final String summary;
  final bool done;
  final DateTime? due;
  final bool dueAllDay; // a date without a time of day

  const TodoItem({
    this.uid = '',
    required this.summary,
    required this.done,
    this.due,
    this.dueAllDay = false,
  });

  String get actionId => uid.isNotEmpty ? uid : summary;
}

/// The items the integration fetched, in the list's own order (the open ones, then a few done ones); null when none
/// were sent (not fetched yet), which is different from an empty list.
List<TodoItem>? todoItems(Map<String, dynamic> attrs) {
  final raw = attrs['items'];
  if (raw is! List) return null;
  final out = <TodoItem>[];
  for (final item in raw) {
    if (item is! Map<String, dynamic>) continue;
    final summary = (item['summary'] ?? '').toString().trim();
    if (summary.isEmpty) continue;
    final uid = (item['uid'] ?? '').toString().trim();
    final due = parseCalendarTime(item['due']);
    out.add(TodoItem(
      uid: uid,
      summary: summary,
      done: item['done'] == true,
      due: due?.time,
      dueAllDay: due?.allDay ?? false,
    ));
  }
  return out;
}

/// The number of open items: the entity's state, which Home Assistant keeps exact, else counted from the items.
int todoOpenCount(HaEntityState ent) {
  final fromState = int.tryParse(ent.state.trim());
  if (fromState != null) return fromState;
  return (todoItems(ent.attributes) ?? const []).where((i) => !i.done).length;
}

enum TodoDue { none, overdue, today, later }

TodoDue todoDueStatus(TodoItem item, DateTime now) {
  final due = item.due;
  if (due == null || item.done) return TodoDue.none;
  final today = DateTime(now.year, now.month, now.day);
  final dueDay = DateTime(due.year, due.month, due.day);
  if (item.dueAllDay) {
    if (dueDay.isBefore(today)) return TodoDue.overdue;
    return dueDay == today ? TodoDue.today : TodoDue.later;
  }
  if (due.isBefore(now)) return TodoDue.overdue;
  return dueDay == today ? TodoDue.today : TodoDue.later;
}

Color todoDueColor(TodoDue s) {
  switch (s) {
    case TodoDue.overdue:
      return _kOverdue;
    case TodoDue.today:
      return _kToday;
    case TodoDue.later:
    case TodoDue.none:
      return Colors.white54;
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

/// The popup's due line: `Overdue · Yesterday`, `Due Today 18:00`, `Due Wed`; '' when there is no due time.
String todoDueText(TodoItem item, DateTime now) {
  final due = item.due;
  if (due == null) return '';
  final day = dayLabel(due, now);
  final when = item.dueAllDay ? day : '$day ${_two(due.hour)}:${_two(due.minute)}';
  return todoDueStatus(item, now) == TodoDue.overdue ? t('todo.overdue_when', {'when': when}) : t('todo.due', {'when': when});
}

/// A short badge for the card: only what needs attention, `Overdue` or `Today`; '' for anything else.
String todoDueBadge(TodoItem item, DateTime now) {
  switch (todoDueStatus(item, now)) {
    case TodoDue.overdue:
      return t('todo.overdue');
    case TodoDue.today:
      return t('todo.today');
    case TodoDue.later:
    case TodoDue.none:
      return '';
  }
}

/// The count line of the 1u card and the badge of the others: `3 to do`, `All done`.
String todoCountText(int open) => open <= 0 ? t('todo.all_done') : t('todo.count', {'n': open});

Color todoStatusColor(int open, bool anyOverdue) => open <= 0 ? _kAllDone : (anyOverdue ? _kOverdue : _kOpen);

/// How many of [heights] (in order) fit in [room], leaving [footer] for a "+N more" line when not all of them do.
int todoRowsThatFit(double room, List<double> heights, {double footer = 18}) {
  double sum(int n) => heights.take(n).fold(0.0, (a, b) => a + b);
  if (sum(heights.length) <= room) return heights.length;
  var n = 0;
  while (n < heights.length && sum(n + 1) <= room - footer) {
    n++;
  }
  return n;
}

const double _kCardRow = 22;
const double _kCardHeader = 50; // the name, the count under it, and the gap below
const double _kCardMore = 18;

/// 1u/2u/3u card for Home Assistant `todo.*` entities: the count at 1u, a few open items at 2u and 3u.
/// With [controls], tapping opens the interactive [TodoControlPopup]; otherwise opens the read-only [TodoDetailsPopup].
class TodoCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final TodoControls? controls;
  final DateTime Function() clock;

  const TodoCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.controls,
    this.clock = DateTime.now,
  }) : super(key: key);

  bool get _interactive => controls != null && controls!.capabilities.hasAnyInteractive;

  @override
  Widget build(BuildContext context) {
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.todo'));

    if (isUnlisted || entity == null) {
      final Color c = isUnlisted ? _kOverdue : Colors.white38;
      return Container(
        key: const Key('todo_card'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: isUnlisted ? c.withValues(alpha: 0.14) : const Color(0xFF161616),
          borderRadius: BorderRadius.circular(14.0),
          border: Border.all(color: isUnlisted ? c.withValues(alpha: 0.72) : const Color(0xFF26262A)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.checklist, color: c, size: 24),
            const SizedBox(height: 4),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              isUnlisted ? t('card.not_in_allowlist') : t('card.waiting_for_ha'),
              style: TextStyle(color: c, fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    final now = clock();
    final items = todoItems(entity!.attributes);
    final open = todoOpenCount(entity!);
    final openItems = (items ?? const <TodoItem>[]).where((i) => !i.done).toList();
    final anyOverdue = openItems.any((i) => todoDueStatus(i, now) == TodoDue.overdue);
    final color = hasCustomAccent ? accentColor : todoStatusColor(open, anyOverdue);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openDetailsPopup(context),
      child: Container(
        key: const Key('todo_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: EdgeInsets.symmetric(horizontal: 10.0, vertical: slot.size == WidgetSize.small ? 6.0 : 10.0),
        child: withPopupCornerBadge(
          show: true,
          isSmall: slot.size == WidgetSize.small,
          icon: _interactive ? Icons.tune : Icons.info_outline,
          badgeKey: _interactive ? const Key('todo_card_more_icon') : null,
          child: slot.size == WidgetSize.small
              ? _buildSmall(name, open, color)
              : _buildList(name, open, color, items == null ? null : openItems, now),
        ),
      ),
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    final title = slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name;
    PopupNavigation.pushHaPopup(
      context,
      entityId: slot.entityId,
      builder: (_) => _interactive
          ? TodoControlPopup(
              title: title,
              entity: ent,
              entityListenable: entityListenable,
              controls: controls!,
              clock: clock,
            )
          : TodoDetailsPopup(
              title: title,
              entity: ent,
              entityListenable: entityListenable,
              clock: clock,
            ),
    );
  }

  /// Home Assistant's icon for the list; the "all done" tick stays ours, as nothing in Home Assistant's icon changes then.
  Widget _statusIcon(int open, Color color, double size) => open <= 0
      ? Icon(Icons.task_alt, color: color, size: size)
      : LightIcon(iconSvgPath: entity?.iconSvg, fallbackIcon: Icons.checklist, color: color, size: size);

  Widget _buildSmall(String name, int open, Color color) {
    return Row(
      children: [
        _statusIcon(open, color, 26),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MarqueeText(
                text: name,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 1),
              Text(
                todoCountText(open),
                key: const Key('todo_card_count'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildList(String name, int open, Color color, List<TodoItem>? openItems, DateTime now) {
    // The name on one line and the count under it, so a long name is not squeezed by the count.
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _statusIcon(open, color, 18),
            const SizedBox(width: 6),
            Expanded(
              child: MarqueeText(
                text: name,
                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 24),
          child: Text(
            todoCountText(open),
            key: const Key('todo_card_count'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, box) {
        final room = (box.maxHeight.isFinite ? box.maxHeight : 1000) - _kCardHeader;
        Widget body;
        if (open <= 0) {
          body = Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.task_alt, color: _kAllDone, size: slot.size == WidgetSize.large ? 56 : 40),
                const SizedBox(height: 6),
                Text(t('todo.all_done'), style: TextStyle(color: _kAllDone, fontSize: 16, fontWeight: FontWeight.w700)),
              ],
            ),
          );
        } else if (openItems == null || openItems.isEmpty) {
          // The items have not arrived (or the list does not say): the count is all there is.
          body = Center(
            child: Text(
              '$open',
              style: TextStyle(color: color, fontSize: slot.size == WidgetSize.large ? 64 : 44, fontWeight: FontWeight.w700),
            ),
          );
        } else {
          final shown = todoRowsThatFit(room, List.filled(openItems.length, _kCardRow), footer: _kCardMore);
          final more = open - shown;
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < shown; i++) _cardRow(openItems[i], now, i),
              if (more > 0)
                SizedBox(
                  height: _kCardMore,
                  child: Text(
                    t('todo.more', {'n': more}),
                    key: const Key('todo_card_more'),
                    style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: _kCardHeader - 6, child: header),
            const SizedBox(height: 6),
            Expanded(child: ClipRect(child: body)),
          ],
        );
      },
    );
  }

  Widget _cardRow(TodoItem item, DateTime now, int index) {
    final badge = todoDueBadge(item, now);
    final status = todoDueStatus(item, now);
    return SizedBox(
      key: Key('todo_card_item_$index'),
      height: _kCardRow,
      child: Row(
        children: [
          const Icon(Icons.radio_button_unchecked, size: 12, color: Colors.white38),
          const SizedBox(width: 6),
          Expanded(
            child: MarqueeText(
              text: item.summary,
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500),
            ),
          ),
          if (badge.isNotEmpty) ...[
            const SizedBox(width: 4),
            Text(
              badge,
              style: TextStyle(color: todoDueColor(status), fontSize: 10, fontWeight: FontWeight.w700),
            ),
          ],
        ],
      ),
    );
  }
}

/// Read-only popup: a "To do" page with the open items and a "Done" page with the ones done lately (swipe left and
/// right between them). Every item is one line, which scrolls when it is too long. Neither page scrolls: as many items
/// as fit, then "+N more". Swipe up, the close button, or 12 s
/// without a touch closes it.
class TodoDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final DateTime Function() clock;

  const TodoDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    this.entityListenable,
    this.clock = DateTime.now,
  }) : super(key: key);

  @override
  State<TodoDetailsPopup> createState() => _TodoDetailsPopupState();
}

class _TodoDetailsPopupState extends State<TodoDetailsPopup> {
  late final PageController _pageController;
  VoidCallback? _unregisterPopupNav;
  int _page = 0;
  int _pageCount = 1;
  Timer? _inactivityTimer;

  @override
  void initState() {
    super.initState();
    final items = todoItems(widget.entity.attributes) ?? const <TodoItem>[];
    final hasDone = items.any((i) => i.done);
    _pageCount = hasDone ? 2 : 1;
    _pageController = LoopingPageView.newController();
    _unregisterPopupNav = PopupNavigation.register(_handleRemotePageStep);
    _resetInactivityTimer();
  }

  @override
  void dispose() {
    _unregisterPopupNav?.call();
    _inactivityTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  bool _handleRemotePageStep(int delta) {
    if (!mounted) return false;
    _resetInactivityTimer();
    final next = PopupNavigation.stepLooping(_pageController, pageCount: _pageCount, delta: delta);
    if (next != _page) {
      setState(() => _page = next);
    }
    return true;
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(seconds: 12), _close);
  }

  void _close() {
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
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
    final items = todoItems(ent.attributes) ?? const <TodoItem>[];
    final open = items.where((i) => !i.done).toList();
    final done = items.where((i) => i.done).toList();
    final count = todoOpenCount(ent);
    final now = widget.clock();
    final pages = <Widget>[
      _TodoPage(
        key: const Key('todo_page_open'),
        heading: 'To do',
        total: count,
        items: open,
        now: now,
        done: false,
      ),
      if (done.isNotEmpty)
        _TodoPage(
          key: const Key('todo_page_done'),
          heading: t('todo.done'),
          total: done.length,
          items: done,
          now: now,
          done: true,
        ),
    ];
    _pageCount = pages.length;
    final page = _page.clamp(0, pages.length - 1);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: PopupSwipe(
        key: const Key('todo_details_popup'),
        onClose: _close,
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('todo_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.todo'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('todo_popup_close'),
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
                    key: const Key('todo_popup_pages'),
                    controller: _pageController,
                    onPageChanged: (i) {
                      _resetInactivityTimer();
                      setState(() => _page = i);
                    },
                    children: [
                      for (final p in pages)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: p,
                        ),
                    ],
                  ),
                ),
                if (pages.length > 1) ...[
                  const SizedBox(height: 6),
                  Row(
                    key: const Key('todo_popup_indicator'),
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.chevron_left, size: 16, color: Colors.white70),
                      const SizedBox(width: 6),
                      Text(
                        '${page + 1} / ${pages.length}',
                        style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.chevron_right, size: 16, color: Colors.white70),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const double _kPopupHeading = 26;
const double _kPopupItem = 24; // one line of scrolling text and a little air
const double _kPopupDueLine = 16;

class _TodoPage extends StatefulWidget {
  final String heading;
  final int total;
  final List<TodoItem> items;
  final DateTime now;
  final bool done;

  const _TodoPage({
    super.key,
    required this.heading,
    required this.total,
    required this.items,
    required this.now,
    required this.done,
  });

  @override
  State<_TodoPage> createState() => _TodoPageState();
}

class _TodoPageState extends State<_TodoPage> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final done = widget.done;
    final items = widget.items;
    final now = widget.now;
    final accent = done ? Colors.white38 : _kOpen;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [accent.withValues(alpha: done ? 0.06 : 0.16), const Color(0xFF141418)],
        ),
        borderRadius: BorderRadius.circular(14.0),
        border: Border.all(color: accent.withValues(alpha: done ? 0.25 : 0.40)),
      ),
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(
        builder: (context, box) {
          final heights = [
            for (final i in items) _kPopupItem + (todoDueText(i, now).isNotEmpty && !done ? _kPopupDueLine : 0),
          ];
          final room = box.maxHeight - _kPopupHeading;
          final totalHeight = heights.fold<double>(0, (a, b) => a + b);
          final scrolls = totalHeight > room + 0.5;
          final list = ListView.builder(
            key: Key('todo_${done ? 'done' : 'open'}_list'),
            controller: _scroll,
            padding: EdgeInsets.only(right: scrolls ? 12 : 0),
            physics: scrolls ? null : const NeverScrollableScrollPhysics(),
            itemCount: items.length,
            itemBuilder: (_, i) => _row(items[i], i),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: _kPopupHeading,
                child: Text(
                  '${widget.heading} · ${widget.total}',
                  key: const Key('todo_page_heading'),
                  style: TextStyle(
                    color: done ? Colors.white54 : Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (items.isEmpty)
                Expanded(
                  child: Center(
                    child: Text(
                      done ? t('todo.nothing_done') : t('todo.nothing_to_do'),
                      key: const Key('todo_page_empty'),
                      style: const TextStyle(color: Colors.white54, fontSize: 14),
                    ),
                  ),
                )
              else
                Expanded(
                  child: scrolls
                      ? ScrollbarTheme(
                          data: const ScrollbarThemeData(thickness: WidgetStatePropertyAll(4), radius: Radius.circular(2)),
                          child: Scrollbar(controller: _scroll, thumbVisibility: true, child: list),
                        )
                      : list,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _row(TodoItem item, int index) {
    final done = widget.done;
    final now = widget.now;
    final dueText = done ? '' : todoDueText(item, now);
    final status = todoDueStatus(item, now);
    return SizedBox(
      key: Key('todo_${done ? 'done' : 'open'}_item_$index'),
      height: _kPopupItem + (dueText.isNotEmpty ? _kPopupDueLine : 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Icon(
              done ? Icons.check_circle : Icons.radio_button_unchecked,
              size: 14,
              color: done ? Colors.white30 : Colors.white54,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MarqueeText(
                  text: item.summary,
                  style: TextStyle(
                    color: done ? Colors.white38 : Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    decoration: done ? TextDecoration.lineThrough : TextDecoration.none,
                    decorationColor: Colors.white30,
                  ),
                ),
                if (dueText.isNotEmpty)
                  MarqueeText(
                    text: dueText,
                    style: TextStyle(color: todoDueColor(status), fontSize: 11, fontWeight: FontWeight.w600),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

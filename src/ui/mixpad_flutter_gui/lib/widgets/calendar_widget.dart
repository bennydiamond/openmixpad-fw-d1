import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/layout_config.dart';
import '../services/popup_navigation.dart';
import 'marquee_text.dart';
import 'svg_icon.dart';
import 'moment_format.dart';
import 'card_backdrop.dart';
import '../l10n/strings.dart';


const Color _kOngoing = Color(0xFF34D399);
const Color _kUpcoming = Color(0xFF38BDF8);
const Color _kPast = Color(0xFF64748B);

enum CalendarEventStatus { ongoing, upcoming, past }

/// One calendar event. Times are the local time of the Home Assistant that sent them (no timezone), read as the
/// device's own local time.
class CalendarEvent {
  final String summary;
  final DateTime start;
  final DateTime? end; // exclusive for an all-day event (the day after the last day)
  final bool allDay;
  final String location;
  final String description;

  const CalendarEvent({
    required this.summary,
    required this.start,
    this.end,
    this.allDay = false,
    this.location = '',
    this.description = '',
  });

  /// The moment the event is over: its end, or for an all-day event without one the end of its day, or its start.
  DateTime get over => end ?? (allDay ? start.add(const Duration(days: 1)) : start);

  CalendarEventStatus statusAt(DateTime now) {
    if (!over.isAfter(now)) return CalendarEventStatus.past;
    if (!start.isAfter(now)) return CalendarEventStatus.ongoing;
    return CalendarEventStatus.upcoming;
  }
}

/// Reads `YYYY-MM-DD` (an all-day date) or `YYYY-MM-DD HH:MM[:SS]` (also with a `T`); null when it is neither.
({DateTime time, bool allDay})? parseCalendarTime(Object? raw) {
  final s = (raw ?? '').toString().trim();
  if (s.isEmpty) return null;
  final t = DateTime.tryParse(s.replaceFirst(' ', 'T'));
  if (t == null) return null;
  return (time: DateTime(t.year, t.month, t.day, t.hour, t.minute), allDay: s.length == 10);
}

CalendarEvent? _eventFromMap(Map<String, dynamic> m, {String startKey = 'start', String endKey = 'end'}) {
  final start = parseCalendarTime(m[startKey]);
  if (start == null) return null;
  final end = parseCalendarTime(m[endKey]);
  return CalendarEvent(
    summary: (m['summary'] ?? m['message'] ?? '').toString().trim(),
    start: start.time,
    end: end?.time,
    allDay: m['all_day'] == true || start.allDay,
    location: (m['location'] ?? '').toString().trim(),
    description: (m['description'] ?? '').toString().trim(),
  );
}

/// The event the calendar entity itself carries: the one in progress, or else the next. Null when there is none.
CalendarEvent? calendarOwnEvent(Map<String, dynamic> attrs) {
  if ((attrs['message'] ?? '').toString().trim().isEmpty && attrs['start_time'] == null) return null;
  return _eventFromMap(attrs, startKey: 'start_time', endKey: 'end_time');
}

/// The events the integration fetched, in time order (an all-day event first within its day); when there are none,
/// just the entity's own event.
List<CalendarEvent> calendarEvents(Map<String, dynamic> attrs) {
  final raw = attrs['events'];
  final out = <CalendarEvent>[];
  if (raw is List) {
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        final e = _eventFromMap(item);
        if (e != null) out.add(e);
      }
    }
  }
  if (out.isNotEmpty) return out;
  final own = calendarOwnEvent(attrs);
  return own == null ? const [] : [own];
}

/// The event to feature, among events in time order: the timed event that is happening now (it is what matters
/// right now), else an all-day event that covers today, else the next one to come. Null when everything is over.
int? calendarFeaturedIndex(List<CalendarEvent> events, DateTime now) {
  final ongoing = [
    for (var i = 0; i < events.length; i++)
      if (events[i].statusAt(now) == CalendarEventStatus.ongoing) i,
  ];
  for (final i in ongoing) {
    if (!events[i].allDay) return i;
  }
  if (ongoing.isNotEmpty) return ongoing.first;
  final next = events.indexWhere((e) => e.statusAt(now) == CalendarEventStatus.upcoming);
  return next >= 0 ? next : null;
}

/// The page the popup opens on: the featured event; when everything is over, the most recent one.
int calendarInitialIndex(List<CalendarEvent> events, DateTime now) {
  if (events.isEmpty) return 0;
  return calendarFeaturedIndex(events, now) ?? events.length - 1;
}

/// What the card shows: the featured event of the fetched list, else the event the entity itself carries (the list
/// may be missing, or the next event may be beyond what was fetched).
CalendarEvent? calendarCardEvent(Map<String, dynamic> attrs, DateTime now) {
  final events = calendarEvents(attrs);
  final i = calendarFeaturedIndex(events, now);
  return i != null ? events[i] : calendarOwnEvent(attrs);
}

/// The event after the featured one that is still to come (what "Next" shows on the card), or null. When there is
/// nothing featured (everything is over, or only the entity's own event is known) there is no "next".
CalendarEvent? calendarNextEvent(Map<String, dynamic> attrs, DateTime now) {
  final events = calendarEvents(attrs);
  final i = calendarFeaturedIndex(events, now);
  if (i == null) return null;
  for (var j = i + 1; j < events.length; j++) {
    if (events[j].statusAt(now) == CalendarEventStatus.upcoming) return events[j];
  }
  return null;
}

/// What a 2u or 3u card has room for. The title, the "when" line and the next event always show; when the height is
/// short the location goes first, then the calendar's name, then the icon shrinks.
class CalendarCardPlan {
  final bool location, name;
  final double icon;
  const CalendarCardPlan({required this.location, required this.name, required this.icon});
}

CalendarCardPlan planCalendarCard(
  double height, {
  required bool large,
  required int titleChars,
  required int whenChars,
  required bool hasLocation,
  required bool hasName,
  required bool hasNext,
}) {
  // Conservative: a line holds about this many characters at the card's font sizes. A line is 1.43 times its font
  // size tall, because the text inherits Material's default line height.
  final titleLines = (titleChars / 16).ceil().clamp(1, 2);
  final whenLines = (whenChars / (large ? 12 : 15)).ceil().clamp(1, 2);
  final whenLine = large ? 26.0 : 22.0;
  double need(double icon, bool name, bool location) =>
      icon +
      6 +
      (name && hasName ? 16 : 0) +
      titleLines * 22 +
      4 +
      whenLines * whenLine +
      (location && hasLocation ? 20 : 0) +
      (hasNext ? 26 : 0);

  final icon = large ? 56.0 : 40.0;
  var showLocation = true, showName = true;
  var iconSize = icon;
  if (need(iconSize, showName, showLocation) > height) showLocation = false;
  if (need(iconSize, showName, showLocation) > height) showName = false;
  if (need(iconSize, showName, showLocation) > height) iconSize = 28;
  return CalendarCardPlan(location: showLocation, name: showName, icon: iconSize);
}

Color calendarStatusColor(CalendarEventStatus s) {
  switch (s) {
    case CalendarEventStatus.ongoing:
      return _kOngoing;
    case CalendarEventStatus.upcoming:
      return _kUpcoming;
    case CalendarEventStatus.past:
      return _kPast;
  }
}

String calendarStatusLabel(CalendarEventStatus s) {
  switch (s) {
    case CalendarEventStatus.ongoing:
      return t('calendar.now');
    case CalendarEventStatus.upcoming:
      return t('calendar.upcoming');
    case CalendarEventStatus.past:
      return t('calendar.ended');
  }
}

String _clock(DateTime t) => clockText(t);
/// A short "when" line for the card: `Now · until 20:00`, `Today 19:30`, `Tomorrow`, `Yesterday 09:00`.
String calendarWhenLabel(CalendarEvent e, DateTime now) {
  switch (e.statusAt(now)) {
    case CalendarEventStatus.ongoing:
      if (e.allDay) {
        final last = e.over.subtract(const Duration(days: 1));
        return last.isAfter(DateTime(now.year, now.month, now.day)) ? t('calendar.now_until_day', {'day': dayLabel(last, now)}) : t('calendar.all_day_today');
      }
      final sameDay = DateTime(e.over.year, e.over.month, e.over.day) == DateTime(now.year, now.month, now.day);
      return sameDay
          ? t('calendar.now_until_time', {'time': _clock(e.over)})
          : t('calendar.now_until_day_time', {'day': dayLabel(e.over, now), 'time': _clock(e.over)});
    case CalendarEventStatus.upcoming:
    case CalendarEventStatus.past:
      final day = dayLabel(e.start, now);
      return e.allDay ? day : '$day ${_clock(e.start)}';
  }
}

/// The popup's date line: `Fri 21 Nov · 19:02 – 20:02`, `Fri 21 Nov · All day`, `Fri 21 Nov – Sun 23 Nov`.
String calendarRangeLabel(CalendarEvent e) {
  if (e.allDay) {
    final last = e.end == null ? e.start : e.end!.subtract(const Duration(days: 1));
    final sameDay = DateTime(last.year, last.month, last.day) == DateTime(e.start.year, e.start.month, e.start.day) ||
        last.isBefore(e.start);
    return sameDay ? t('calendar.date_all_day', {'date': weekdayDateText(e.start)}) : '${weekdayDateText(e.start)} – ${weekdayDateText(last)}';
  }
  final end = e.end;
  if (end == null) return '${weekdayDateText(e.start)} · ${_clock(e.start)}';
  if (DateTime(end.year, end.month, end.day) == DateTime(e.start.year, e.start.month, e.start.day)) {
    return '${weekdayDateText(e.start)} · ${_clock(e.start)} – ${_clock(end)}';
  }
  return '${weekdayDateText(e.start)} ${_clock(e.start)} – ${weekdayDateText(end)} ${_clock(end)}';
}

/// How long ago a past event ended: "Ended 3 h ago", "Ended yesterday", "Ended 5 d ago".
String calendarEndedAgo(CalendarEvent e, DateTime now) {
  final d = now.difference(e.over);
  if (d.inMinutes < 1) return t('calendar.just_ended');
  if (d.inMinutes < 60) return t('calendar.ended_minutes', {'n': d.inMinutes});
  if (d.inHours < 24) return t('calendar.ended_hours', {'n': d.inHours});
  if (d.inDays == 1) return t('calendar.ended_yesterday');
  return t('calendar.ended_days', {'n': d.inDays});
}

/// Read-only 1u/2u/3u card for Home Assistant `calendar.*` entities: the event in progress, or the next one.
class CalendarCard extends StatelessWidget {
  final SlotConfig slot;
  final HaEntityState? entity;
  final Color accentColor;
  final bool hasCustomAccent;
  final bool isUnlisted;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final DateTime Function() clock;

  const CalendarCard({
    Key? key,
    required this.slot,
    required this.entity,
    required this.accentColor,
    required this.hasCustomAccent,
    required this.isUnlisted,
    this.entityListenable,
    this.clock = DateTime.now,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final name = slot.title.trim().isNotEmpty
        ? slot.title.trim()
        : (entity?.name.isNotEmpty == true ? entity!.name : t('name.calendar'));

    if (isUnlisted || entity == null) {
      final Color c = isUnlisted ? const Color(0xFFFB7185) : _kPast;
      return Container(
        key: const Key('calendar_card'),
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
            Icon(Icons.event_outlined, color: c, size: 24),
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
    final event = calendarCardEvent(entity!.attributes, now);
    final next = calendarNextEvent(entity!.attributes, now);
    final status = event?.statusAt(now);
    final color = hasCustomAccent
        ? accentColor
        : (status == null || status == CalendarEventStatus.past ? _kPast : calendarStatusColor(status));
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: event == null ? null : () => _openDetailsPopup(context),
      child: Container(
        key: const Key('calendar_card'),
        width: double.infinity,
        decoration: cardBackdrop(null),
        padding: EdgeInsets.symmetric(horizontal: 10.0, vertical: slot.size == WidgetSize.small ? 6.0 : 10.0),
        child: withPopupCornerBadge(
          show: event != null,
          isSmall: slot.size == WidgetSize.small,
          child: _buildBody(name: name, event: event, next: next, color: color, now: now),
        ),
      ),
    );
  }

  void _openDetailsPopup(BuildContext context) {
    final ent = entity;
    if (ent == null) return;
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, __, ___) => CalendarDetailsPopup(
          title: slot.title.trim().isNotEmpty ? slot.title.trim() : ent.name,
          entity: ent,
          entityListenable: entityListenable,
          clock: clock,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  Widget _buildBody({
    required String name,
    required CalendarEvent? event,
    required CalendarEvent? next,
    required Color color,
    required DateTime now,
  }) {
    final title = event == null ? name : (event.summary.isEmpty ? t('calendar.event') : event.summary);
    final when = event == null ? t('calendar.no_upcoming') : calendarWhenLabel(event, now);
    if (slot.size == WidgetSize.small) {
      return Row(
        children: [
          LightIcon(iconSvgPath: entity?.iconSvg, fallbackIcon: Icons.event, color: color, size: 26),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MarqueeText(
                  text: title,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                MarqueeText(
                  text: when,
                  style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      );
    }
    final location = event?.location ?? '';
    final large = slot.size == WidgetSize.large;
    return LayoutBuilder(
      builder: (context, box) {
        final plan = planCalendarCard(
          box.maxHeight.isFinite ? box.maxHeight : 1000,
          large: large,
          titleChars: title.length,
          whenChars: when.length,
          hasLocation: location.isNotEmpty,
          hasName: event != null,
          hasNext: next != null,
        );
        // The main content is centred in what the "next" line leaves, which sits at the bottom of the card.
        return Column(
          children: [
            Expanded(
              // The plan decides what to leave out; this is the safety net that scales the rest down a little if
              // the real text turns out taller than estimated, so the card can never overflow.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox(
                  width: box.maxWidth,
                  child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LightIcon(iconSvgPath: entity?.iconSvg, fallbackIcon: Icons.event, color: color, size: plan.icon),
                    const SizedBox(height: 6),
                    if (event != null && plan.name)
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w500),
                      ),
                    Text(
                      title,
                      key: const Key('calendar_card_title'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      when,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: color, fontSize: large ? 18 : 15, fontWeight: FontWeight.w700),
                    ),
                    if (location.isNotEmpty && plan.location) ...[
                      const SizedBox(height: 3),
                      MarqueeText(
                        key: const Key('calendar_card_location'),
                        text: location,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w500),
                      ),
                    ],
                  ],
                  ),
                ),
              ),
            ),
            if (next != null) ...[
              Container(height: 1, color: Colors.white12),
              const SizedBox(height: 6),
              Row(
                key: const Key('calendar_card_next'),
                children: [
                  const Icon(Icons.schedule, size: 12, color: _kUpcoming),
                  const SizedBox(width: 4),
                  Expanded(
                    child: MarqueeText(
                      text: t('calendar.next', {'event': next.summary.isEmpty ? t('calendar.event') : next.summary, 'when': calendarWhenLabel(next, now)}),
                      style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Read-only popup: one page per event, swipe left and right to browse (the past ones are dimmed and marked
/// "Ended"). Swipe up, the close button, or 12 s without a touch closes it.
class CalendarDetailsPopup extends StatefulWidget {
  final String title;
  final HaEntityState entity;
  final ValueListenable<Map<String, HaEntityState>>? entityListenable;
  final DateTime Function() clock;

  const CalendarDetailsPopup({
    Key? key,
    required this.title,
    required this.entity,
    this.entityListenable,
    this.clock = DateTime.now,
  }) : super(key: key);

  @override
  State<CalendarDetailsPopup> createState() => _CalendarDetailsPopupState();
}

class _CalendarDetailsPopupState extends State<CalendarDetailsPopup> {
  late final PageController _pageController;
  VoidCallback? _unregisterPopupNav;
  int _page = 0;
  int _pageCount = 0;
  Timer? _inactivityTimer;

  @override
  void initState() {
    super.initState();
    final events = calendarEvents(widget.entity.attributes);
    _pageCount = events.length;
    _page = calendarInitialIndex(events, widget.clock());
    _pageController = PageController(initialPage: _page);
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
    final next = PopupNavigation.cyclePageController(
      _pageController,
      currentPage: _page,
      pageCount: _pageCount,
      delta: delta,
    );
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
    final events = calendarEvents(ent.attributes);
    final now = widget.clock();
    final total = events.length;
    _pageCount = total;
    final page = total == 0 ? 0 : _page.clamp(0, total - 1);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      child: GestureDetector(
        key: const Key('calendar_details_popup'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) < -250) _close();
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF0A0A0E),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: MarqueeText(
                          key: const Key('calendar_popup_title'),
                          text: widget.title.isNotEmpty ? widget.title : t('name.calendar'),
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const Key('calendar_popup_close'),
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
                  const SizedBox(height: 6),
                  Expanded(
                    child: total == 0
                        ? Center(
                            child: Text(t('calendar.no_events'), style: TextStyle(color: Colors.white54, fontSize: 14)),
                          )
                        : Column(
                            children: [
                              Expanded(
                                child: PageView.builder(
                                  key: const Key('calendar_popup_pages'),
                                  controller: _pageController,
                                  itemCount: total,
                                  onPageChanged: (i) => setState(() => _page = i),
                                  itemBuilder: (context, i) => _EventPage(event: events[i], now: now),
                                ),
                              ),
                              const SizedBox(height: 6),
                              _PageIndicator(index: page, total: total),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PageIndicator extends StatelessWidget {
  final int index;
  final int total;
  const _PageIndicator({required this.index, required this.total});

  @override
  Widget build(BuildContext context) {
    Widget arrow(IconData icon, bool on) => Icon(icon, size: 16, color: on ? Colors.white70 : Colors.white12);
    return Row(
      key: const Key('calendar_popup_indicator'),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        arrow(Icons.chevron_left, index > 0),
        const SizedBox(width: 6),
        Text(
          '${index + 1} / $total',
          style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 6),
        arrow(Icons.chevron_right, index < total - 1),
      ],
    );
  }
}

/// One event, on one page that never scrolls: a status pill, the title, when, where, and what room is left for the
/// description. A past event is dimmed and says when it ended.
class _EventPage extends StatelessWidget {
  final CalendarEvent event;
  final DateTime now;
  const _EventPage({required this.event, required this.now});

  @override
  Widget build(BuildContext context) {
    final status = event.statusAt(now);
    final past = status == CalendarEventStatus.past;
    final color = calendarStatusColor(status);
    final titleColor = past ? Colors.white54 : Colors.white;
    final bodyColor = past ? Colors.white38 : Colors.white70;
    return Container(
      key: Key('calendar_event_page_${past ? 'past' : status.name}'),
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color.withValues(alpha: past ? 0.08 : 0.18), const Color(0xFF141418)],
        ),
        borderRadius: BorderRadius.circular(14.0),
        border: Border.all(color: color.withValues(alpha: past ? 0.30 : 0.45)),
      ),
      padding: const EdgeInsets.all(12),
      child: Builder(
        builder: (context) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                key: const Key('calendar_status_pill'),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: past ? 0.18 : 0.26),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: color),
                ),
                child: Text(
                  calendarStatusLabel(status),
                  style: TextStyle(
                    color: past ? Colors.white60 : Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                event.summary.isEmpty ? t('calendar.event') : event.summary,
                key: const Key('calendar_event_title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: titleColor,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  decoration: past ? TextDecoration.lineThrough : TextDecoration.none,
                  decorationColor: Colors.white38,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                calendarRangeLabel(event),
                key: const Key('calendar_event_range'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: bodyColor, fontSize: 13, fontWeight: FontWeight.w600),
              ),
              if (past)
                Text(
                  calendarEndedAgo(event, now),
                  key: const Key('calendar_event_ended'),
                  style: const TextStyle(color: Colors.white38, fontSize: 11, fontStyle: FontStyle.italic),
                )
              else if (status == CalendarEventStatus.ongoing)
                Text(
                  calendarWhenLabel(event, now),
                  style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
                ),
              if (event.location.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.place_outlined, size: 14, color: bodyColor),
                    const SizedBox(width: 4),
                    Expanded(
                      child: MarqueeText(
                        key: const Key('calendar_event_location'),
                        text: event.location,
                        style: TextStyle(color: bodyColor, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
              if (event.description.isNotEmpty)
                // The description gets exactly the room that is left, as many whole lines as fit (a line is about 15 px).
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, room) {
                      final lines = ((room.maxHeight - 8) / 15).floor();
                      if (lines < 1) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          event.description,
                          key: const Key('calendar_event_description'),
                          maxLines: lines.clamp(1, 8),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: past ? Colors.white30 : Colors.white54, fontSize: 12),
                        ),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

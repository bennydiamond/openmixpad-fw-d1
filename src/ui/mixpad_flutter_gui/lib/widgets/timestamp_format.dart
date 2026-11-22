import 'moment_format.dart';

/// Turning the text a Home Assistant entity uses for a moment into something readable on the small screen: the state
/// of an `event`, a `button`, a `datetime`, a `date`, a `time`, and of a sensor with the `timestamp` device class.
///
/// Nothing here depends on a language: no weekday or month names, no "today", no "5 min ago". A moment is a date as
/// `2020-01-01` and a time as `12:00`, so there is no text to translate and no string to cut apart.

final RegExp _timeOnly = RegExp(r'^\d{2}:\d{2}(:\d{2})?$');
final RegExp _dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final RegExp _hasZone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$');

/// A moment as local time, or null when [raw] is not one (a time of day alone, or something else). Text with a
/// timezone (`...+00:00`, `...Z`) is converted to the device's local time; text without one is taken as local.
DateTime? parseStateTimestamp(String raw) {
  final s = raw.trim();
  if (s.isEmpty || _timeOnly.hasMatch(s)) return null;
  final t = DateTime.tryParse(s.replaceFirst(' ', 'T'));
  if (t == null) return null;
  return _hasZone.hasMatch(s) ? t.toLocal() : t;
}

/// A moment as the parts the larger cards put on their own lines: the day's name (`Today`, `Wednesday`; [dayShort] is
/// `Wed`, for one line), the calendar date when the name does not place the day (`1 Jan 2020`), and the time (`18:30`).
/// Any of them may be empty.
typedef MomentParts = ({String day, String dayShort, String date, String time});

/// The parts on one line, with the short weekday: `Today 18:30`, `Wed 1 Jan 2020 12:00`.
String momentOneLine(MomentParts p) => [p.dayShort, p.date, p.time].where((s) => s.isNotEmpty).join(' ');

MomentParts _dayPartsWithTime(DateTime d, DateTime now, String time) {
  final p = dayParts(d, now);
  return (day: p.day, dayShort: p.dayShort, date: p.date, time: time);
}

MomentParts _phrase(String s) => (day: s, dayShort: s, date: '', time: '');

MomentParts absoluteTimeParts(DateTime t, DateTime now) => _dayPartsWithTime(t, now, clockText(t));

/// A date, a time of day or both, as parts. Text that is none of these comes back as the day, unchanged.
MomentParts absoluteStateParts(String raw, DateTime now) {
  final s = raw.trim();
  if (_timeOnly.hasMatch(s)) return (day: '', dayShort: '', date: '', time: s.substring(0, 5));
  if (_dateOnly.hasMatch(s)) {
    final d = DateTime.tryParse(s);
    return d == null ? _phrase(s) : _dayPartsWithTime(d, now, '');
  }
  final t = parseStateTimestamp(s);
  return t == null ? _phrase(s) : absoluteTimeParts(t, now);
}

/// How long ago (or how far ahead) a moment is, as parts: a moment less than a day away is one phrase (in `day`);
/// further away it is a day, a date if needed, and a time.
MomentParts relativeTimeParts(DateTime t, DateTime now) {
  if (now.difference(t).abs() < const Duration(days: 1)) return _phrase(relativePhrase(t, now));
  return absoluteTimeParts(t, now);
}

/// The same as one line of text: `Today 18:30`, `Wed Jan 1, 2020 12:00`.
String absoluteTimeText(DateTime t, DateTime now) => momentOneLine(absoluteTimeParts(t, now));
String absoluteStateText(String raw, DateTime now) => momentOneLine(absoluteStateParts(raw, now));
String relativeTimeText(DateTime t, DateTime now) => momentOneLine(relativeTimeParts(t, now));

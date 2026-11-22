import 'package:moment_dart/moment_dart.dart';

/// Every day, date and relative-time text the widgets show comes from here, in the system language, so no widget
/// knows a language, a month name or the order of a date. The words come from the `moment_dart` package; a language
/// it does not have shows English.
///
/// Call [setUiLocale] when the system language changes (the web console will offer it). Texts are built from the
/// parts of a `DateTime`, never by cutting a formatted string apart, so each part can be shown on its own line.

/// Sets the language the texts are written in (`en`, `fr`, `pt_PT`, ...). A language the package does not have, or a
/// language that has no variant of the one given, becomes English.
void setUiLocale(String locale) {
  Moment.setGlobalLocalization(MomentLocalizations.byLocale(locale) ?? MomentLocalizations.enUS());
}

/// The language code in use (`en`, `fr`, ...).
String get uiLanguageCode => Moment.defaultLocalization.languageCode;

String _two(int n) => n.toString().padLeft(2, '0');

String _fmt(DateTime t, String token) => t.toMoment().format(token);

/// The time of day, 24 hours: `18:30`. The same in every language.
String clockText(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

/// A day as parts: the name (`Today`, `Tomorrow`, `Yesterday`, or the weekday, in full as `day` and short as
/// `dayShort`) and the calendar date with its year (`1 Jan 2020`, in the language's order), which is there only when
/// the name alone would not place the day (the weekday for the coming days has no date).
({String day, String dayShort, String date}) dayParts(DateTime day, DateTime now) {
  final diff = DateTime(day.year, day.month, day.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  final named = diff >= -1 && diff <= 1 ? Moment.defaultLocalization.calendarData?.relativeDayNames[diff] : null;
  if (named != null) return (day: named, dayShort: named, date: '');
  final name = Moment.defaultLocalization.weekdayName[day.weekday] ?? _fmt(day, 'dddd');
  final short = _fmt(day, 'ddd');
  if (diff > 1 && diff < 7) return (day: name, dayShort: short, date: '');
  return (day: name, dayShort: short, date: _fmt(day, 'll'));
}

/// The same on one line, with the short weekday: `Today`, `Fri`, `Fri 21 Nov 2026`.
String dayLabel(DateTime day, DateTime now) {
  final p = dayParts(day, now);
  return p.date.isEmpty ? p.dayShort : '${p.dayShort} ${p.date}';
}

/// A day that is always named by its weekday and date: `Fri 21 Nov 2026`.
String weekdayDateText(DateTime t) => '${_fmt(t, 'ddd')} ${_fmt(t, 'll')}';

/// How long ago or how far ahead [t] is, in words: `5 minutes ago`, `in 20 minutes`.
String relativePhrase(DateTime t, DateTime now) => t.toMoment().from(now);

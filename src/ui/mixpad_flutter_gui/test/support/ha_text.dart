import 'package:mixpad_flutter_gui/l10n/ha_words.dart';

/// Home Assistant's English word for a state (or an attribute value) of an entity of [domain], read from the device's copy
/// (`src/i18n/ha_words.en.json`, with our overrides), so that a test never retypes a word the copy owns: a new Home Assistant
/// version changes the copy, and the tests follow.
String haWord(String domain, String value, {String attribute = 'state', String deviceClass = ''}) {
  final word = haEnglishWord('$domain.x', deviceClass, attribute, value);
  if (word == null) throw StateError('Home Assistant has no English word for $domain $deviceClass $attribute $value');
  return word;
}

/// A word "sent by Home Assistant in another language": the English word in capitals between tildes (so it never contains the English), so a test shows that a card draws
/// what it was sent without depending on any real translation (those are checked by scripts/i18n.sh fit and the end-to-end run).
String sentWord(String english) => '~${english.toUpperCase()}~';

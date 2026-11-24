import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;

import 'strings_en.g.dart';

/// The device's own strings (docs/architecture/localisation_design.md, layer 2): what Home Assistant cannot give, such as the
/// phrases of a card and the outage words. Words for a state come from Home Assistant (`ha_words.dart`), not from here.
///
/// English is built in (`kStringsEn`, generated from `src/i18n/en.json`) and is the fallback **per key**; the table of another
/// language is installed with [setStrings] (phase L3 delivers it from `mixpad_webd`).
Map<String, String> _active = const {};

/// Installs the table of the language the device speaks; a key it lacks falls back on English.
void setStrings(Map<String, String> table) => _active = table;

/// The string for [key] with `{name}` filled from [params]. A number named `n` picks `key_one` (when it is 1) or `key_other`
/// when the table has them. A key that exists nowhere is a bug: it is reported in debug and the key is shown.
String t(String key, [Map<String, Object?> params = const {}]) {
  final n = params['n'];
  String? text;
  if (n is num) text = _find('${key}_${n == 1 ? 'one' : 'other'}');
  text ??= _find(key);
  if (text == null) {
    if (kDebugMode) debugPrint('missing string: $key');
    return key;
  }
  return text.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) => '${params[m.group(1)] ?? m.group(0)}');
}

String? _find(String key) => _active[key] ?? kStringsEn[key];

/// A state Home Assistant has no word for, written for a person: the outage states (`unavailable`, `unknown`, empty) in the
/// device's own phrases, any other value as it came.
String rawStateWord(String state) {
  switch (state.trim().toLowerCase()) {
    case '':
    case 'unknown':
      return t('state.unknown');
    case 'unavailable':
      return t('state.unavailable');
    default:
      return state;
  }
}

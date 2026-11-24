import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/l10n/strings_en.g.dart';

/// The device's own strings: English built in, another language installed over it, a missing key falling back per key.
void main() {
  tearDown(() => setStrings(const {}));

  test('English is built in', () {
    expect(t('state.offline'), 'Offline');
    expect(t('state.no_value'), 'No value');
    expect(t('card.waiting_for_ha'), 'Waiting for HA...');
    expect(t('todo.overdue'), 'Overdue');
  });

  test('a value is put in its place, and an unknown name is left as written', () {
    expect(t('todo.count', {'n': 3}), '3 to do');
    expect(t('geo.level', {'level': 'Advice'}), 'Level: Advice');
    expect(t('geo.level'), 'Level: {level}', reason: 'a missing value is visible, not blank');
  });

  test('another language is installed over English, key by key', () {
    setStrings({'state.offline': 'Hors ligne', 'todo.count': '{n} à faire'});
    expect(t('state.offline'), 'Hors ligne');
    expect(t('todo.count', {'n': 2}), '2 à faire');
    expect(t('state.no_value'), 'No value', reason: 'a key the language lacks falls back on English, never shows its name');
    setStrings(const {});
    expect(t('state.offline'), 'Offline');
  });

  test('plural forms are picked by n when the table has them', () {
    setStrings({'todo.count_one': '{n} chose à faire', 'todo.count_other': '{n} choses à faire', 'todo.count': '{n} à faire'});
    expect(t('todo.count', {'n': 1}), '1 chose à faire');
    expect(t('todo.count', {'n': 4}), '4 choses à faire');
    setStrings(const {});
    expect(t('todo.count', {'n': 1}), '1 to do', reason: 'English has no plural forms: the plain key');
  });

  test('a key that exists nowhere shows the key, so the bug is seen', () {
    expect(t('no.such.key'), 'no.such.key');
  });

  test('every English string is a non-empty string, and every placeholder is a plain name', () {
    for (final e in kStringsEn.entries) {
      expect(e.value.trim(), isNotEmpty, reason: e.key);
      for (final m in RegExp(r'\{([^}]*)\}').allMatches(e.value)) {
        expect(m.group(1), matches(RegExp(r'^\w+$')), reason: e.key);
      }
    }
  });

  test('an outage state is worded in the device\'s own phrase, any other raw state as it came', () {
    expect(rawStateWord('unavailable'), t('state.unavailable'));
    expect(rawStateWord('Unknown'), t('state.unknown'));
    expect(rawStateWord(''), t('state.unknown'));
    expect(rawStateWord('mowing_fast'), 'mowing_fast');
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/ha_words.dart';
import 'package:mixpad_flutter_gui/l10n/ha_words_en.g.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'support/ha_text.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';

/// The device's permanent copy of Home Assistant's English words, and how a word is looked up in it.
void main() {
  test('the copy holds Home Assistant\'s own words, none empty', () {
    expect(kHaWordsEn.length, greaterThan(150));
    for (final e in kHaWordsEn.entries) {
      expect(e.value.trim(), isNotEmpty, reason: e.key);
      expect(e.key, startsWith('component.'), reason: e.key);
    }
  });

  test('a state is looked up by device class first, then by the domain', () {
    expect(haEnglishWord('lock.front', '', 'state', 'locked'), 'Locked');
    expect(haEnglishWord('binary_sensor.d', 'door', 'state', 'on'), 'Open');
    expect(haEnglishWord('binary_sensor.d', 'door', 'state', 'off'), 'Closed');
    expect(haEnglishWord('binary_sensor.m', 'motion', 'state', 'on'), 'Detected');
    expect(haEnglishWord('binary_sensor.m', 'motion', 'state', 'off'), 'Clear');
    expect(haEnglishWord('binary_sensor.x', '', 'state', 'on'), 'On', reason: 'no device class: the domain\'s words');
    expect(haEnglishWord('binary_sensor.x', 'no_such_class', 'state', 'on'), 'On', reason: 'a class with no words: the domain\'s');
    expect(haEnglishWord('weather.home', '', 'state', 'partlycloudy'), 'Partly cloudy');
  });

  test('an attribute whose value is a word is looked up in the domain\'s attribute words', () {
    expect(haEnglishWord('climate.c', '', 'hvac_action', 'heating'), 'Heating');
    expect(haEnglishWord('climate.c', '', 'state', 'heat_cool'), 'Heat/Cool');
    expect(haEnglishWord('humidifier.h', '', 'action', 'humidifying'), 'Humidifying');
  });

  test('nothing is invented: no word, no entry, an outage, a bare id', () {
    expect(haEnglishWord('lock.front', '', 'state', 'no_such_state'), isNull);
    expect(haEnglishWord('nodomain', '', 'state', 'locked'), isNull);
    expect(haEnglishWord('lock.front', '', 'state', ''), isNull);
    expect(haEnglishWord('lock.front', '', 'state', 'unavailable'), isNull);
    expect(haEnglishWord('lock.front', '', 'state', 'unknown'), isNull);
    expect(haEnglishWord('person.me', '', 'state', 'Work'), isNull, reason: 'a zone keeps its own name');
  });

  test('an entity\'s word: Home Assistant\'s live one, else the copy, else the fallback; never for an outage', () {
    const live = HaEntityState(entityId: 'lock.front', state: 'locked', labels: {'state': 'Verrouillé'});
    expect(live.stateWord('x'), 'Verrouillé');
    const plain = HaEntityState(entityId: 'lock.front', state: 'locked');
    expect(plain.stateWord('x'), 'Locked');
    const none = HaEntityState(entityId: 'sensor.mode', state: 'charging');
    expect(none.stateWord('charging'), 'charging');
    const gone = HaEntityState(entityId: 'lock.front', state: 'unavailable', labels: {'state': 'Verrouillé'});
    expect(gone.stateWord(t('state.offline')), t('state.offline'));
    expect(gone.labels, isEmpty);
    expect(HaEntityState.fromJson({'entity_id': 'lock.front', 'state': 'unknown', 'labels': {'state': 'x'}}).labels, isEmpty);
  });

  test('the two wordings we keep in English replace Home Assistant\'s English only', () {
    // the copy and the lookup
    expect(haEnglishWord('siren.s', '', 'state', 'on'), 'Sounding');
    expect(haEnglishWord('siren.s', '', 'state', 'off'), 'Silent');
    expect(haEnglishWord('binary_sensor.p', 'presence', 'state', 'on'), 'Detected');
    expect(haEnglishWord('binary_sensor.p', 'presence', 'state', 'off'), 'Clear');
    expect(haEnglishWord('binary_sensor.p', '', 'state', 'on'), 'On', reason: 'only the presence class is reworded');
    // an English instance sends Home Assistant\'s English: ours replaces it; another language's word is kept
    const siren = HaEntityState(entityId: 'siren.s', state: 'on', labels: {'state': 'On'});
    expect(siren.stateWord('x'), 'Sounding');
    const sirenFr = HaEntityState(entityId: 'siren.s', state: 'on', labels: {'state': 'Activé'});
    expect(sirenFr.stateWord('x'), 'Activé');
    const presenceFr = HaEntityState(entityId: 'binary_sensor.p', deviceClass: 'presence', state: 'off', labels: {'state': 'Absent'});
    expect(presenceFr.stateWord('x'), 'Absent');
    const presence = HaEntityState(entityId: 'binary_sensor.p', deviceClass: 'presence', state: 'off', labels: {'state': 'Away'});
    expect(presence.stateWord('x'), 'Clear');
  });

  test('our wording replaces Home Assistant\'s English everywhere a card reads the state, and nothing in another language', () {
    HaEntityState e(String id, String cls, String state, Map<String, String> labels) =>
        HaEntityState(entityId: id, deviceClass: cls, state: state, labels: labels);
    // the integration's English word, and no word at all (the copy): the same wording
    expect(e('siren.s', '', 'on', {'state': 'On'}).labels['state'], 'Sounding');
    expect(e('siren.s', '', 'on', {'state': 'On'}).stateWord('x'), 'Sounding');
    expect(e('siren.s', '', 'off', const {}).stateWord('x'), 'Silent');
    expect(e('binary_sensor.p', 'presence', 'on', {'state': 'Home'}).word('state', 'x'), 'Detected');
    expect(e('binary_sensor.p', 'presence', 'off', {'state': 'Away'}).labels['state'], 'Clear');
    // another language, another key, or an outage: untouched
    expect(e('siren.s', '', 'on', {'state': 'Activée'}).labels['state'], 'Activée');
    expect(e('binary_sensor.d', 'door', 'on', {'state': 'Open'}).labels['state'], 'Open');
    expect(e('siren.s', '', 'unavailable', {'state': 'On'}).labels, isEmpty);
  });

  test('in another language our short form replaces whatever Home Assistant sent for that key, and only for that language', () {
    HaEntityState e(String id, String state, String sent) => HaEntityState(entityId: id, state: state, labels: {'state': sent});
    try {
      setWordLanguage('fr');
      expect(e('alarm_control_panel.a', 'armed_home', 'Activée (présence)').labels['state'], 'Présence');
      expect(e('alarm_control_panel.a', 'armed_away', 'Activée (absence)').stateWord('x'), 'Absence');
      expect(e('vacuum.v', 'docked', 'À la station d\'accueil').labels['state'], 'À la base');
      expect(e('media_player.m', 'playing', 'Lecture en cours').labels['state'], 'En lecture');
      expect(e('lock.l', 'locked', 'Verrouillé').labels['state'], 'Verrouillé', reason: 'no override for the key: as sent');
      expect(e('siren.s', 'on', 'Activé').labels['state'], 'Activé', reason: 'the English override is not applied to French words');
      setWordLanguage('de');
      expect(e('alarm_control_panel.a', 'armed_home', 'Zuhause scharf').labels['state'], 'Zuhause scharf');
      setWordLanguage('en');
      expect(e('alarm_control_panel.a', 'armed_home', haWord('alarm_control_panel', 'armed_home')).labels['state'], haWord('alarm_control_panel', 'armed_home'));
    } finally {
      setWordLanguage('en');
    }
  });
}

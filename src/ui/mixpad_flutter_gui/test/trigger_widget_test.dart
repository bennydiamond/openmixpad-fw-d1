import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/l10n/strings.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/services/ui_ipc_service.dart';
import 'package:mixpad_flutter_gui/widgets/minute_ticker.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/trigger_widget.dart';

typedef _Call = (String, String, String, Map<String, dynamic>);

String _ago(Duration d) => DateTime.now().toUtc().subtract(d).toIso8601String();

HaEntityState _entity(
  String id, {
  String? state,
  String deviceClass = '',
  Set<String>? capabilities,
  Map<String, dynamic> attributes = const {},
  bool controllable = true,
}) {
  final domain = id.split('.').first;
  final caps = capabilities ??
      switch (domain) {
        'button' || 'input_button' => {'press'},
        'scene' => {'activate'},
        'script' => {'activate', 'stop'},
        _ => <String>{},
      };
  return HaEntityState(
    entityId: id,
    name: 'Thing',
    state: state ?? (domain == 'script' ? 'off' : _ago(const Duration(minutes: 5))),
    deviceClass: deviceClass,
    iconSvg: 'M12 2L12 12',
    controllable: controllable,
    capabilities: caps,
    attributes: attributes,
  );
}

class _Recorder {
  final calls = <_Call>[];
  bool ok = true;

  Future<bool> send(String id, String domain, String service, Map<String, dynamic> data) async {
    calls.add((id, domain, service, data));
    return ok;
  }
}

SlotConfig _slot(String id, {WidgetSize size = WidgetSize.medium, String widgetType = 'ha_control'}) =>
    SlotConfig(entityId: id, widgetType: widgetType, size: size);

Widget _card(HaEntityState ent, _Recorder rec, {WidgetSize size = WidgetSize.medium, DateTime Function()? clock}) {
  final ctrl = ent.controllable ? TriggerControls.forHaEntity(ent, sendAction: rec.send) : null;
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 170,
          height: 150,
          child: TriggerCard(
            slot: _slot(ent.entityId, size: size),
            entity: ent,
            accentColor: const Color(0xFF38BDF8),
            hasCustomAccent: false,
            isUnlisted: false,
            controls: ctrl,
            clock: clock ?? DateTime.now,
            child: Container(key: const Key('inner'), color: Colors.black),
          ),
        ),
      ),
    ),
  );
}

Widget _tile(HaEntityState ent, WidgetSize size, String widgetType) {
  final page = PageConfig(
    id: 'p',
    title: size == WidgetSize.large ? '' : 'Things',
    layout: SlotLayout.widgets,
    slots: [SlotConfig(entityId: ent.entityId, widgetType: widgetType, size: size)],
  );
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 170,
          height: 320,
          child: TileSlotPage(pageConfig: page, haEntities: {ent.entityId: ent}, haConnected: true),
        ),
      ),
    ),
  );
}

void main() {
  group('what a tap sends', () {
    test('each domain has its own service, with no data', () async {
      final rec = _Recorder();
      for (final (id, domain, service) in const [
        ('button.restart', 'button', 'press'),
        ('input_button.bell', 'input_button', 'press'),
        ('scene.movie', 'scene', 'turn_on'),
        ('script.night', 'script', 'turn_on'),
      ]) {
        rec.calls.clear();
        await TriggerControls.forHaEntity(_entity(id), sendAction: rec.send).onActivate!();
        expect(rec.calls, [(id, domain, service, const <String, dynamic>{})]);
      }
    });

    test('only a script can be stopped, with turn_off', () async {
      final rec = _Recorder();
      expect(TriggerControls.forHaEntity(_entity('scene.movie'), sendAction: rec.send).onStop, isNull);
      expect(TriggerControls.forHaEntity(_entity('button.b'), sendAction: rec.send).onStop, isNull);
      await TriggerControls.forHaEntity(_entity('script.night', state: 'on'), sendAction: rec.send).onStop!();
      expect(rec.calls, [('script.night', 'script', 'turn_off', const <String, dynamic>{})]);
    });

    test('an entity without the capability has no action', () {
      final ctrl = TriggerControls.forHaEntity(_entity('scene.movie', capabilities: const {}));
      expect(ctrl.hasAny, isFalse);
    });

    test('the integration is not connected: the answer is no, not a hang', () async {
      expect(await UiIpcService.instance.sendHaActionForResult('scene.x', 'scene', 'turn_on'), isFalse);
      UiIpcService.instance.handleActionResult({'req_id': 'nobody', 'ok': true}); // no error for an unknown request
    });
  });

  group('the card', () {
    testWidgets('a tap does it once, and shows a short outline flash', (tester) async {
      final rec = _Recorder();
      await tester.pumpWidget(_card(_entity('scene.movie'), rec));
      await tester.tap(find.byKey(const Key('trigger_card_gesture')));
      await tester.pump();
      expect(rec.calls.length, 1);
      expect(find.byKey(const Key('trigger_flash_sent')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('trigger_flash_sent')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('when Home Assistant does not do it, the outline flashes rose', (tester) async {
      final rec = _Recorder()..ok = false;
      await tester.pumpWidget(_card(_entity('button.b'), rec));
      await tester.tap(find.byKey(const Key('trigger_card_gesture')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('trigger_flash_failed')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(find.byKey(const Key('trigger_flash_failed')), findsNothing);
    });

    testWidgets('a second tap within 500 ms is ignored, a later one is not', (tester) async {
      final rec = _Recorder();
      var now = DateTime(2026, 11, 29, 12);
      await tester.pumpWidget(_card(_entity('button.b'), rec, clock: () => now));
      Future<void> tap() async {
        await tester.tap(find.byKey(const Key('trigger_card_gesture')));
        await tester.pump(const Duration(milliseconds: 20));
      }

      await tap();
      now = now.add(const Duration(milliseconds: 200));
      await tap();
      expect(rec.calls.length, 1);
      now = now.add(const Duration(milliseconds: 600));
      await tap();
      expect(rec.calls.length, 2);
    });

    testWidgets('a tap on an unavailable entity does nothing; a never-pressed one (unknown) runs', (tester) async {
      final rec = _Recorder();
      await tester.pumpWidget(_card(_entity('scene.movie', state: 'unavailable'), rec));
      await tester.tap(find.byKey(const Key('trigger_card_gesture')));
      await tester.pump();
      expect(rec.calls, isEmpty);

      await tester.pumpWidget(_card(_entity('scene.movie', state: 'unknown'), rec));
      await tester.tap(find.byKey(const Key('trigger_card_gesture')));
      await tester.pump();
      expect(rec.calls.length, 1);
    });

    testWidgets('a restart button opens the popup on a tap instead of running', (tester) async {
      final rec = _Recorder();
      await tester.pumpWidget(_card(_entity('button.router', deviceClass: 'restart'), rec));
      await tester.tap(find.byKey(const Key('trigger_card_gesture')));
      await tester.pumpAndSettle();
      expect(rec.calls, isEmpty);
      expect(find.byKey(const Key('trigger_details_popup')), findsOneWidget);
      await tester.tap(find.byKey(const Key('trigger_popup_action_btn')));
      await tester.pump();
      expect(rec.calls.length, 1);
    });

    testWidgets('without remote control the card is just the read-only one', (tester) async {
      final rec = _Recorder();
      await tester.pumpWidget(_card(_entity('scene.movie', controllable: false), rec));
      expect(find.byKey(const Key('trigger_card_gesture')), findsNothing);
      expect(find.byKey(const Key('trigger_card_more_icon')), findsNothing);
      expect(find.byKey(const Key('inner')), findsOneWidget);
    });

    testWidgets('it keeps the size its tile gives it, and shows the popup badge', (tester) async {
      final rec = _Recorder();
      await tester.pumpWidget(_card(_entity('scene.movie'), rec));
      expect(tester.getSize(find.byKey(const Key('inner'))), const Size(170, 150));
      expect(find.byKey(const Key('trigger_card_more_icon')), findsOneWidget);
    });
  });

  group('the popup', () {
    Future<void> open(WidgetTester tester, HaEntityState ent, _Recorder rec) async {
      await tester.pumpWidget(_card(ent, rec));
      await tester.longPress(find.byKey(const Key('trigger_card_gesture')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('trigger_details_popup')), findsOneWidget);
    }

    testWidgets('shows when it last happened, and the button does it', (tester) async {
      final rec = _Recorder();
      await open(tester, _entity('scene.movie'), rec);
      expect(find.byKey(const Key('trigger_popup_title')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('trigger_popup_last_activity'))).data, contains('5 minutes'));
      expect(find.text(t('trigger.activate')), findsOneWidget);
      await tester.tap(find.byKey(const Key('trigger_popup_action_btn')));
      await tester.pump();
      expect(rec.calls, [('scene.movie', 'scene', 'turn_on', const <String, dynamic>{})]);
      await tester.pumpAndSettle(const Duration(seconds: 13)); // the inactivity timer closes it
    });

    testWidgets('never happened: says so', (tester) async {
      await open(tester, _entity('button.b', state: 'unknown'), _Recorder());
      expect(tester.widget<Text>(find.byKey(const Key('trigger_popup_last_activity'))).data, t('sensor.never'));
      expect(find.text(t('trigger.press')), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 13));
    });

    testWidgets('a script says when it last ran, from last_triggered', (tester) async {
      final ent = _entity('script.night', attributes: {'last_triggered': _ago(const Duration(minutes: 20))});
      await open(tester, ent, _Recorder());
      expect(tester.widget<Text>(find.byKey(const Key('trigger_popup_last_activity'))).data, contains('20 minutes'));
      expect(find.text(t('trigger.run')), findsOneWidget);
      expect(find.byKey(const Key('trigger_popup_stop_btn')), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 13));
    });

    testWidgets('a running script says Running and can be stopped', (tester) async {
      final rec = _Recorder();
      await open(tester, _entity('script.night', state: 'on'), rec);
      expect(find.byKey(const Key('trigger_popup_running')), findsOneWidget);
      await tester.tap(find.byKey(const Key('trigger_popup_stop_btn')));
      await tester.pump();
      expect(rec.calls, [('script.night', 'script', 'turn_off', const <String, dynamic>{})]);
      await tester.pumpAndSettle(const Duration(seconds: 13));
    });

    testWidgets('a refusal from Home Assistant is shown in the popup for a moment', (tester) async {
      final rec = _Recorder()..ok = false;
      await open(tester, _entity('scene.movie'), rec);
      await tester.tap(find.byKey(const Key('trigger_popup_action_btn')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('trigger_popup_failed')), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const Key('trigger_popup_failed')), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 13));
    });

    testWidgets('an unavailable entity cannot be run from it', (tester) async {
      final rec = _Recorder();
      await tester.pumpWidget(_card(_entity('scene.movie'), rec));
      await tester.longPress(find.byKey(const Key('trigger_card_gesture')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(_card(_entity('scene.movie', state: 'unavailable'), rec));
      await tester.pumpAndSettle();
    });
  });

  group('same layout as the read-only card', () {
    // Every text of the card: what it says, and where and how big it is.
    List<(String, Rect)> texts(WidgetTester tester) {
      final finder = find.byType(Text);
      return [
        for (var i = 0; i < finder.evaluate().length; i++)
          (
            tester.widget<Text>(finder.at(i)).data ?? tester.widget<Text>(finder.at(i)).textSpan?.toPlainText() ?? '',
            tester.getRect(finder.at(i)),
          ),
      ];
    }

    for (final id in ['button.b', 'input_button.b', 'scene.s', 'script.s']) {
      testWidgets('$id shows the same words in the same places at every size', (tester) async {
        final ent = _entity(id, attributes: {'last_triggered': _ago(const Duration(hours: 3))});
        for (final size in WidgetSize.values) {
          await tester.pumpWidget(_tile(ent, size, 'ha_sensor'));
          await tester.pump();
          final readOnly = texts(tester);
          expect(readOnly, isNotEmpty);
          expect(find.byKey(const Key('trigger_card_gesture')), findsNothing);

          await tester.pumpWidget(_tile(ent, size, 'ha_control'));
          await tester.pump();
          expect(find.byKey(const Key('trigger_card_gesture')), findsOneWidget, reason: '$id $size');
          expect(texts(tester), readOnly, reason: '$id $size');
          expect(tester.takeException(), isNull, reason: '$id $size');
        }
      });
    }
  });

  group('a script on the card', () {
    Future<List<String>> show(WidgetTester tester, HaEntityState ent, WidgetSize size) async {
      await tester.pumpWidget(_tile(ent, size, 'ha_sensor'));
      await tester.pump();
      return tester.widgetList<Text>(find.byType(Text)).map((w) => w.data ?? '').toList();
    }

    testWidgets('running: says Running', (tester) async {
      expect(await show(tester, _entity('script.s', state: 'on'), WidgetSize.medium), contains(t('script.running')));
    });

    testWidgets('idle: says how long ago it last ran, as a scene does', (tester) async {
      final ent = _entity('script.s', attributes: {'last_triggered': _ago(const Duration(minutes: 5))});
      expect((await show(tester, ent, WidgetSize.small)).join(' '), contains('5 minutes ago'));
    });

    testWidgets('never ran: says Never', (tester) async {
      expect(await show(tester, _entity('script.s'), WidgetSize.medium), contains(t('sensor.never')));
    });
  });

  group('the words that count time are drawn again every minute', () {
    testWidgets('MinuteTicker builds again on each tick and stops with its card', (tester) async {
      var builds = 0;
      await tester.pumpWidget(MaterialApp(
        home: MinuteTicker(
          period: const Duration(milliseconds: 100),
          builder: (_) {
            builds++;
            return const SizedBox();
          },
        ),
      ));
      expect(builds, 1);
      await tester.pump(const Duration(milliseconds: 100));
      expect(builds, 2);
      await tester.pump(const Duration(milliseconds: 100));
      expect(builds, 3);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1)); // no timer is left running
      expect(builds, 3);
    });

    testWidgets('a card of a time-telling entity has one; a plain sensor does not', (tester) async {
      await tester.pumpWidget(_tile(_entity('scene.s'), WidgetSize.medium, 'ha_sensor'));
      expect(find.byType(MinuteTicker), findsOneWidget);
      await tester.pumpWidget(_tile(_entity('sensor.temp', state: '21.5', deviceClass: 'temperature'), WidgetSize.medium, 'ha_sensor'));
      expect(find.byType(MinuteTicker), findsNothing);
    });
  });
}

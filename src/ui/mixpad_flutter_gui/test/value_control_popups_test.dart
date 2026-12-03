import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/value_control_popups.dart';

void main() {
  testWidgets('NumberControlPopup steps with debounce in box mode and renders slider in slider mode', (tester) async {
    final dispatched = <Map<String, dynamic>>[];

    final boxEnt = HaEntityState(
      entityId: 'input_number.temp',
      name: 'Target Temp',
      state: '20.0',
      unit: '°C',
      controllable: true,
      capabilities: const {'set_value'},
      attributes: const {'min': 10, 'max': 30, 'step': 0.5, 'mode': 'box'},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: NumberControlPopup(
          title: 'Target Temp',
          entity: boxEnt,
          accentColor: const Color(0xFF38BDF8),
          controls: NumberControls.forHaEntity(boxEnt, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('number_popup_slider')), findsNothing);

    await tester.tap(find.byKey(const Key('number_btn_inc')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(dispatched, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    expect(dispatched, [
      {'service': 'set_value', 'data': <String, dynamic>{'value': 20.5}},
    ]);

    final sliderEnt = HaEntityState(
      entityId: 'number.blind',
      name: 'Blind',
      state: '50',
      unit: '%',
      controllable: true,
      capabilities: const {'set_value'},
      attributes: const {'min': 0, 'max': 100, 'step': 5, 'mode': 'slider'},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: NumberControlPopup(
          title: 'Blind',
          entity: sliderEnt,
          accentColor: const Color(0xFF38BDF8),
          controls: NumberControls.forHaEntity(sliderEnt),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('number_popup_slider')), findsOneWidget);
  });

  testWidgets('SelectControlPopup renders options and dispatches select_option', (tester) async {
    final dispatched = <Map<String, dynamic>>[];
    final ent = HaEntityState(
      entityId: 'input_select.mode',
      name: 'Mode',
      state: 'Auto',
      controllable: true,
      capabilities: const {'select_option'},
      attributes: const {
        'options': ['Auto', 'Quiet', 'Turbo', 'Eco', 'Sleep', 'Away'],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SelectControlPopup(
          title: 'Mode',
          entity: ent,
          accentColor: const Color(0xFF38BDF8),
          controls: SelectControls.forHaEntity(ent, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Turbo'));
    expect(dispatched, [
      {'service': 'select_option', 'data': <String, dynamic>{'option': 'Turbo'}},
    ]);
  });

  testWidgets('DateTimeControlPopup handles leap-year clamping, 24h rollover, and explicit Set', (tester) async {
    final dispatched = <Map<String, dynamic>>[];
    final dtEnt = HaEntityState(
      entityId: 'input_datetime.event',
      name: 'Event',
      state: '2024-02-29 23:55:00',
      controllable: true,
      capabilities: const {'set_date', 'set_time'},
      attributes: const {'has_date': true, 'has_time': true},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: DateTimeControlPopup(
          title: 'Event',
          entity: dtEnt,
          accentColor: const Color(0xFF38BDF8),
          controls: DateTimeControls.forHaEntity(dtEnt, dispatch: (s, d) => dispatched.add({'service': s, 'data': d})),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('2024'), findsOneWidget);
    expect(find.text('02'), findsOneWidget);
    expect(find.text('29'), findsOneWidget);

    // Step year 2024 -> 2025 clamps Feb 29 -> Feb 28
    await tester.tap(find.byKey(const Key('dt_year_inc')));
    await tester.pump();
    expect(find.text('2025'), findsOneWidget);
    expect(find.text('28'), findsOneWidget);

    // Swipe to Time page and step 23:55 -> 00:00
    await tester.fling(find.byKey(const Key('datetime_popup_pages')), const Offset(-300, 0), 800);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('dt_hour_up')));
    await tester.tap(find.byKey(const Key('dt_min_up')));
    await tester.pump();

    expect(dispatched, isEmpty);
    await tester.tap(find.byKey(const Key('datetime_btn_set')));
    expect(dispatched, [
      {'service': 'set_datetime', 'data': <String, dynamic>{'date': '2025-02-28', 'time': '00:00:00'}},
    ]);
  });

  testWidgets('TileSlotPage keeps text read-only and adds tune badge to ha_control number/select', (tester) async {
    final numEnt = HaEntityState(
      entityId: 'input_number.temp',
      name: 'Temp',
      state: '20',
      controllable: true,
      capabilities: const {'set_value'},
    );
    final txtEnt = HaEntityState(
      entityId: 'input_text.note',
      name: 'Note',
      state: 'hello',
      controllable: false,
      capabilities: const {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TileSlotPage(
            pageConfig: PageConfig(
              id: 'p',
              title: 'Helpers',
              layout: SlotLayout.widgets,
              slots: [
                SlotConfig(widgetType: 'ha_control', entityId: 'input_number.temp', size: WidgetSize.small),
                SlotConfig(widgetType: 'ha_control', entityId: 'input_text.note', size: WidgetSize.small),
              ],
            ),
            haConnected: true,
            haEntities: {'input_number.temp': numEnt, 'input_text.note': txtEnt},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('number_card_badge')), findsOneWidget);
  });
}

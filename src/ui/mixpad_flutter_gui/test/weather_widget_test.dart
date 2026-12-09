import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';
import 'package:mixpad_flutter_gui/widgets/weather_widget.dart';
import 'support/ha_text.dart';

void main() {
  HaEntityState makeWeather({
    String condition = 'partlycloudy',
    Map<String, dynamic>? extraAttrs,
  }) {
    return HaEntityState(
      entityId: 'weather.saint_hyacinthe_forecast',
      name: 'Saint-Hyacinthe',
      state: condition,
      unit: '°C',
      attributes: {
        'temperature': 18.5,
        'temperature_unit': '°C',
        'temp_high': 22.0,
        'temp_low': 9.0,
        'apparent_temperature': 17.0,
        'humidity': 62,
        'wind_speed': 15,
        'wind_speed_unit': 'km/h',
        'pressure': 1013,
        'pressure_unit': 'hPa',
        ...?extraAttrs,
      },
    );
  }

  testWidgets('WeatherCard renders 1u, 2u, and 3u without overflow', (tester) async {
    for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
      final page = PageConfig(
        id: 'p_weather',
        title: size == WidgetSize.large ? '' : 'Weather',
        layout: SlotLayout.widgets,
        slots: [
          SlotConfig(
            entityId: 'weather.saint_hyacinthe_forecast',
            widgetType: 'weather',
            size: size,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 170,
                height: 320,
                child: TileSlotPage(
                  pageConfig: page,
                  haEntities: {'weather.saint_hyacinthe_forecast': makeWeather()},
                  haConnected: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('weather_card')), findsOneWidget);
      if (size == WidgetSize.small) {
        expect(tester.widget<WeatherAnimatedIcon>(find.byType(WeatherAnimatedIcon)).animate, isTrue);
      }
      expect(find.text('18.5°C'), findsOneWidget);
      expect(find.text(haWord('weather', 'partlycloudy')), findsOneWidget);
      expect(find.text('H:22°  L:9°'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('WeatherCard omits missing optional attributes cleanly', (tester) async {
    final sparse = HaEntityState(
      entityId: 'weather.minimal',
      name: 'Minimal',
      state: 'rainy',
      unit: '°C',
      attributes: const {
        'temperature': 11,
        'temperature_unit': '°C',
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 150,
            height: 200,
            child: WeatherCard(
              slot: SlotConfig(entityId: 'weather.minimal', widgetType: 'weather', size: WidgetSize.medium),
              entity: sparse,
              accentColor: const Color(0xFF38BDF8),
              hasCustomAccent: false,
              isUnlisted: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('11°C'), findsOneWidget);
    expect(find.text(haWord('weather', 'rainy')), findsOneWidget);
    expect(find.byIcon(Icons.water_drop_outlined), findsNothing);
    expect(find.byIcon(Icons.air), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('WeatherAnimatedIcon paints all weather conditions without error', (tester) async {
    const conditions = [
      'sunny',
      'clear-night',
      'partlycloudy',
      'cloudy',
      'rainy',
      'pouring',
      'lightning',
      'lightning-rainy',
      'snowy',
      'snowy-rainy',
      'hail',
      'windy',
      'windy-variant',
      'fog',
      'exceptional',
    ];
    for (final c in conditions) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: WeatherAnimatedIcon(condition: c, size: 64, animate: true),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Tapping WeatherCard opens forecast popup with swipe days, swipe up, and inactivity close', (tester) async {
    final tomorrow = DateTime.now().add(const Duration(days: 1)).toIso8601String();
    final entity = makeWeather(
      extraAttrs: {
        'forecast': [
          {
            'datetime': tomorrow,
            'condition': 'sunny',
            'temperature': 24,
            'templow': 12,
            'precipitation_probability': 10,
          },
        ],
      },
    );

    // 1. Tapping 2u opens popup on Current Day ("Now"), swipe left goes to Tomorrow, swipe up closes.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 170,
            height: 200,
            child: WeatherCard(
              slot: SlotConfig(entityId: entity.entityId, widgetType: 'weather', size: WidgetSize.medium),
              entity: entity,
              accentColor: const Color(0xFF38BDF8),
              hasCustomAccent: false,
              isUnlisted: false,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('weather_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const Key('weather_forecast_popup')), findsOneWidget);
    expect(find.text('Now'), findsOneWidget);

    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Tomorrow'), findsOneWidget);
    expect(find.text('24° / 12°'), findsOneWidget);

    await tester.fling(find.byKey(const Key('weather_forecast_popup')), const Offset(0, -160), 800);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('weather_forecast_popup')), findsNothing);

    // 2. Tapping 3u skips directly to Tomorrow, allows swiping back to Now, and auto-closes on inactivity.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 170,
            height: 320,
            child: WeatherCard(
              slot: SlotConfig(entityId: entity.entityId, widgetType: 'weather', size: WidgetSize.large),
              entity: entity,
              accentColor: const Color(0xFF38BDF8),
              hasCustomAccent: false,
              isUnlisted: false,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('weather_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const Key('weather_forecast_popup')), findsOneWidget);
    expect(find.text('Tomorrow'), findsOneWidget);

    await tester.fling(find.byType(PageView), const Offset(300, 0), 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Now'), findsOneWidget);

    await tester.pump(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('weather_forecast_popup')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Forecast popup uses condition_labels per day instead of current state label', (tester) async {
    final tomorrow = DateTime.now().add(const Duration(days: 1)).toIso8601String();
    final entity = HaEntityState(
      entityId: 'weather.demo_weather_south',
      state: 'sunny',
      name: 'Demo Weather',
      labels: const {'state': 'Ensoleillé'},
      attributes: {
        'temperature': 20,
        'temperature_unit': '°C',
        'condition_labels': const {'rainy': 'Pluvieux'},
        'forecast': [
          {'datetime': tomorrow, 'condition': 'rainy', 'temperature': 18, 'templow': 11},
        ],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 170,
            height: 200,
            child: WeatherCard(
              slot: SlotConfig(entityId: entity.entityId, widgetType: 'weather', size: WidgetSize.medium),
              entity: entity,
              accentColor: const Color(0xFF38BDF8),
              hasCustomAccent: false,
              isUnlisted: false,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('weather_card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Tomorrow'), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const Key('weather_forecast_popup')), matching: find.text('Pluvieux')),
      findsOneWidget,
    );
  });
}

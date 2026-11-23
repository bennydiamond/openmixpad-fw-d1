// Measures, for every state word Home Assistant has, whether the card clips it or scrolls it in French where it does not in
// English. Not part of the normal suite: it runs only when test/l10n_fit_config.json exists (tools/i18n/fit_report.sh writes it,
// with the device's font and the words, and builds the report from this test's output). See
// docs/architecture/localisation_e2e_test_plan.md, phase L5.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/models/layout_config.dart';
import 'package:mixpad_flutter_gui/widgets/marquee_text.dart';
import 'package:mixpad_flutter_gui/widgets/tile_slot_view.dart';

const _family = 'PingFang'; // the device's system font (measured: "Unlocked" at 20 px is 84 px wide on the LCD)

/// What a card does with one piece of text.
class _Node {
  final String text;
  final String kind; // fit | wrap | scroll | ellipsis
  final double natural;
  final double box;
  final int lines;
  final double scale; // below 1: a FittedBox drew the text smaller
  const _Node(this.text, this.kind, this.natural, this.box, this.lines, [this.scale = 1]);
  Map<String, Object> toJson() =>
      {'text': text, 'kind': kind, 'natural': natural.round(), 'box': box.round(), 'lines': lines, 'scale': double.parse(scale.toStringAsFixed(2))};
}

int _severity(String kind) => switch (kind) {
      'fit' => 0,
      'wrap' => 1,
      'shrink' => 2, // a FittedBox scales the text down: it fits, smaller
      'scroll' => 3,
      'ellipsis' => 4,
      _ => 5,
    };

/// Extra attributes a card needs to draw its fullest line (a cover with a position makes `Open • 65%`).
Map<String, dynamic> _attrsFor(String domain, String state) => switch (domain) {
      'climate' => {'current_temperature': 21, 'temperature': 22, 'hvac_action': '', 'hvac_modes': ['off', 'heat', 'cool']},
      'weather' => {'temperature': 12, 'humidity': 50, 'temperature_unit': '°C'},
      'cover' => {'current_position': 65},
      'valve' => {'current_position': 65, 'reports_position': true},
      'fan' => {'percentage': 50},
      'media_player' => {'media_title': 'Song', 'media_artist': 'Artist', 'volume_level': 0.4},
      'vacuum' => {'battery_level': 80, 'fan_speed': 'medium'},
      'water_heater' => {'current_temperature': 45, 'temperature': 50, 'operation_mode': state},
      'humidifier' => {'current_humidity': 40, 'humidity': 55},
      'update' => {'installed_version': '1.0', 'latest_version': '1.1'},
      'geo_location' => {'unit_of_measurement': 'km', 'source': 'x'},
      _ => <String, dynamic>{},
    };

void main() {
  final configFile = File('test/l10n_fit_config.json');
  final skip = !configFile.existsSync(); // only scripts/i18n.sh fit writes the config

  testWidgets('French words that clip or scroll where the English ones do not', (tester) async {
    final config = jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
    final out = Directory(config['out'] as String)..createSync(recursive: true);
    final en = Map<String, String>.from(config['en'] as Map);
    final fr = Map<String, String>.from(config['fr'] as Map);

    final bytes = File(config['font'] as String).readAsBytesSync();
    final loader = FontLoader(_family)..addFont(Future.value(ByteData.view(bytes.buffer)));
    await tester.runAsync(loader.load);
    final iconPath = config['icons'] as String?;
    if (iconPath != null && File(iconPath).existsSync()) {
      final iconBytes = File(iconPath).readAsBytesSync();
      final icons = FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(iconBytes.buffer)));
      await tester.runAsync(icons.load);
    }
    MarqueeText.measureStyleHook = (s) => s.copyWith(fontFamily: _family);
    addTearDown(() => MarqueeText.measureStyleHook = null);

    final theme = ThemeData.dark().copyWith(
      scaffoldBackgroundColor: Colors.black,
      primaryColor: const Color(0xFFFF9500),
      textTheme: ThemeData.dark().textTheme.apply(fontFamily: _family),
      primaryTextTheme: ThemeData.dark().primaryTextTheme.apply(fontFamily: _family),
    );

    var overflowPx = 0.0;
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      final m = RegExp(r'overflowed by ([0-9.]+) pixels').firstMatch(details.exceptionAsString());
      if (m != null) {
        overflowPx = double.parse(m.group(1)!) > overflowPx ? double.parse(m.group(1)!) : overflowPx;
      } else {
        previous?.call(details);
      }
    };
    addTearDown(() => FlutterError.onError = previous);

    final boundaryKey = GlobalKey();
    Future<(List<_Node>, double, Uint8List?)> render(String entityId, HaEntityState entity, WidgetSize size, String word, bool png) async {
      overflowPx = 0;
      final slot = SlotConfig(entityId: entityId, widgetType: 'sensor', size: size, title: '');
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: Container(
                  color: Colors.black,
                  width: 170,
                  height: 320,
                  child: TileSlotPage(
                    pageConfig: PageConfig(id: 'p', title: '', layout: SlotLayout.widgets, slots: [slot]),
                    haEntities: {entityId: entity},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      final nodes = <_Node>[];
      final marquees = find.byType(MarqueeText);
      for (final el in marquees.evaluate()) {
        final w = el.widget as MarqueeText;
        if (!w.text.contains(word)) continue;
        final box = tester.getSize(find.byWidget(w).first).width;
        final tp = TextPainter(
          text: TextSpan(text: w.text, style: MarqueeText.measureStyleHook!(w.style)),
          maxLines: 1,
          textDirection: TextDirection.ltr,
        )..layout();
        final over = tp.width - box > 1.0;
        nodes.add(_Node(w.text, over ? (w.active ? 'scroll' : 'ellipsis') : 'fit', tp.width, box, 1));
      }
      for (final el in find.byType(Text).evaluate()) {
        final w = el.widget as Text;
        final data = w.data ?? w.textSpan?.toPlainText() ?? '';
        if (!data.contains(word)) continue;
        if (find.descendant(of: marquees, matching: find.byWidget(w)).evaluate().isNotEmpty) continue;
        final rich = find.descendant(of: find.byWidget(w).first, matching: find.byType(RichText));
        if (rich.evaluate().isEmpty) continue;
        final p = tester.renderObject<RenderParagraph>(rich.first);
        final lines = (TextPainter(text: p.text, textDirection: TextDirection.ltr, maxLines: w.maxLines)..layout(maxWidth: p.size.width))
            .computeLineMetrics()
            .length;
        var scale = 1.0;
        final fitted = find.ancestor(of: find.byWidget(w).first, matching: find.byType(FittedBox));
        if (fitted.evaluate().isNotEmpty) {
          final rb = tester.renderObject<RenderFittedBox>(fitted.first);
          final child = rb.child;
          if (child != null && child.size.width > 0 && child.size.height > 0) {
            scale = [rb.size.width / child.size.width, rb.size.height / child.size.height, 1.0].reduce((a, b) => a < b ? a : b);
          }
        }
        final kind = p.didExceedMaxLines ? 'ellipsis' : (lines > 1 ? 'wrap' : (scale < 0.97 ? 'shrink' : 'fit'));
        // The width the text would need on one line, to say by how much it is too wide.
        final natural = (TextPainter(text: p.text, textDirection: TextDirection.ltr, maxLines: 1)..layout()).width;
        nodes.add(_Node(data, kind, natural, p.size.width, lines, scale));
      }
      Uint8List? shot;
      if (png) {
        final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));
        shot = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          return data!.buffer.asUint8List();
        });
      }
      return (nodes, overflowPx, shot);
    }

    String worst(List<_Node> nodes) =>
        nodes.isEmpty ? 'none' : nodes.map((n) => n.kind).reduce((a, b) => _severity(a) >= _severity(b) ? a : b);

    final results = <Map<String, Object?>>[];
    final keys = en.keys.toList()..sort();
    for (final key in keys) {
      final frWord = fr[key];
      if (frWord == null || frWord == en[key]) continue; // no French word, or the same word
      final parts = key.split('.'); // component.<domain>.entity_component.<dc|_>.(state|state_attributes...)
      final domain = parts[1];
      final deviceClass = parts[3] == '_' ? '' : parts[3];
      final isAttribute = parts.contains('state_attributes');
      final attribute = isAttribute ? parts[parts.indexOf('state_attributes') + 1] : 'state';
      final value = parts.last;
      final entityId = '$domain.fit';
      for (final size in [WidgetSize.small, WidgetSize.medium, WidgetSize.large]) {
        HaEntityState entity(String word) {
          final attrs = _attrsFor(domain, value);
          var state = value;
          final labels = <String, String>{};
          if (isAttribute) {
            attrs[attribute == 'hvac_action' ? 'hvac_action' : 'action'] = value;
            state = domain == 'climate' ? 'heat' : 'on';
            labels[attribute] = word;
          } else {
            labels['state'] = word;
          }
          return HaEntityState(
            entityId: entityId,
            name: 'Living room',
            state: state,
            deviceClass: deviceClass,
            attributes: attrs,
            labels: labels,
          );
        }

        final enRender = await render(entityId, entity(en[key]!), size, en[key]!, true);
        final frRender = await render(entityId, entity(frWord), size, frWord, true);
        if (enRender.$1.isEmpty && frRender.$1.isEmpty) {
          results.add({'key': key, 'size': size.name, 'shown': false});
          continue;
        }
        var enKind = worst(enRender.$1);
        var frKind = worst(frRender.$1);
        if (enRender.$2 > 0) enKind = 'overflow';
        if (frRender.$2 > 0) frKind = 'overflow';
        final divergent = _severity(frKind) > _severity(enKind) && _severity(frKind) >= _severity('shrink');
        final stem = '${domain}_${deviceClass.isEmpty ? '_' : deviceClass}_${attribute}_${value}_${size.name}'.replaceAll(RegExp('[^A-Za-z0-9_]'), '-');
        final record = <String, Object?>{
          'key': key,
          'domain': domain,
          'device_class': deviceClass,
          'attribute': attribute,
          'value': value,
          'size': size.name,
          'shown': true,
          'en': {'word': en[key], 'kind': enKind, 'overflow_px': enRender.$2, 'nodes': enRender.$1.map((n) => n.toJson()).toList()},
          'fr': {'word': frWord, 'kind': frKind, 'overflow_px': frRender.$2, 'nodes': frRender.$1.map((n) => n.toJson()).toList()},
          'divergent': divergent,
        };
        if (divergent) {
          File('${out.path}/$stem.en.png').writeAsBytesSync(enRender.$3!);
          File('${out.path}/$stem.fr.png').writeAsBytesSync(frRender.$3!);
          record['png'] = stem;
        }
        results.add(record);
      }
    }
    File('${out.path}/results.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(results));
    // ignore: avoid_print
    print('l10n fit: ${results.length} measurements, ${results.where((r) => r['divergent'] == true).length} diverge');
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));
}

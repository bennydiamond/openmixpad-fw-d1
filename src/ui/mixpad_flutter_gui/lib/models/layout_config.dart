import '../l10n/ha_words.dart';

enum SlotLayout { widgets, full1, split2, stacked3, testSlider }

enum WidgetSize { small, medium, large }

enum PageJustify { top, center, bottom, split }

/// One step of a value-based colour rule: [color] (an accent name or `#RRGGBB`) applies from [at] up, until the next band
/// starts. The first band has no [at]: it covers everything below the second one.
class ColorBand {
  final double? at;
  final String color;
  const ColorBand({this.at, required this.color});
}

/// A widget's colour settings. [bands] colour the icon and value by the entity's numeric state (sorted by `at`, the first
/// without one); [states] give a colour to each state by its key (`on`, `off`, an enum sensor's option...); with [tint] the
/// card's outline and background take the colour too. `unavailable` and `unknown` never take a colour.
class SlotColors {
  final List<ColorBand> bands;
  final Map<String, String> states;
  final bool tint;

  /// What the bands follow: null or "state" is the entity's state, else the key of a numeric attribute (a climate's
  /// `current_temperature`, a cover's `current_position`).
  final String? source;
  const SlotColors({this.bands = const [], this.states = const {}, this.tint = false, this.source});

  /// The colour name or hex of the band the entity's reading falls in (the state, or the attribute named by [source]), or
  /// null when there are no bands or the reading is missing or not a number.
  String? bandColorFor(HaEntityState e) {
    if (bands.isEmpty) return null;
    // An outage is never dressed up, even if the entity still carries the last reading.
    final st = e.state.trim().toLowerCase();
    if (st == 'unavailable' || st == 'unknown') return null;
    final src = source;
    if (src == null || src == 'state') return colorFor(e.state);
    final v = e.attributes[src];
    if (v is num) return colorFor(v.toString());
    if (v is String) return colorFor(v);
    return null;
  }

  /// The colour name or hex set for [key], or null when none is set (or the key is unavailable or unknown).
  String? stateColorFor(String key) {
    final k = key.trim();
    final l = k.toLowerCase();
    if (k.isEmpty || l == 'unavailable' || l == 'unknown') return null;
    return states[k];
  }

  /// The colour name or hex of the band [state] falls in, or null when the state is not a number or there are no bands.
  String? colorFor(String state) {
    if (bands.isEmpty) return null;
    final v = double.tryParse(state.trim());
    if (v == null || v.isNaN || v.isInfinite) return null;
    String? hit;
    for (final b in bands) {
      final at = b.at;
      if (at == null || v >= at) hit = b.color;
    }
    return hit;
  }

  static SlotColors? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final bands = <ColorBand>[];
    final list = raw['bands'];
    if (list is List) {
      for (final b in list) {
        if (b is! Map) continue;
        final color = b['color'];
        if (color is! String || color.isEmpty) continue;
        final at = b['at'];
        bands.add(ColorBand(at: at is num ? at.toDouble() : null, color: color));
      }
      bands.sort((a, b) => (a.at ?? double.negativeInfinity).compareTo(b.at ?? double.negativeInfinity));
    }
    final states = <String, String>{};
    final map = raw['states'];
    if (map is Map) {
      map.forEach((k, v) {
        if (k is String && v is String && v.isNotEmpty) states[k] = v;
      });
    }
    if (bands.isEmpty && states.isEmpty) return null;
    final src = raw['source'];
    return SlotColors(bands: bands, states: states, tint: raw['tint'] == true, source: src is String && src.isNotEmpty ? src : null);
  }
}

/// How a card lays out what it shows, chosen per widget in the web console. The names are the ones in `ui.pages`; which
/// size has which is in `uiSlotLayouts` (`configd/daemon.go`) too.
enum CardLayout {
  /// The default of the size: [bigNumber] or [left] on 1u, [left] on 2u and 3u.
  automatic(''),

  /// The icon beside the text.
  row('row'),

  /// Everything together in the middle of the card.
  centered('centered'),

  /// The icon at the top and the text at the bottom, both centred.
  centeredTall('centered_tall'),

  /// The icon at the top left, the text at the bottom.
  left('left'),

  /// The number beside the icon.
  bigNumber('big_number'),

  /// A small icon, the name in the middle, the value as large as the width allows.
  giant('giant'),

  /// The icon and the name at the top, the value in the middle, a row for each detail.
  table('table'),

  /// A large faint icon behind the text; a picture fills the card.
  behind('behind');

  final String id;
  const CardLayout(this.id);

  static const Map<WidgetSize, Set<CardLayout>> ofSize = {
    WidgetSize.small: {row, centered, left, bigNumber, behind},
    WidgetSize.medium: {centered, left, centeredTall, giant, behind},
    WidgetSize.large: {centered, left, table, centeredTall, behind},
  };

  /// The layout named [id], or [automatic] when a card of [size] has none of that name.
  static CardLayout parse(Object? id, WidgetSize size) =>
      ofSize[size]!.firstWhere((l) => l.id == id, orElse: () => automatic);
}

class SlotConfig {
  final String entityId;
  final String widgetType; // 'local_control', 'local_sensor', 'ha_control', or 'ha_sensor'
  final WidgetSize size;
  final String title;
  final String icon;
  final String accent;
  final CardLayout layout;

  /// Colour rule by the entity's numeric state; null when the widget has none.
  final SlotColors? colors;

  /// Preset opening percentage (`1..100`) used on long-press open for variable valves.
  final int? valvePresetPct;

  SlotConfig({
    required this.entityId,
    required this.widgetType,
    this.size = WidgetSize.small,
    this.title = '',
    this.icon = '',
    this.accent = '',
    this.layout = CardLayout.automatic,
    this.colors,
    this.valvePresetPct,
  });

  bool get isLocalControl => widgetType == 'local_control';

  bool get isLocalSensor => widgetType == 'local_sensor';

  bool get isHaControl => widgetType == 'ha_control';

  bool get isHaSensor => widgetType == 'ha_sensor';

  /// The local light widget: drives this device's own light under openmixpad.light.
  bool get isDeviceLight => isLocalControl && entityId == 'openmixpad.light';

  /// The local media player widget: drives this device's own speaker/player under openmixpad.media_player.
  bool get isDeviceMediaPlayer => isLocalControl && entityId == 'openmixpad.media_player';

  int get weight {
    switch (size) {
      case WidgetSize.small:
        return 1;
      case WidgetSize.medium:
        return 2;
      case WidgetSize.large:
        return 3;
    }
  }

  bool get isWeather => widgetType == 'weather' || entityId.startsWith('weather.');

  bool get isClimate => widgetType == 'climate' || entityId.startsWith('climate.');

  bool get isLock => widgetType == 'lock' || entityId.startsWith('lock.');

  bool get isCover => widgetType == 'cover' || entityId.startsWith('cover.');

  bool get isAlarm => widgetType == 'alarm_control_panel' || entityId.startsWith('alarm_control_panel.');

  bool get isVacuum => widgetType == 'vacuum' || entityId.startsWith('vacuum.');

  bool get isLawnMower => widgetType == 'lawn_mower' || entityId.startsWith('lawn_mower.');

  bool get isPerson =>
      widgetType == 'person' || entityId.startsWith('person.') || entityId.startsWith('device_tracker.');

  bool get isMediaPlayer => widgetType == 'media_player' || entityId.startsWith('media_player.');

  bool get isRemoteLight => entityId.startsWith('light.');

  bool get isCalendar => widgetType == 'calendar' || entityId.startsWith('calendar.');

  bool get isTodo => widgetType == 'todo' || entityId.startsWith('todo.');

  bool get isTimer => widgetType == 'timer' || entityId.startsWith('timer.');

  bool get isCounter => widgetType == 'counter' || entityId.startsWith('counter.');

  bool get isSiren => widgetType == 'siren' || entityId.startsWith('siren.');

  bool get isRemote => widgetType == 'remote' || entityId.startsWith('remote.');

  bool get isUpdate => widgetType == 'update' || entityId.startsWith('update.');

  bool get isNumber =>
      widgetType == 'number' ||
      widgetType == 'input_number' ||
      entityId.startsWith('number.') ||
      entityId.startsWith('input_number.');

  bool get isSelect =>
      widgetType == 'select' ||
      widgetType == 'input_select' ||
      entityId.startsWith('select.') ||
      entityId.startsWith('input_select.');

  bool get isDateTimeHelper =>
      widgetType == 'date' ||
      widgetType == 'time' ||
      widgetType == 'datetime' ||
      widgetType == 'input_datetime' ||
      entityId.startsWith('date.') ||
      entityId.startsWith('time.') ||
      entityId.startsWith('datetime.') ||
      entityId.startsWith('input_datetime.');

  bool get isFan => widgetType == 'fan' || entityId.startsWith('fan.');

  bool get isHumidifier => widgetType == 'humidifier' || entityId.startsWith('humidifier.');

  bool get isCamera => widgetType == 'camera' || entityId.startsWith('camera.') || entityId.startsWith('image.');

  bool get isAirQuality => widgetType == 'air_quality' || entityId.startsWith('air_quality.');

  bool get isValve => widgetType == 'valve' || entityId.startsWith('valve.');

  bool get isWaterHeater => widgetType == 'water_heater' || entityId.startsWith('water_heater.');

  bool get isSwitchToggle =>
      widgetType == 'switch' ||
      widgetType == 'input_boolean' ||
      widgetType == 'automation' ||
      entityId.startsWith('switch.') ||
      entityId.startsWith('input_boolean.') ||
      entityId.startsWith('automation.');

  /// A one-shot Home Assistant entity: a button, an input button, a scene or a script.
  bool get isTrigger =>
      entityId.startsWith('button.') ||
      entityId.startsWith('input_button.') ||
      entityId.startsWith('scene.') ||
      entityId.startsWith('script.');

  bool get isControl => isHaControl;

  factory SlotConfig.fromJson(Map<String, dynamic> json) {
    final sizeStr = json['size'] as String? ?? 'small';
    WidgetSize size = WidgetSize.small;
    if (sizeStr == 'medium') size = WidgetSize.medium;
    if (sizeStr == 'large') size = WidgetSize.large;

    return SlotConfig(
      entityId: json['entity_id'] as String? ?? '',
      widgetType: json['widget_type'] as String? ?? 'ha_sensor',
      size: size,
      title: json['title'] as String? ?? '',
      icon: json['icon'] as String? ?? '',
      accent: json['accent'] as String? ?? '',
      layout: CardLayout.parse(json['layout'], size),
      colors: SlotColors.fromJson(json['colors']),
      valvePresetPct: (json['valve_preset_pct'] as num?)?.round().clamp(1, 100),
    );
  }

  Map<String, dynamic> toJson() => {
        'entity_id': entityId,
        'widget_type': widgetType,
        'size': size == WidgetSize.large ? 'large' : (size == WidgetSize.medium ? 'medium' : 'small'),
        'title': title,
        'icon': icon,
        if (accent.isNotEmpty) 'accent': accent,
        if (layout != CardLayout.automatic) 'layout': layout.id,
        if (valvePresetPct != null) 'valve_preset_pct': valvePresetPct,
        if (colors != null)
          'colors': {
            if (colors!.bands.isNotEmpty)
              'bands': [
                for (final b in colors!.bands) {if (b.at != null) 'at': b.at, 'color': b.color},
              ],
            if (colors!.source != null) 'source': colors!.source,
            if (colors!.states.isNotEmpty) 'states': colors!.states,
            if (colors!.tint) 'tint': true,
          },
      };
}

class PageConfig {
  final String id;
  final String title;
  final SlotLayout layout;
  final PageJustify justify;
  final List<SlotConfig> slots;

  PageConfig({
    required this.id,
    required this.title,
    required this.layout,
    this.justify = PageJustify.top,
    required this.slots,
  });

  factory PageConfig.fromJson(Map<String, dynamic> json) {
    final layoutStr = json['layout'] as String? ?? 'widgets';
    SlotLayout layout = SlotLayout.widgets;
    if (layoutStr == 'full_1') layout = SlotLayout.full1;
    if (layoutStr == 'split_2') layout = SlotLayout.split2;
    if (layoutStr == 'stacked_3') layout = SlotLayout.stacked3;
    if (layoutStr == 'test_slider') layout = SlotLayout.testSlider;

    final justifyStr = json['justify'] as String? ?? 'top';
    PageJustify justify = PageJustify.top;
    if (justifyStr == 'center') justify = PageJustify.center;
    if (justifyStr == 'bottom') justify = PageJustify.bottom;
    if (justifyStr == 'split') justify = PageJustify.split;

    final rawSlots = json['slots'] as List<dynamic>? ?? [];
    return PageConfig(
      id: json['id'] as String? ?? 'page',
      title: json['title'] as String? ?? 'Page',
      layout: layout,
      justify: justify,
      slots: rawSlots.map((s) => SlotConfig.fromJson(s as Map<String, dynamic>)).toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'layout': layout == SlotLayout.full1
            ? 'full_1'
            : (layout == SlotLayout.stacked3
                ? 'stacked_3'
                : (layout == SlotLayout.split2
                    ? 'split_2'
                    : (layout == SlotLayout.testSlider ? 'test_slider' : 'widgets'))),
        'justify': justify.name,
        'slots': slots.map((s) => s.toJson()).toList(),
      };
}

class UiLayout {
  final List<PageConfig> pages;

  UiLayout({required this.pages});

  factory UiLayout.fromJson(Map<String, dynamic> json) {
    final rawPages = json['pages'] as List<dynamic>? ?? [];
    return UiLayout(
      pages: rawPages.map((p) => PageConfig.fromJson(p as Map<String, dynamic>)).toList(),
    );
  }

  static PageConfig defaultMainPage() {
    return PageConfig(
      id: 'page_0',
      title: '',
      layout: SlotLayout.widgets,
      justify: PageJustify.center,
      slots: [
        SlotConfig(entityId: 'openmixpad.light', widgetType: 'local_control', size: WidgetSize.large),
      ],
    );
  }

  /// A new or reset device has page 0 only. The performance test page (`SlotLayout.testSlider`) is still there for a
  /// layout that asks for it, but is no longer part of the default.
  static UiLayout defaultLayout() {
    return UiLayout(pages: const []);
  }
}

/// Where `mixpad_webd` writes the scaled pictures (a RAM disk).
const String kPictureDir = '/tmp/mixpad_pictures/';

Map<String, String> _labelsFrom(Object? raw) {
  if (raw is! Map) return const {};
  final out = <String, String>{};
  raw.forEach((k, v) {
    if (k is String && v is String && v.trim().isNotEmpty) out[k] = v.trim();
  });
  return out;
}

/// The words Home Assistant gave for an entity (none for a missing entity).
Map<String, String> wordsOf(HaEntityState? e) => e?.labels ?? const {};

class HaEntityState {
  final String entityId;
  final String name;
  final String state;
  final String unit;
  final String deviceClass;
  final String stateClass;
  final String icon;
  final String iconSvg;
  final Map<String, dynamic> attributes;
  final String lastChanged;
  final bool readonlyAllowed;
  final bool controllable;
  final Set<String> capabilities;

  final Map<String, String> _live;

  /// Home Assistant's own words for the state and for the attributes whose value is a word (`state`, `hvac_action`, `action`),
  /// in the language the device is set to, as it sent them with the entity. Never any for an unavailable or unknown entity: an
  /// outage is not given a word, even if a stale one arrives. (The cards fall back on the device's copy of Home Assistant's
  /// English, `haEnglishWord`, when there is none.)
  Map<String, String> get labels {
    final s = state.trim().toLowerCase();
    if (s.isEmpty || s == 'unavailable' || s == 'unknown') return const {};
    // Our wording in place of Home Assistant's English for a few keys (src/i18n/ha_words.en.overrides.json) is applied here, once,
    // so every card and the editor's preview read the same word for the same state.
    final word = _live['state'];
    if (word == null || word.isEmpty) return _live;
    final ours = keepOurWording(entityId, deviceClass, 'state', s, word);
    return ours == word ? _live : {..._live, 'state': ours};
  }

  /// The word for the state: Home Assistant's live one, else the copy of its English for this domain and device class, else
  /// [fallback].
  String stateWord(String fallback) {
    final value = state.trim().toLowerCase();
    final live = labels['state'];
    if (live != null && live.isNotEmpty) return live;
    return haEnglishWord(entityId, deviceClass, 'state', value) ?? fallback;
  }

  /// The word Home Assistant gave for [key] ("state", "hvac_action"...), or [fallback] (the card's own English).
  String word(String key, String fallback) {
    final w = labels[key];
    return w == null || w.isEmpty ? fallback : w;
  }

  /// The small avatar of a person / device_tracker: a JPEG the device has already scaled and written to a RAM file.
  /// Null when there is none. A new picture has a new path, so the path alone says when to load again.
  final String? picturePath;

  const HaEntityState({
    required this.entityId,
    this.name = '',
    this.state = '',
    this.unit = '',
    this.deviceClass = '',
    this.stateClass = '',
    this.icon = '',
    this.iconSvg = '',
    this.attributes = const {},
    this.lastChanged = '',
    this.readonlyAllowed = true,
    this.controllable = false,
    this.capabilities = const {},
    Map<String, String> labels = const {},
    this.picturePath,
  }) : _live = labels;

  factory HaEntityState.fromJson(Map<String, dynamic> json) {
    final rawAttrs = json['attributes'];
    String? picturePath;
    if (rawAttrs is Map<String, dynamic>) {
      final p = rawAttrs['picture_file'];
      // Only files the device itself wrote: never load a path from anywhere else.
      if (p is String && p.startsWith(kPictureDir) && !p.contains('..')) picturePath = p;
    }
    final rawCaps = json['capabilities'];
    final caps = rawCaps is List
        ? rawCaps.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty).toSet()
        : const <String>{};
    return HaEntityState(
      entityId: json['entity_id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      state: json['state']?.toString() ?? '',
      unit: json['unit']?.toString() ?? '',
      deviceClass: json['device_class']?.toString() ?? '',
      stateClass: json['state_class']?.toString() ?? '',
      icon: json['icon']?.toString() ?? '',
      iconSvg: json['icon_svg']?.toString() ?? '',
      attributes: rawAttrs is Map<String, dynamic> ? rawAttrs : const {},
      lastChanged: json['last_changed']?.toString() ?? '',
      readonlyAllowed: json['readonly_allowed'] is bool ? json['readonly_allowed'] as bool : true,
      controllable: json['controllable'] == true,
      capabilities: caps,
      labels: _labelsFrom(json['labels']),
      picturePath: picturePath,
    );
  }
}

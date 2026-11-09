enum SlotLayout { full1, split2, stacked3 }

class SlotConfig {
  final String entityId;
  final String widgetType; // 'dimmer', 'switch', 'climate', 'sensor', 'cover'
  final String title;
  final String icon;

  SlotConfig({
    required this.entityId,
    required this.widgetType,
    this.title = '',
    this.icon = '',
  });

  factory SlotConfig.fromJson(Map<String, dynamic> json) {
    return SlotConfig(
      entityId: json['entity_id'] as String? ?? '',
      widgetType: json['widget_type'] as String? ?? 'switch',
      title: json['title'] as String? ?? '',
      icon: json['icon'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'entity_id': entityId,
    'widget_type': widgetType,
    'title': title,
    'icon': icon,
  };
}

class PageConfig {
  final String id;
  final String title;
  final SlotLayout layout;
  final List<SlotConfig> slots;

  PageConfig({
    required this.id,
    required this.title,
    required this.layout,
    required this.slots,
  });

  factory PageConfig.fromJson(Map<String, dynamic> json) {
    final layoutStr = json['layout'] as String? ?? 'split_2';
    SlotLayout layout = SlotLayout.split2;
    if (layoutStr == 'full_1') layout = SlotLayout.full1;
    if (layoutStr == 'stacked_3') layout = SlotLayout.stacked3;

    final rawSlots = json['slots'] as List<dynamic>? ?? [];
    return PageConfig(
      id: json['id'] as String? ?? 'page',
      title: json['title'] as String? ?? 'Page',
      layout: layout,
      slots: rawSlots.map((s) => SlotConfig.fromJson(s as Map<String, dynamic>)).toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'layout': layout == SlotLayout.full1 ? 'full_1' : (layout == SlotLayout.stacked3 ? 'stacked_3' : 'split_2'),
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

  static UiLayout defaultLayout() {
    return UiLayout(
      pages: [
        PageConfig(
          id: 'page_1',
          title: 'Favorites',
          layout: SlotLayout.split2,
          slots: [
            SlotConfig(entityId: 'light.porch', widgetType: 'switch', title: 'Porch Light', icon: 'lightbulb'),
            SlotConfig(entityId: 'climate.living_room', widgetType: 'climate', title: 'Thermostat', icon: 'thermostat'),
          ],
        ),
        PageConfig(
          id: 'page_2',
          title: 'Sensors',
          layout: SlotLayout.stacked3,
          slots: [
            SlotConfig(entityId: 'cover.garage', widgetType: 'cover', title: 'Garage Door', icon: 'garage'),
            SlotConfig(entityId: 'sensor.outdoor_temp', widgetType: 'sensor', title: 'Outdoor Temp', icon: 'wb_sunny'),
            SlotConfig(entityId: 'fan.living_room', widgetType: 'switch', title: 'Living Fan', icon: 'mode_fan'),
          ],
        ),
      ],
    );
  }
}


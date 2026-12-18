/// Model for Camera & Media Overlay Bundles configured in `ui.camera_bundles`.
class CameraOverlaySlot {
  final String entityId;
  final String label;

  const CameraOverlaySlot({
    required this.entityId,
    this.label = '',
  });

  factory CameraOverlaySlot.fromJson(Map<String, dynamic> json) {
    return CameraOverlaySlot(
      entityId: (json['entity_id'] ?? '').toString().trim(),
      label: (json['label'] ?? '').toString().trim(),
    );
  }
}

class CameraOverlayBundle {
  final bool showOn3u;
  final List<CameraOverlaySlot> slots;

  const CameraOverlayBundle({
    this.showOn3u = false,
    this.slots = const [],
  });

  factory CameraOverlayBundle.fromJson(Map<String, dynamic> json) {
    final rawSlots = json['slots'];
    final slots = <CameraOverlaySlot>[];
    if (rawSlots is List) {
      for (final item in rawSlots) {
        if (item is Map<String, dynamic>) {
          final slot = CameraOverlaySlot.fromJson(item);
          if (slot.entityId.contains('.')) {
            slots.add(slot);
            if (slots.length >= 2) break;
          }
        } else if (item is Map) {
          final slot = CameraOverlaySlot.fromJson(Map<String, dynamic>.from(item));
          if (slot.entityId.contains('.')) {
            slots.add(slot);
            if (slots.length >= 2) break;
          }
        }
      }
    }
    return CameraOverlayBundle(
      showOn3u: json['show_on_3u'] == true,
      slots: List.unmodifiable(slots),
    );
  }
}

Map<String, CameraOverlayBundle> parseCameraOverlayBundles(dynamic raw) {
  if (raw is! Map) return const {};
  final out = <String, CameraOverlayBundle>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString().trim();
    if (!key.contains('.')) continue;
    final val = entry.value;
    if (val is Map<String, dynamic>) {
      out[key] = CameraOverlayBundle.fromJson(val);
    } else if (val is Map) {
      out[key] = CameraOverlayBundle.fromJson(Map<String, dynamic>.from(val));
    }
  }
  return Map.unmodifiable(out);
}

import 'package:flutter/foundation.dart';

import '../models/layout_config.dart';

/// The Home Assistant entities the device knows, with one notifier per entity so that a change rebuilds only the
/// cards that show it.
///
/// `mixpad_uid` sends the whole set to a client that connects ([apply]) and then only the entities that changed
/// ([merge]). Both compare each entity with the one it replaces (by its JSON), keep the same [HaEntityState] object
/// for an unchanged one, and notify only for those that changed.
class HaEntityStore {
  final ValueNotifier<Map<String, HaEntityState>> _all = ValueNotifier(const {});
  final Map<String, Map<String, dynamic>> _raw = {};
  final Map<String, ValueNotifier<HaEntityState?>> _byId = {};

  /// The whole set; notifies once per [apply] or [clear] that changed anything.
  ValueListenable<Map<String, HaEntityState>> get all => _all;

  Map<String, HaEntityState> get entities => _all.value;

  /// The entity [id] (null while the device does not have it); notifies only when that entity changes.
  ValueListenable<HaEntityState?> entity(String id) =>
      _byId.putIfAbsent(id, () => ValueNotifier<HaEntityState?>(_all.value[id]));

  /// Notifies when any of [ids] changes.
  Listenable watch(Iterable<String> ids) => Listenable.merge([for (final id in ids) entity(id)]);

  /// Replaces the set with [rawEntities] (entity id → its JSON). Returns the ids that changed, appeared or went away.
  Set<String> apply(Map<String, dynamic> rawEntities) {
    final previous = _all.value;
    final next = <String, HaEntityState>{};
    final changed = <String>{};
    rawEntities.forEach((id, value) => _put(previous, next, changed, id, value));
    for (final id in previous.keys) {
      if (!next.containsKey(id)) {
        _raw.remove(id);
        changed.add(id);
      }
    }
    return _publish(next, changed);
  }

  /// Updates the entities in [rawEntities] and forgets those in [removed], keeping the others. Returns the ids that
  /// changed, appeared or went away.
  Set<String> merge(Map<String, dynamic> rawEntities, Iterable<String> removed) {
    final previous = _all.value;
    final next = Map<String, HaEntityState>.of(previous);
    final changed = <String>{};
    rawEntities.forEach((id, value) => _put(previous, next, changed, id, value));
    for (final id in removed) {
      if (next.remove(id) != null) {
        _raw.remove(id);
        changed.add(id);
      }
    }
    return _publish(next, changed);
  }

  void _put(Map<String, HaEntityState> previous, Map<String, HaEntityState> next, Set<String> changed, String id,
      Object? value) {
    if (value is! Map<String, dynamic>) return;
    final old = previous[id];
    if (old != null && jsonEquals(_raw[id], value)) {
      next[id] = old;
      return;
    }
    next[id] = HaEntityState.fromJson(value);
    _raw[id] = value;
    changed.add(id);
  }

  Set<String> _publish(Map<String, HaEntityState> next, Set<String> changed) {
    if (changed.isEmpty) return changed;
    _all.value = next;
    for (final id in changed) {
      _byId[id]?.value = next[id];
    }
    return changed;
  }

  /// Forgets every entity (Home Assistant is no longer connected).
  void clear() => apply(const {});

  void dispose() {
    _all.dispose();
    for (final n in _byId.values) {
      n.dispose();
    }
  }
}

/// Deep equality of two decoded JSON values (maps, lists, strings, numbers, booleans, null).
bool jsonEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) || !jsonEquals(entry.value, b[entry.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

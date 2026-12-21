import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Tells whether a popup hides the pages: true while a route above the first one has finished opening, false again as
/// soon as it starts closing, so the page under it is moving when it shows through again.
///
/// Flutter's own signal for this, the covered route's `secondaryAnimation`, does not follow the popups' routes
/// (`PageRouteBuilder` and `showGeneralDialog` over a `MaterialPageRoute`), hence an observer on the navigator.
class PopupCoverObserver extends NavigatorObserver {
  final ValueNotifier<bool> _covered = ValueNotifier<bool>(false);
  final Map<Route<dynamic>, AnimationStatusListener> _popups = {};

  /// True while a popup that has finished opening hides the pages.
  ValueListenable<bool> get covered => _covered;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) {
      // The first route of a new navigator: nothing is above it (one disposed with popups open may have left some).
      _clear();
      return;
    }
    _add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _drop(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _drop(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _drop(oldRoute);
    if (newRoute != null && !newRoute.isFirst) _add(newRoute);
  }

  void _add(Route<dynamic> route) {
    void listener(AnimationStatus _) => _update();
    _popups[route] = listener;
    if (route is TransitionRoute) route.animation?.addStatusListener(listener);
    _update();
  }

  void _drop(Route<dynamic> route) {
    final listener = _popups.remove(route);
    if (listener != null && route is TransitionRoute) route.animation?.removeStatusListener(listener);
    _update();
  }

  void _clear() {
    for (final route in _popups.keys.toList()) {
      _drop(route);
    }
  }

  void _update() {
    _covered.value = _popups.keys.any((route) {
      final animation = route is TransitionRoute ? route.animation : null;
      return animation == null || animation.status == AnimationStatus.completed;
    });
  }
}

/// The one observer `MixPadApp` gives its navigator.
final PopupCoverObserver popupCoverObserver = PopupCoverObserver();

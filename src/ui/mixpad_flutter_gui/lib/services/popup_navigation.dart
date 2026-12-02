import 'package:flutter/widgets.dart';

/// Handler invoked when a remote `prev` (`delta == -1`) or `next` (`delta == +1`)
/// screen navigation command arrives while a modal popup is open.
/// Returns `true` when the popup handled or absorbed the command.
typedef PopupPageStep = bool Function(int delta);

/// Routes remote `prev` / `next` commands (from the Web Console LCD mirror or D-Bus
/// `org.mixpad.UI.Navigate`) to the topmost open popup so multi-page popups can be
/// cycled from the browser without needing touch swipes.
class PopupNavigation {
  PopupNavigation._();

  static final List<PopupPageStep> _handlers = <PopupPageStep>[];

  /// Opens the notification area on the main screen. The main screen sets it; a popup (a route above it) calls it after
  /// closing itself when it is swiped down.
  static VoidCallback? openNotifications;

  /// Route name given to every Home Assistant entity popup (both control and read-only sensor/info popups) so
  /// disconnecting from Home Assistant closes them all while leaving local (`openmixpad.*`) popups open.
  static const String haPopupRouteName = 'ha_entity_popup';

  /// Pushes a popup route for [entityId], tagging Home Assistant entities with [haPopupRouteName].
  static Future<void> pushHaPopup(
    BuildContext context, {
    required String entityId,
    required WidgetBuilder builder,
  }) {
    final isHa = !entityId.startsWith('openmixpad.');
    return Navigator.of(context).push(
      PageRouteBuilder<void>(
        settings: isHa ? const RouteSettings(name: haPopupRouteName) : null,
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (ctx, _, __) => builder(ctx),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      ),
    );
  }

  /// Registers the active popup's step handler and returns an unregister callback for `dispose()`.
  static VoidCallback register(PopupPageStep onStep) {
    _handlers.add(onStep);
    return () => _handlers.remove(onStep);
  }

  /// Dispatches [delta] (`-1` for prev, `+1` for next) to the topmost open popup.
  /// Returns `false` when no popup is registered.
  static bool handleStep(int delta) {
    if (_handlers.isEmpty) return false;
    return _handlers.last(delta);
  }

  /// Cycles [controller] by [delta] across [pageCount] pages with wrap-around,
  /// returning the target page index.
  static int cyclePageController(
    PageController? controller, {
    required int currentPage,
    required int pageCount,
    required int delta,
  }) {
    if (pageCount <= 0) return 0;
    final int clamped = currentPage.clamp(0, pageCount - 1);
    if (pageCount == 1 || controller == null || !controller.hasClients) {
      return clamped;
    }
    final int next = (clamped + delta) % pageCount;
    controller.animateToPage(
      next,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    return next;
  }

  /// The page a looping page view (see `LoopingPageView`) starts on: far from either end, and a multiple of every page
  /// count up to 10, so it shows the first page.
  static const int loopStart = 2520 * 50;

  /// Steps a looping page view by [delta] (`-1` back, `+1` on), with no end: after the last page comes the first, and
  /// before the first comes the last. Returns the page it goes to.
  static int stepLooping(PageController? controller, {required int pageCount, required int delta}) {
    if (pageCount <= 1 || controller == null || !controller.hasClients) return 0;
    final int from = (controller.page ?? loopStart.toDouble()).round();
    controller.animateToPage(
      from + delta,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    return (from + delta) % pageCount;
  }
}

import 'package:flutter/material.dart';
import '../services/popup_navigation.dart';

/// The swipes every popup answers, wherever on the screen they start (a popup is the whole screen, and its pages reach
/// from edge to edge):
///
/// - **up** closes the popup;
/// - **down** brings the notification area down on top of the popup without closing it, as a swipe down does on the
///   main screen;
/// - **left and right** step the popup's pages, wrapping, for a swipe that starts outside the pages (the title row, the
///   strip under them). A swipe that starts on a page is the page view's own, so the page follows the finger.
///
/// A control inside the popup that drags (a slider) takes its own drag first, as it does anywhere. A control that drags
/// in every direction (a zoomed picture) cannot win against the vertical swipe: set [vertical] to false while it needs
/// vertical drags, and up and down are its own.
class PopupSwipe extends StatelessWidget {
  final VoidCallback onClose;
  final bool horizontalPages;
  final bool vertical;
  final Widget child;

  const PopupSwipe({
    super.key,
    required this.onClose,
    this.horizontalPages = true,
    this.vertical = true,
    required this.child,
  });

  static const double _minVelocity = 250;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragEnd: vertical
          ? (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -_minVelocity) {
                onClose();
              } else if (v > _minVelocity) {
                PopupNavigation.openNotifications?.call();
              }
            }
          : null,
      onHorizontalDragEnd: horizontalPages
          ? (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -_minVelocity) {
                PopupNavigation.handleStep(1);
              } else if (v > _minVelocity) {
                PopupNavigation.handleStep(-1);
              }
            }
          : null,
      child: child,
    );
  }
}

/// The pages of a popup, with no end in either direction: swiping on from the last page comes round to the first, and
/// swiping back from the first goes to the last, as the main screen's pages do. Give it a controller made by
/// [LoopingPageView.newController] (it starts far from the ends); with one page it is an ordinary page view.
class LoopingPageView extends StatelessWidget {
  final PageController controller;
  final List<Widget> children;

  /// Called with the index in [children] of the page that is now showing.
  final ValueChanged<int> onPageChanged;

  const LoopingPageView({super.key, required this.controller, required this.children, required this.onPageChanged});

  static PageController newController({int initialPage = 0, int pageCount = 1}) {
    if (pageCount <= 1 || initialPage == 0) {
      return PageController(initialPage: PopupNavigation.loopStart + initialPage);
    }
    final base = (PopupNavigation.loopStart ~/ pageCount) * pageCount;
    return PageController(initialPage: base + (initialPage % pageCount));
  }

  @override
  Widget build(BuildContext context) {
    final n = children.length;
    // One page has nothing to loop to, and the controller starts far from it: a plain page view, without it.
    if (n <= 1) return PageView(onPageChanged: onPageChanged, children: children);
    return PageView.builder(
      controller: controller,
      onPageChanged: (i) => onPageChanged(i % n),
      itemBuilder: (_, i) => children[i % n],
    );
  }
}

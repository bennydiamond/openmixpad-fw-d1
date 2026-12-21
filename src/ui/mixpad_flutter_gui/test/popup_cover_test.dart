import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/services/popup_cover.dart';

void main() {
  late PopupCoverObserver observer;
  late BuildContext home;

  Future<void> pumpApp(WidgetTester tester) async {
    observer = PopupCoverObserver();
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [observer],
      home: Builder(builder: (context) {
        home = context;
        return const Text('page');
      }),
    ));
  }

  Route<void> popup() => PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, __, ___) => const ColoredBox(color: Colors.black),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
      );

  testWidgets('a popup covers the page once it has opened, and no longer once it starts closing', (tester) async {
    await pumpApp(tester);
    expect(observer.covered.value, isFalse);

    Navigator.of(home).push(popup());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(observer.covered.value, isFalse, reason: 'still fading in: the page shows through');
    await tester.pumpAndSettle();
    expect(observer.covered.value, isTrue);

    Navigator.of(home).pop();
    await tester.pump();
    expect(observer.covered.value, isFalse, reason: 'fading out: the page shows through again');
    await tester.pumpAndSettle();
    expect(observer.covered.value, isFalse);
  });

  testWidgets('with two popups the page stays covered until the last one closes', (tester) async {
    await pumpApp(tester);
    final nav = Navigator.of(home);
    nav.push(popup());
    await tester.pumpAndSettle();
    nav.push(popup());
    await tester.pump();
    expect(observer.covered.value, isTrue, reason: 'the first popup still hides the page');
    await tester.pumpAndSettle();

    nav.pop();
    await tester.pumpAndSettle();
    expect(observer.covered.value, isTrue);
    nav.pop();
    await tester.pump();
    expect(observer.covered.value, isFalse);
  });

  testWidgets('a dialog counts as a popup, and popping several at once uncovers the page', (tester) async {
    await pumpApp(tester);
    showGeneralDialog<void>(
      context: home,
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, __, ___) => const SizedBox.expand(),
    );
    await tester.pumpAndSettle();
    expect(observer.covered.value, isTrue);
    Navigator.of(home).push(popup());
    await tester.pumpAndSettle();

    Navigator.of(home).popUntil((route) => route.isFirst);
    await tester.pump();
    expect(observer.covered.value, isFalse);
  });
}

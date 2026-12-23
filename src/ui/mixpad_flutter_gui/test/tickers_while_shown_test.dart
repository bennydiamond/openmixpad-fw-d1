import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mixpad_flutter_gui/widgets/tickers_while_shown.dart';

class _Ticking extends StatefulWidget {
  const _Ticking();

  @override
  State<_Ticking> createState() => _TickingState();
}

class _TickingState extends State<_Ticking> with SingleTickerProviderStateMixin {
  int ticks = 0;
  late final Ticker _ticker = createTicker((_) => ticks++);

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  const slide = Duration(milliseconds: 260);
  Widget panel(bool shown) =>
      Directionality(textDirection: TextDirection.ltr, child: TickersWhileShown(shown: shown, slideOut: slide, child: const _Ticking()));

  testWidgets('a hidden panel does not tick, slides out ticking, and ticks again once shown', (tester) async {
    final state = () => tester.state<_TickingState>(find.byType(_Ticking));
    Future<int> ticksOver(Duration d) async {
      final before = state().ticks;
      for (var i = 0; i < 10; i++) {
        await tester.pump(d ~/ 10);
      }
      return state().ticks - before;
    }

    await tester.pumpWidget(panel(false));
    expect(await ticksOver(const Duration(seconds: 1)), 0, reason: 'a panel built closed does not animate');

    await tester.pumpWidget(panel(true));
    expect(await ticksOver(const Duration(seconds: 1)), greaterThan(0), reason: 'it animates once shown');

    await tester.pumpWidget(panel(false));
    expect(await ticksOver(const Duration(milliseconds: 200)), greaterThan(0), reason: 'it keeps moving while it slides out');
    await tester.pump(const Duration(milliseconds: 100));
    expect(await ticksOver(const Duration(seconds: 1)), 0, reason: 'it stops once it has slid out');

    await tester.pumpWidget(panel(true));
    expect(await ticksOver(const Duration(seconds: 1)), greaterThan(0), reason: 'and picks up again when shown');

    await tester.pumpWidget(panel(false));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(panel(true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(await ticksOver(const Duration(seconds: 1)), greaterThan(0), reason: 'reopened during its slide-out, it keeps animating');
  });
}

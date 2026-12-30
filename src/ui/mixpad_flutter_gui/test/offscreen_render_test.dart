import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/services/offscreen_render.dart';

class _Probe extends StatefulWidget {
  final VoidCallback onDispose;
  const _Probe(this.onDispose);
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Colors.red);
}

void main() {
  testWidgets('what was drawn offscreen is disposed, so that none of its animations stays running', (tester) async {
    var disposed = 0;
    final png = await tester.runAsync(() => renderWidgetToPng(_Probe(() => disposed++), size: const Size(20, 20)));
    expect(png, isNotNull);
    expect(disposed, 1);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixpad_flutter_gui/widgets/voice_overlay.dart';

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      home: SizedBox(
        width: 170,
        height: 320,
        child: Stack(children: [child]),
      ),
    );
  }

  testWidgets('renders all 4 visualizer styles when active', (tester) async {
    for (final style in VoiceVisualizerStyle.values) {
      await tester.pumpWidget(wrap(
        VoiceReactiveOverlay(
          sessionState: VoiceSessionState.listening,
          amplitudeRms: 0.45,
          style: style,
        ),
      ));
      await tester.pump(const Duration(milliseconds: 50));

      final expectedKey = style == VoiceVisualizerStyle.minimalPill
          ? const Key('voice_overlay_minimal_pill')
          : Key('voice_overlay_${style.name}');
      expect(find.byKey(expectedKey), findsOneWidget);
      expect(find.text('Listening'), findsOneWidget);
      expect(find.byType(Opacity), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
    }
  });

  testWidgets('transitions between listening, thinking, speaking, and idle', (tester) async {
    await tester.pumpWidget(wrap(
      const VoiceReactiveOverlay(
        sessionState: VoiceSessionState.thinking,
        amplitudeRms: 0.0,
        style: VoiceVisualizerStyle.pulseOrb,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Thinking...'), findsOneWidget);

    await tester.pumpWidget(wrap(
      const VoiceReactiveOverlay(
        sessionState: VoiceSessionState.speaking,
        amplitudeRms: 0.6,
        style: VoiceVisualizerStyle.pulseOrb,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Speaking'), findsOneWidget);

    await tester.pumpWidget(wrap(
      const VoiceReactiveOverlay(
        sessionState: VoiceSessionState.idle,
        amplitudeRms: 0.0,
        style: VoiceVisualizerStyle.pulseOrb,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('voice_overlay_pulseOrb')), findsNothing);
  });

  testWidgets('respects reactiveScreen=false and suppressedByNightMode=true', (tester) async {
    await tester.pumpWidget(wrap(
      const VoiceReactiveOverlay(
        sessionState: VoiceSessionState.listening,
        amplitudeRms: 0.5,
        style: VoiceVisualizerStyle.soundwave,
        reactiveScreen: false,
      ),
    ));
    expect(find.byKey(const Key('voice_overlay_soundwave')), findsNothing);

    await tester.pumpWidget(wrap(
      const VoiceReactiveOverlay(
        sessionState: VoiceSessionState.listening,
        amplitudeRms: 0.5,
        style: VoiceVisualizerStyle.soundwave,
        reactiveScreen: true,
        suppressedByNightMode: true,
      ),
    ));
    expect(find.byKey(const Key('voice_overlay_soundwave')), findsNothing);
  });

  test('enum parsers handle valid and fallback values', () {
    expect(VoiceSessionState.fromString('listening'), VoiceSessionState.listening);
    expect(VoiceSessionState.fromString('thinking'), VoiceSessionState.thinking);
    expect(VoiceSessionState.fromString('speaking'), VoiceSessionState.speaking);
    expect(VoiceSessionState.fromString('disabled'), VoiceSessionState.disabled);
    expect(VoiceSessionState.fromString('unknown'), VoiceSessionState.idle);

    expect(VoiceVisualizerStyle.fromString('soundwave'), VoiceVisualizerStyle.soundwave);
    expect(VoiceVisualizerStyle.fromString('pulse_orb'), VoiceVisualizerStyle.pulseOrb);
    expect(VoiceVisualizerStyle.fromString('horizon_ribbon'), VoiceVisualizerStyle.horizonRibbon);
    expect(VoiceVisualizerStyle.fromString('minimal_pill'), VoiceVisualizerStyle.minimalPill);
    expect(VoiceVisualizerStyle.fromString('bogus'), VoiceVisualizerStyle.soundwave);
  });
}

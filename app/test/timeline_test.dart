import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/timeline_screen.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake, {String? pick = '/a.wav'}) =>
    ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => pick),
    ]);

Widget _app(ProviderContainer c) => UncontrolledProviderScope(
      container: c,
      child: MaterialApp(theme: musianTheme(), home: const TimelineScreen()),
    );

void main() {
  test('importAddsTrack', () async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await c.read(projectProvider.notifier).importAudio();
    final s = c.read(projectProvider);
    expect(s.tracks.length, 1);
    expect(s.tracks.single.clips.length, 1);
  });

  test('bpmRejectsZero', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    expect(c.read(projectProvider.notifier).setBpm(0), isFalse);
    expect(c.read(projectProvider).bpm, 120);
  });

  testWidgets('playTogglesIcon', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await tester.pumpWidget(_app(c));
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byKey(const Key('play')));
    await tester.pump();
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
    expect(fake.playing, isTrue);
    await tester.tap(find.byKey(const Key('play')));
    await tester.pump();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(fake.playing, isFalse);
  });

  testWidgets('importErrorShowsSnackbar', (tester) async {
    final fake = FakeEngine()..failures['/bad.mp3'] = -3;
    final c = _container(fake, pick: '/bad.mp3');
    addTearDown(c.dispose);
    await tester.pumpWidget(_app(c));
    await tester.tap(find.byKey(const Key('addTrack')));
    await tester.pump();
    await tester.pump();
    expect(find.text('Não foi possível abrir este arquivo'), findsOneWidget);
    expect(c.read(projectProvider).tracks, isEmpty);
    expect(find.byType(TimelineScreen), findsOneWidget);
  });

  testWidgets('importShowsClipLane', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await tester.pumpWidget(_app(c));
    await tester.tap(find.byKey(const Key('addTrack')));
    await tester.pump();
    await tester.pump();
    expect(find.text('a'), findsOneWidget); // track named after file
  });
}

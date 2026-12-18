import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/controls/knob.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(
      overrides: [
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(() async => '/a.wav'),
      ],
    );

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

void main() {
  testWidgets('Metronome pill toggles engine metronome', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.tap(find.text('♩ Metrônomo'));
    await tester.pump();
    expect(fake.metronome, isTrue);
    expect(c.read(projectProvider).metronome, isTrue);
    await tester.tap(find.text('♩ Metrônomo'));
    await tester.pump();
    expect(fake.metronome, isFalse);
    expect(c.read(projectProvider).metronome, isFalse);
  });

  testWidgets('VOL knob drag changes masterVolume and reaches engine', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    expect(c.read(projectProvider).masterVolume, 0.8);
    await tester.drag(find.byType(Knob).first, const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 500));
    final v = c.read(projectProvider).masterVolume;
    expect(v, lessThan(0.8));
    expect(fake.masterVolume, v);
  });

  testWidgets('Space plays then stops and position returns to 0', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(fake.playing, isTrue);
    fake.pos = 4800;
    c.read(projectProvider.notifier).tick();
    expect(c.read(projectProvider).positionFrames, 4800);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(fake.playing, isFalse);
    expect(c.read(projectProvider).isPlaying, isFalse);
    expect(c.read(projectProvider).positionFrames, 0);
  });

  testWidgets('Ctrl+Space pauses and keeps position', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    fake.pos = 4800;
    c.read(projectProvider.notifier).tick();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(fake.playing, isFalse);
    expect(c.read(projectProvider).isPlaying, isFalse);
    expect(c.read(projectProvider).positionFrames, 4800);
    expect(fake.pos, 4800);
    // Space again resumes from the kept position.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(fake.playing, isTrue);
    expect(fake.pos, 4800);
    expect(fake.calls.sublist(fake.calls.length - 1), ['play']);
    expect(fake.calls.contains('seek:4800'), isTrue);
  });

  testWidgets('L toggles PAT/SONG pill', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    expect(find.text('PAT ▸ SONG'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pump();
    expect(find.text('SONG ◂ PAT'), findsOneWidget);
    expect(c.read(projectProvider).songMode, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pump();
    expect(find.text('PAT ▸ SONG'), findsOneWidget);
  });

  test('loop set/clear reaches engine', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final p = c.read(projectProvider.notifier);
    p.setLoop(100, 900);
    expect(c.read(projectProvider).loop, (start: 100, end: 900));
    expect(fake.loop, (start: 100, end: 900, enabled: true));
    p.clearLoop();
    expect(c.read(projectProvider).loop, isNull);
    expect(fake.loop!.enabled, isFalse);
  });

  test('BPM 9 rejected, 10 and 522 accepted', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final p = c.read(projectProvider.notifier);
    expect(p.setBpm(9), isFalse);
    expect(p.setBpm(522), isTrue);
    expect(c.read(projectProvider).bpm, 522);
    expect(p.setBpm(523), isFalse);
  });

  testWidgets('BPM 9 typed shows hint, 522 accepted', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    Future<void> type(String t) async {
      final bpm = find.byKey(const Key('bpm'));
      await tester.tap(bpm);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(bpm);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('bpmField')), t);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    await type('9');
    expect(c.read(projectProvider).bpm, 120);
    expect(c.read(hintProvider), 'BPM inválido (10–522)');
    await type('522');
    expect(c.read(projectProvider).bpm, 522);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('BPM drag clamps at 522', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    expect(c.read(projectProvider.notifier).setBpm(520), isTrue);
    await tester.pump();
    final g = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('bpm'))),
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(0, -30));
      await tester.pump();
    }
    await g.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(c.read(projectProvider).bpm, 522);
  });
}

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/channel_rack/channel_row.dart';
import 'package:musian/ui/mixer/meter.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(
      overrides: [
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
      ],
    );

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey k) async {
  await tester.sendKeyEvent(k);
  await tester.pumpAndSettle();
}

Future<void> _openMixer(WidgetTester tester) => _key(tester, LogicalKeyboardKey.f9);

Finder _k(String s) => find.byKey(Key(s));

void main() {
  testWidgets('startup sends the 0.8 default volume to every insert', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    expect(fake.insertVolume.length, kInsertCount);
    expect(fake.insertVolume.values.every((v) => (v - 0.8).abs() < 1e-9), isTrue);
  });

  testWidgets('F9 opens the Mixer with Master + 64 strips', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openMixer(tester);
    expect(_k('mixer'), findsOneWidget);
    // Strips exist while on screen: selecting one brings it there.
    for (var i = 0; i <= 64; i++) {
      c.read(selectedInsertProvider.notifier).select(i);
      await tester.pumpAndSettle();
      expect(find.descendant(of: _k('mixStrip$i'), matching: find.text(insertDefaultName(i))), findsOneWidget);
    }
  });

  testWidgets('fader drag sets the insert volume; undo restores it', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openMixer(tester);
    await tester.drag(_k('mixFader1'), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(fake.insertVolume[1]!, greaterThan(0.85));
    expect(c.read(mixerProvider)[1].volume, closeTo(fake.insertVolume[1]!, 1e-9));
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(fake.insertVolume[1], closeTo(0.8, 1e-9));
  });

  testWidgets('LED click mutes, right-click solos', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openMixer(tester);
    await tester.tap(_k('mixLed2'));
    await tester.pumpAndSettle();
    expect(fake.insertMute[2], isTrue);
    await tester.tap(_k('mixLed2'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(fake.insertSolo[2], isTrue);
    expect(c.read(mixerProvider)[2].solo, isTrue);
  });

  testWidgets('pan and stereo separation knobs; phase/swap toggles', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openMixer(tester);
    await tester.drag(_k('mixPan1'), const Offset(0, -40));
    await tester.drag(_k('mixSep1'), const Offset(0, 40));
    await tester.tap(_k('mixPhase1'));
    await tester.tap(_k('mixSwap1'));
    await tester.pumpAndSettle();
    expect(fake.insertPan[1]!, greaterThan(0));
    expect(fake.insertSep[1]!, lessThan(0));
    expect(fake.insertPhase[1], isTrue);
    expect(fake.insertSwap[1], isTrue);
    final m = c.read(mixerProvider)[1];
    expect(m.phase && m.swap, isTrue);
  });

  testWidgets('EQ handle drag sets band freq and gain within range', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openMixer(tester);
    await tester.tap(_k('mixName4'));
    await tester.pumpAndSettle();
    expect(c.read(selectedInsertProvider), 4);
    await tester.drag(_k('eqHandle1'), const Offset(30, -30));
    await tester.pumpAndSettle();
    final (f, g) = fake.insertEq[(4, 1)]!;
    expect(f, greaterThan(1000));
    expect(f, lessThanOrEqualTo(20000));
    expect(g, greaterThan(0));
    expect(g, lessThanOrEqualTo(18));
    // Dragging far beyond the graph clamps.
    await tester.drag(_k('eqHandle0'), const Offset(-2000, -2000));
    await tester.pumpAndSettle();
    final (f0, g0) = fake.insertEq[(4, 0)]!;
    expect(f0, 20);
    expect(g0, 18);
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(fake.insertEq[(4, 0)]!.$2, 0);
  });

  testWidgets('EQ gain slider sets the band gain', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openMixer(tester);
    await tester.drag(_k('eqGain2'), const Offset(0, -30));
    await tester.pumpAndSettle();
    expect(fake.insertEq[(0, 2)]!.$2, greaterThan(0));
    expect(fake.insertEq[(0, 2)]!.$1, 8000);
  });

  testWidgets('rename via double-click + Enter, and F2', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openMixer(tester);
    await tester.tap(_k('mixName1'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(_k('mixName1'));
    await tester.pumpAndSettle();
    await tester.enterText(_k('mixNameField'), 'Drums');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(mixerProvider)[1].name, 'Drums');
    expect(find.descendant(of: _k('mixStrip1'), matching: find.text('Drums')), findsOneWidget);

    await tester.tap(_k('mixName2'));
    await tester.pumpAndSettle();
    await _key(tester, LogicalKeyboardKey.f2);
    expect(_k('mixNameField'), findsOneWidget);
    await tester.enterText(_k('mixNameField'), 'Bass');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(mixerProvider)[2].name, 'Bass');
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(c.read(mixerProvider)[2].name, 'Insert 2');
  });

  testWidgets('channel slot drag up 3 notches routes to insert 3', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _key(tester, LogicalKeyboardKey.f6);
    final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
    await tester.pumpAndSettle();
    expect(find.descendant(of: _k('chInsert0'), matching: find.text('---')), findsOneWidget);
    final g = await tester.startGesture(tester.getCenter(_k('chInsert0')));
    for (var n = 0; n < 3; n++) {
      await g.moveBy(const Offset(0, -kInsertNotchPx));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(fake.channelRoute[id], 3);
    expect(c.read(channelRackProvider).single.insert, 3);
    expect(find.descendant(of: _k('chInsert0'), matching: find.text('3')), findsOneWidget);
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(fake.channelRoute[id], 0);
  });

  testWidgets('Ctrl+L in the Mixer routes the selected channel to the selected insert',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
    await _openMixer(tester);
    await tester.tap(_k('mixName5'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(fake.channelRoute[id], 5);
    expect(c.read(channelRackProvider).single.insert, 5);
    // Song mode was not toggled by the L.
    expect(c.read(projectProvider).songMode, isFalse);
  });

  testWidgets('deleting and undoing a channel keeps its insert', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/kick.wav');
    rack.setInsert(id, 7);
    rack.remove(id);
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    final ch = c.read(channelRackProvider).single;
    expect(ch.insert, 7);
    expect(fake.channelRoute[ch.id], 7);
  });

  testWidgets('track insert routing is undoable', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    final ps = c.read(projectProvider.notifier);
    await ps.addFile('/k/loop.wav');
    final t = c.read(projectProvider).tracks.first;
    expect(t.insert, 0);
    expect(ps.setTrackInsert(t.id, 4), isTrue);
    expect(fake.trackRoute[t.id], 4);
    expect(c.read(projectProvider).tracks.first.insert, 4);
    await c.read(historyProvider.notifier).undo();
    expect(fake.trackRoute[t.id], 0);
  });

  testWidgets('meter shows empty at peak 0 and full at 1.0', (tester) async {
    Future<MeterPainter> paint(double l, double r) async {
      await tester.pumpWidget(MaterialApp(
        theme: musianTheme(MusianThemeId.labWhite),
        home: Center(child: SizedBox(width: 10, height: 100, child: MixerMeter(left: l, right: r))),
      ));
      return tester.widget<CustomPaint>(
              find.descendant(of: find.byType(MixerMeter), matching: find.byType(CustomPaint)))
          .painter! as MeterPainter;
    }

    var p = await paint(0, 0);
    expect(p.fillL, 0);
    expect(p.fillR, 0);
    p = await paint(1, 1);
    expect(p.fillL, 1);
    expect(p.fillR, 1);
    p = await paint(double.nan, double.negativeInfinity);
    expect(p.fillL, 0);
    expect(p.fillR, 0);
    p = await paint(3, 0.5);
    expect(p.fillL, 1);
    expect(p.fillR, 0.5);
  });

  test('meters decay over 300 ms', () {
    final m = MixerMeters();
    final peaks = Float32List(kInsertCount * 2)..[2] = 1.0..[3] = 0.6;
    m.update(peaks, const Duration(milliseconds: 33));
    expect(m.level(1).$1, 1.0);
    expect(m.level(1).$2, closeTo(0.6, 1e-6));
    m.update(Float32List(kInsertCount * 2), const Duration(milliseconds: 150));
    expect(m.level(1).$1, closeTo(0.5, 1e-6));
    m.update(Float32List(kInsertCount * 2), const Duration(milliseconds: 150));
    expect(m.level(1).$1, 0);
    expect(m.level(1).$2, 0);
    // NaN from the engine never sticks.
    m.update(Float32List(kInsertCount * 2)..[0] = double.nan, const Duration(milliseconds: 33));
    expect(m.level(0).$1, 0);
  });

  test('EQ response matches the engine mapping', () {
    const flat = [EqBand(100, 0), EqBand(1000, 0), EqBand(8000, 0)];
    expect(eqResponseDb(flat, 440, 48000), closeTo(0, 1e-9));
    const peak = [EqBand(100, 0), EqBand(1000, 6), EqBand(8000, 0)];
    expect(eqResponseDb(peak, 1000, 48000), closeTo(6, 0.01));
    const low = [EqBand(100, 12), EqBand(1000, 0), EqBand(8000, 0)];
    // Full shelf gain at (and below) the band frequency.
    expect(eqResponseDb(low, 20, 48000), closeTo(12, 0.3));
    expect(eqResponseDb(low, 100, 48000), greaterThan(10.5));
    expect(eqResponseDb(low, 5000, 48000), closeTo(0, 0.2));
    const high = [EqBand(100, 0), EqBand(1000, 0), EqBand(8000, -12)];
    expect(eqResponseDb(high, 8000, 48000), lessThan(-10.5));
    expect(eqResponseDb(high, 100, 48000), closeTo(0, 0.2));
  });
}

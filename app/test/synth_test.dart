import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/synth.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
    ]);

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Finder _k(String s) => find.byKey(Key(s));

/// Rack open with one synth channel; returns its id.
Future<int> _rackWithSynth(WidgetTester tester, ProviderContainer c) async {
  await _pump(tester, c);
  await tester.sendKeyEvent(LogicalKeyboardKey.f6);
  await tester.pumpAndSettle();
  final id = c.read(channelRackProvider.notifier).addSynth();
  await tester.pumpAndSettle();
  return id;
}

Future<void> _openWindow(WidgetTester tester) async {
  await tester.tap(_k('chName0'));
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(_k('chName0'));
  await tester.pumpAndSettle();
}

Future<void> _undo(WidgetTester tester, ProviderContainer c) async {
  await c.read(historyProvider.notifier).undo();
  await tester.pumpAndSettle();
}

int _depth(ProviderContainer c) => c.read(historyProvider.notifier).depth;

void main() {
  group('catalog', () {
    String f(int i, double v) => kSynthParams[i].format(v);

    test('43 params with the engine defaults', () {
      expect(kSynthParams, hasLength(43));
      expect(kSynthDefaults[0], 0.75);
      expect(kSynthDefaults[1], 1.0);
      expect(kSynthDefaults[7], 0.0);
      expect(kSynthDefaults[12], 0.5);
      expect(kSynthDefaults[19], 1.0);
      expect(kSynthDefaults[24], 0.3107233);
      expect(kSynthDefaults[28], 0.0584804);
      expect(kSynthDefaults[32], 0.2714418);
      expect(kSynthDefaults[35], 0.7199);
      expect(kSynthDefaults[36], 0.4);
      expect(kSynthDefaults[42], 0.7);
    });

    test('value formats', () {
      expect(f(19, 1), '20.0 kHz');
      expect(f(19, 0), '20 Hz');
      expect(f(30, 0.3107233), '300 ms');
      expect(f(28, 0.0584804), '2.0 ms');
      expect(f(30, synthTimeToNorm(1.2, 10)), '1.20 s');
      expect(f(1, 1), '100 %');
      expect(f(2, 1), '+24 st');
      expect(f(2, 0.5), '0 st');
      expect(f(2, 0), '-24 st');
      expect(f(3, 0), '-100 ct');
      expect(f(4, 1), '50 ct');
      expect(f(22, 0.8), '+60 %');
      expect(f(0, 0), 'Seno');
      expect(f(0, 0.75), 'Serra');
      expect(f(36, 0.4), '1/4');
      expect(f(38, 1), 'Pan');
      expect(f(35, 0.7199), startsWith('5.0'));
    });

    test('presets cover every param; 808 is a sine with a 1.2 s decay', () {
      expect(kSynthPresets.keys, ['Init', '808', 'Sub Bass', 'Pluck', 'Pad', 'Lead', 'Bell']);
      for (final p in kSynthPresets.values) {
        expect(p, hasLength(43));
        expect(p.every((v) => v >= 0 && v <= 1), isTrue);
      }
      final p = kSynthPresets['808']!;
      expect(kSynthPresets['Init'], kSynthDefaults);
      expect(f(0, p[0]), 'Seno');
      expect(f(30, p[30]), '1.20 s');
      expect(f(31, p[31]), '0 %');
      expect(f(32, p[32]), '200 ms');
      expect(f(22, kSynthPresets['Pluck']![22]), '+60 %');
    });
  });

  testWidgets('Adicionar → Musian Synth adds a synth channel with default params', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.tap(find.text('Adicionar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Musian Synth').last);
    await tester.pumpAndSettle();
    final ch = c.read(channelRackProvider).single;
    expect(ch.name, 'Musian Synth');
    expect(ch.kind, ChannelKind.synth);
    expect(ch.synthParams, kSynthDefaults);
    expect(fake.calls, contains('addSynth:${ch.id}'));
    expect(fake.synthParams[ch.id], kSynthDefaults);
  });

  testWidgets('Channel Rack add menu offers Musian Synth; row shows the synth icon',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Adicionar canal…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Musian Synth').last);
    await tester.pumpAndSettle();
    expect(c.read(channelRackProvider).single.kind, ChannelKind.synth);
    expect(_k('chSynthIcon0'), findsOneWidget);
  });

  testWidgets('double-click opens the window with every section; knob drag = one undo step',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithSynth(tester, c);
    await _openWindow(tester);
    expect(find.text('Musian Synth — Musian Synth'), findsOneWidget);
    for (final s in ['Osc 1', 'Osc 2', 'Osc 3', 'Filtro', 'Envelope', 'LFO', 'Voz']) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(find.text('80 %'), findsWidgets);

    final depth = _depth(c);
    await tester.ensureVisible(_k('synthParam31'));
    final g = await tester.startGesture(tester.getCenter(_k('synthParam31')));
    await g.moveBy(const Offset(0, -10));
    await g.moveBy(const Offset(0, -10));
    await tester.pump();
    expect(_depth(c), depth);
    await g.up();
    await tester.pumpAndSettle();
    expect(fake.synthParams[id]![31], closeTo(0.9, 1e-6));
    expect(c.read(channelRackProvider).single.synthParams[31], closeTo(0.9, 1e-6));
    expect(_depth(c), depth + 1);
    await _undo(tester, c);
    expect(fake.synthParams[id]![31], closeTo(0.8, 1e-6));
    c.read(historyProvider.notifier).redo();
    await tester.pumpAndSettle();
    expect(fake.synthParams[id]![31], closeTo(0.9, 1e-6));
  });

  testWidgets('wave selector and Mono toggle are undoable', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithSynth(tester, c);
    await _openWindow(tester);
    final depth = _depth(c);
    await tester.tap(_k('synthChoice0_0'));
    await tester.pumpAndSettle();
    expect(fake.synthParams[id]![0], 0);
    await tester.ensureVisible(_k('synthSwitch40'));
    await tester.tap(_k('synthSwitch40'));
    await tester.pumpAndSettle();
    expect(fake.synthParams[id]![40], 1);
    expect(_depth(c), depth + 2);
    await _undo(tester, c);
    expect(fake.synthParams[id]![40], 0);
    await _undo(tester, c);
    expect(fake.synthParams[id]![0], 0.75);
  });

  testWidgets('preset "808" sets every param in one undo step', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithSynth(tester, c);
    await _openWindow(tester);
    final depth = _depth(c);
    await tester.tap(_k('synthPresets'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('808').last);
    await tester.pumpAndSettle();
    expect(fake.synthParams[id], kSynthPresets['808']);
    expect(c.read(channelRackProvider).single.synthParams, kSynthPresets['808']);
    expect(_depth(c), depth + 1);
    await _undo(tester, c);
    expect(fake.synthParams[id], kSynthDefaults);
  });

  testWidgets('Piano Roll opens for a synth channel', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _rackWithSynth(tester, c);
    await tester.tap(_k('chName0'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Piano Roll').last);
    await tester.pumpAndSettle();
    expect(find.text('Piano Roll – Musian Synth'), findsOneWidget);
    expect(c.read(windowManagerProvider).any((w) => w.kind == WindowKind.pianoRoll), isTrue);
  });

  test('delete + undo keeps kind and synth params', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    rack.loadSynthPreset(id, 'Pad');
    rack.applySynthParam(id, 19, 0.3);
    final params = c.read(channelRackProvider).single.synthParams;
    expect(rack.remove(id), isTrue);
    expect(c.read(channelRackProvider), isEmpty);
    await c.read(historyProvider.notifier).undo();
    final back = c.read(channelRackProvider).single;
    expect(back.kind, ChannelKind.synth);
    expect(back.synthParams, params);
    expect(fake.synthParams[back.id], params);
    expect(rack.resolve(id), back.id);
  });

  test('document round trip restores kind and params', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    rack.loadSynthPreset(id, 'Bell');
    rack.applyRename(id, 'Sino');
    final params = c.read(channelRackProvider).single.synthParams;
    final doc = ProjectDocument.fromJson(
        jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map);
    expect(doc.channels.single.kind, 'synth');

    final fake2 = FakeEngine();
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    final failed = await c2.read(channelRackProvider.notifier).loadFrom(doc, const {});
    expect(failed, isEmpty);
    final ch = c2.read(channelRackProvider).single;
    expect(ch.name, 'Sino');
    expect(ch.kind, ChannelKind.synth);
    expect(ch.synthParams, params);
    expect(fake2.synthParams[ch.id], params);
  });

  test('loadFrom pads short param lists with defaults', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    const doc = ProjectDocument(channels: [
      ChannelDoc(id: 1, name: 'x', kind: 'synth', synthParams: [0.0, 0.5]),
    ]);
    await c.read(channelRackProvider.notifier).loadFrom(doc, const {});
    final ps = c.read(channelRackProvider).single.synthParams;
    expect(ps.take(2), [0.0, 0.5]);
    expect(ps.skip(2), kSynthDefaults.skip(2));
  });

  test('rejected params: hint, model keeps what the engine has', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    fake.refuseSynthParams.add(0);
    expect(rack.loadSynthPreset(id, '808'), isTrue);
    final ps = c.read(channelRackProvider).single.synthParams;
    expect(ps[0], kSynthDefaults[0]); // refused: unchanged
    expect(ps[30], kSynthPresets['808']![30]);
    expect(c.read(hintProvider), 'Não foi possível aplicar o Musian Synth');
  });

  test('addSynth with a refused param shows the hint', () {
    final fake = FakeEngine()..refuseSynthParams.add(5);
    final c = _container(fake);
    addTearDown(c.dispose);
    c.read(channelRackProvider.notifier).addSynth();
    expect(c.read(hintProvider), 'Não foi possível aplicar o Musian Synth');
  });

  test('New / Open (rack reset) closes the synth window', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = c.read(channelRackProvider.notifier).addSynth();
    c.read(windowManagerProvider.notifier).openSynth(id);
    c.read(channelRackProvider.notifier).reset();
    expect(c.read(windowManagerProvider).any((w) => w.kind == WindowKind.synth), isFalse);
  });

  test('deleting the channel closes its synth window', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = c.read(channelRackProvider.notifier).addSynth();
    c.read(windowManagerProvider.notifier).openSynth(id);
    c.read(channelRackProvider.notifier).remove(id);
    expect(c.read(windowManagerProvider).any((w) => w.kind == WindowKind.synth), isFalse);
  });
}

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sampler_settings.dart';
import 'package:musian/ui/controls/knob.dart';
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

Future<int> _rackWithKick(WidgetTester tester, ProviderContainer c) async {
  await _pump(tester, c);
  await tester.sendKeyEvent(LogicalKeyboardKey.f6);
  await tester.pumpAndSettle();
  final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
  await tester.pumpAndSettle();
  return id;
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(_k('chName0'));
  await tester.pumpAndSettle();
}

int _depth(ProviderContainer c) => c.read(historyProvider.notifier).depth;

Future<void> _undo(WidgetTester tester, ProviderContainer c) async {
  await c.read(historyProvider.notifier).undo();
  await tester.pumpAndSettle();
}

List<WindowState> _windows(ProviderContainer c, WindowKind k) =>
    c.read(windowManagerProvider).where((w) => w.kind == k).toList();

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _drag(WidgetTester tester, Finder f, Offset by) async {
  await tester.ensureVisible(f);
  final g = await tester.startGesture(tester.getCenter(f));
  await g.moveBy(by / 2);
  await g.moveBy(by / 2);
  await tester.pump();
  await g.up();
  await tester.pumpAndSettle();
}

void main() {
  group('catalog', () {
    test('16 params with the engine defaults and ranges', () {
      expect(kSamplerParams.length, 16);
      expect(kSamplerDefaults[SmP.rootNote], 72);
      expect(kSamplerDefaults[SmP.loopEnd], 1);
      expect(kSamplerDefaults[SmP.declick], 1);
      expect(kSamplerParams[SmP.pitchCents].min, -200);
      expect(kSamplerParams[SmP.pitchCents].max, 200);
      expect(kSamplerParams[SmP.slideMs].max, 2000);
    });

    test('FL note names: 72 = C5, 12 = C0, 119 = B8', () {
      expect(flNoteName(72), 'C5');
      expect(flNoteName(12), 'C0');
      expect(flNoteName(119), 'B8');
      expect(flNoteName(69), 'A4');
      expect(flNoteName(61), 'C#4');
    });

    test('normalise: clamps, rounds whole params, fills defaults', () {
      final p = normalisedSamplerParams({'pitchCents': 999, 'maxVoices': 3.4, 'rootNote': 60});
      expect(p[SmP.pitchCents], 200);
      expect(p[SmP.maxVoices], 3);
      expect(p[SmP.rootNote], 60);
      expect(p[SmP.loopEnd], 1);
    });
  });

  testWidgets('clicking the channel button opens its settings; re-click keeps one window',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await _openSettings(tester);
    expect(_windows(c, WindowKind.channelSettings).single.channel, id);
    expect(find.text('Canal — kick'), findsOneWidget);
    expect(_k('csTabSample'), findsOneWidget);
    c.read(windowManagerProvider.notifier).focus(WindowKind.channelRack);
    await tester.pumpAndSettle();
    await _openSettings(tester);
    expect(_windows(c, WindowKind.channelSettings), hasLength(1));
    expect(c.read(windowManagerProvider).last.kind, WindowKind.channelSettings);
  });

  testWidgets('synth channels open the synth window, not channel settings', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    c.read(channelRackProvider.notifier).addSynth();
    await tester.pumpAndSettle();
    await tester.tap(_k('chName0'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(_k('chName0'));
    await tester.pumpAndSettle();
    expect(_windows(c, WindowKind.synth), hasLength(1));
    expect(_windows(c, WindowKind.channelSettings), isEmpty);
    expect(_k('chPitch0'), findsNothing);
  });

  testWidgets('knob drag = one undo step; switches, declick and root note are undoable',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await _openSettings(tester);

    var d = _depth(c);
    await _drag(tester, _k('csParam${SmP.fineCents}'), const Offset(0, -20));
    expect(_depth(c), d + 1);
    final fine = fake.samplerParams[id]![SmP.fineCents];
    expect(fine, greaterThan(0));
    expect(c.read(channelRackProvider).single.samplerParams[SmP.fineCents], fine);
    await _undo(tester, c);
    expect(fake.samplerParams[id]![SmP.fineCents], 0);

    d = _depth(c);
    await _tap(tester, _k('csSwitch${SmP.loopOn}'));
    expect(fake.samplerParams[id]![SmP.loopOn], 1);
    await _tap(tester, _k('csSwitch${SmP.reverse}'));
    expect(fake.samplerParams[id]![SmP.reverse], 1);
    expect(_depth(c), d + 2);

    await _tap(tester, _k('csDeclick'));
    await tester.tap(find.text('Suave').last);
    await tester.pumpAndSettle();
    expect(fake.samplerParams[id]![SmP.declick], 4);

    await _tap(tester, _k('csRoot'));
    await tester.ensureVisible(find.text('A4').last);
    await tester.tap(find.text('A4').last);
    await tester.pumpAndSettle();
    expect(fake.samplerParams[id]![SmP.rootNote], 69);
    expect(find.text('A4 ▾'), findsOneWidget);
    await _undo(tester, c);
    expect(fake.samplerParams[id]![SmP.rootNote], 72);
    await _undo(tester, c);
    expect(fake.samplerParams[id]![SmP.declick], 1);
  });

  testWidgets('waveform markers drag with clamp, one undo step each', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await _openSettings(tester);
    final w = tester.getSize(_k('csWave')).width;

    final d = _depth(c);
    await _drag(tester, _k('csMarker${SmP.startOffset}'), Offset(w / 2, 0));
    expect(fake.samplerParams[id]![SmP.startOffset], closeTo(0.5, 0.03));
    expect(_depth(c), d + 1);

    // Loop start can't pass loop end; loop end can't pass loop start.
    await _drag(tester, _k('csMarker${SmP.loopEnd}'), Offset(-w * 0.6, 0));
    final end = fake.samplerParams[id]![SmP.loopEnd];
    expect(end, closeTo(0.4, 0.03));
    await _drag(tester, _k('csMarker${SmP.loopStart}'), Offset(w * 2, 0));
    expect(fake.samplerParams[id]![SmP.loopStart], end);
    await _drag(tester, _k('csMarker${SmP.startOffset}'), Offset(w * 3, 0));
    expect(fake.samplerParams[id]![SmP.startOffset], 1);
  });

  testWidgets('Misc tab: polyphony, mono, porta, slide, cut group, cut by', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await _openSettings(tester);
    await tester.tap(_k('csTabMisc'));
    await tester.pumpAndSettle();
    for (final n in [SmP.maxVoices, SmP.slideMs, SmP.cutGroup, SmP.cutBy]) {
      expect(_k('csParam$n'), findsOneWidget, reason: '$n');
    }
    await _tap(tester, _k('csSwitch${SmP.mono}'));
    await _tap(tester, _k('csSwitch${SmP.porta}'));
    expect(fake.samplerParams[id]![SmP.mono], 1);
    expect(fake.samplerParams[id]![SmP.porta], 1);
    await _drag(tester, _k('csParam${SmP.cutGroup}'), const Offset(0, -60));
    final g = fake.samplerParams[id]![SmP.cutGroup];
    expect(g, greaterThan(0));
    expect(g, g.roundToDouble());
    await _drag(tester, _k('csParam${SmP.maxVoices}'), const Offset(0, -30));
    expect(fake.samplerParams[id]![SmP.maxVoices], greaterThan(0));
  });

  testWidgets('row PITCH knob: purple ±200 cents, drag = one undo step, double-click resets',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    final knob = tester.widget<Knob>(_k('chPitch0'));
    expect(knob.color, KnobColor.purple);
    expect(knob.min, -200);
    expect(knob.max, 200);
    final d = _depth(c);
    await _drag(tester, _k('chPitch0'), const Offset(0, -20));
    expect(_depth(c), d + 1);
    expect(fake.samplerParams[id]![SmP.pitchCents], greaterThan(0));
    await tester.tap(_k('chPitch0'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(_k('chPitch0'));
    await tester.pumpAndSettle();
    expect(fake.samplerParams[id]![SmP.pitchCents], 0);
  });

  testWidgets('PITCH "Criar clipe de automação" makes kind-2; knob shows the live value',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await tester.tap(_k('chPitch0'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Criar clipe de automação'));
    await tester.pumpAndSettle();
    final a = c.read(automationsProvider).single;
    expect(a.target, AutoTarget(kAutoChannelPitch, id));
    expect(a.name, 'Pitch (kick)');
    fake.autoValues[(kAutoChannelPitch, id, 0, 0)] = 0.75;
    c.read(projectProvider.notifier).toggleSongMode();
    c.read(projectProvider.notifier).togglePlay();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<Knob>(_k('chPitch0')).value, closeTo(100, 1e-6));
    expect(tester.widget<Knob>(_k('chPitch0')).automated, isTrue);
  });

  test('document round trip; replay sends only non-default params', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/kick.wav');
    rack.setSamplerParam(id, SmP.reverse, 1);
    rack.setSamplerParam(id, SmP.rootNote, 60);
    rack.setSamplerParam(id, SmP.startOffset, 0.25);
    final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
    final ch = (json['channels'] as List).single as Map;
    expect(ch['sampler'], {'startOffset': 0.25, 'reverse': 1.0, 'rootNote': 60.0});
    final doc = ProjectDocument.fromJson(json);

    final fake2 = FakeEngine();
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    await c2.read(channelRackProvider.notifier).loadFrom(doc, const {'s1': '/k/kick.wav'});
    final m = c2.read(channelRackProvider).single;
    expect(m.samplerParams[SmP.reverse], 1);
    expect(m.samplerParams[SmP.rootNote], 60);
    expect(m.samplerParams[SmP.startOffset], 0.25);
    expect(fake2.samplerCalls, hasLength(3));
    expect(fake2.samplerParams[m.id]![SmP.rootNote], 60);
  });

  test('old document (no sampler block) → defaults, nothing sent; defaults not saved', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    const doc = ProjectDocument(
        samples: {'k': 'kick.wav'}, channels: [ChannelDoc(id: 1, name: 'x', sample: 'k')]);
    await c.read(channelRackProvider.notifier).loadFrom(doc, const {'k': '/k/kick.wav'});
    expect(c.read(channelRackProvider).single.samplerParams, kSamplerDefaults);
    expect(fake.samplerCalls, isEmpty);
    final json = captureDocument(c).toJson();
    expect(((json['channels'] as List).single as Map).containsKey('sampler'), isFalse);
  });

  test('delete + undo keeps sampler params; delete / reset close the settings window', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/kick.wav');
    rack.setSamplerParam(id, SmP.mono, 1);
    c.read(windowManagerProvider.notifier).openChannelSettings(id);
    rack.remove(id);
    expect(_windows(c, WindowKind.channelSettings), isEmpty);
    await c.read(historyProvider.notifier).undo();
    final m = c.read(channelRackProvider).single;
    expect(m.samplerParams[SmP.mono], 1);
    expect(fake.samplerParams[m.id]![SmP.mono], 1);
    c.read(windowManagerProvider.notifier).openChannelSettings(m.id);
    rack.reset();
    expect(_windows(c, WindowKind.channelSettings), isEmpty);
  });

  test('loop start never passes loop end (knob, document, undo)', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/kick.wav');
    rack.setSamplerParam(id, SmP.loopEnd, 0.4);
    rack.setSamplerParam(id, SmP.loopStart, 0.9);
    expect(c.read(channelRackProvider).single.samplerParams[SmP.loopStart], 0.4);
    rack.setSamplerParam(id, SmP.loopEnd, 0.1);
    expect(c.read(channelRackProvider).single.samplerParams[SmP.loopEnd], 0.4);
    await c.read(historyProvider.notifier).undo();
    await c.read(historyProvider.notifier).undo();
    final ps = c.read(channelRackProvider).single.samplerParams;
    expect(ps[SmP.loopStart], lessThanOrEqualTo(ps[SmP.loopEnd]));
    final n = normalisedSamplerParams({'loopStart': 0.8, 'loopEnd': 0.2});
    expect(n[SmP.loopStart], lessThanOrEqualTo(n[SmP.loopEnd]));
  });
}

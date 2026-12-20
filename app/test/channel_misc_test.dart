import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_misc.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
    ]);

Finder _k(String s) => find.byKey(Key(s));

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.f6);
  await tester.pumpAndSettle();
}

/// Sampler channel with Channel settings open on Misc.
Future<int> _openSamplerMisc(WidgetTester tester, ProviderContainer c) async {
  await _pump(tester, c);
  final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
  await tester.pumpAndSettle();
  await tester.tap(_k('chName0'));
  await tester.pumpAndSettle();
  await _tap(tester, _k('csTabMisc'));
  return id;
}

/// Synth channel with its window open on Misc.
Future<int> _openSynthMisc(WidgetTester tester, ProviderContainer c) async {
  await _pump(tester, c);
  final id = c.read(channelRackProvider.notifier).addSynth();
  await tester.pumpAndSettle();
  await tester.tap(_k('chName0'));
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(_k('chName0'));
  await tester.pumpAndSettle();
  await _tap(tester, _k('synthTabMisc'));
  return id;
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _drag(WidgetTester tester, Finder f, Offset by) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  final g = await tester.startGesture(tester.getCenter(f));
  await g.moveBy(by / 2);
  await g.moveBy(by / 2);
  await tester.pump();
  await g.up();
  await tester.pumpAndSettle();
}

int _depth(ProviderContainer c) => c.read(historyProvider.notifier).depth;
List<double> _misc(ProviderContainer c, int id) => c.read(channelRackProvider.notifier).byId(id)!.misc;

void main() {
  test('param table matches the engine ids', () {
    expect(kMiscParams, hasLength(28));
    expect(kMiscDefaults[MiP.levelVol], 1);
    expect(kMiscDefaults[MiP.arpSpeed], 1);
    expect(kMiscDefaults[MiP.echoTime], 3);
    expect(kMiscDefaults[MiP.velVol], 1);
    expect(kMiscParams[MiP.arpChord].max, 8);
    expect(kMiscParams[MiP.echoPitch].min, -12);
    expect(kAutoLevelPan, 10);
    expect(kAutoLevelModY, 13);
    expect(formatMiscParam(MiP.arpSpeed, 1), '1/16');
    expect(formatMiscParam(MiP.echoTime, 0), 'Fat');
    expect(formatMiscParam(MiP.arpDir, 3), 'Up-down');
  });

  testWidgets('sampler Misc: sections above polyphony; knob drag is one undo step', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openSamplerMisc(tester, c);
    for (final s in ['Níveis', 'Tempo', 'Arpejador', 'Eco / Fat', 'Tracking', 'Polifonia']) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(tester.getTopLeft(find.text('Níveis')).dy, lessThan(tester.getTopLeft(find.text('Polifonia')).dy));
    for (final n in [MiP.levelModX, MiP.levelModY, MiP.keyModX, MiP.velModY, MiP.echoModX]) {
      expect(_k('miscParam$n'), findsOneWidget);
    }
    final d0 = _depth(c);
    await _drag(tester, _k('miscParam${MiP.gate}'), const Offset(0, -40));
    expect(_misc(c, id)[MiP.gate], greaterThan(0));
    expect(_depth(c), d0 + 1);
    expect(fake.miscCalls.where((s) => s.startsWith('$id:${MiP.gate}:')), isNotEmpty);
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(_misc(c, id)[MiP.gate], 0);
    expect(fake.miscParams[id]![MiP.gate], 0);
  });

  testWidgets('arp direction buttons, chord menu, range/repeat steppers', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openSamplerMisc(tester, c);
    final d0 = _depth(c);
    await _tap(tester, _k('miscArpDir3'));
    expect(_misc(c, id)[MiP.arpDir], 3);
    expect(_depth(c), d0 + 1);
    await _tap(tester, _k('miscChord'));
    await _tap(tester, find.text('m7').last);
    expect(_misc(c, id)[MiP.arpChord], 5);
    await _tap(tester, _k('miscStepPlus${MiP.arpRange}'));
    await _tap(tester, _k('miscStepPlus${MiP.arpRange}'));
    expect(_misc(c, id)[MiP.arpRange], 3);
    await _tap(tester, _k('miscStepPlus${MiP.arpRepeat}'));
    await _tap(tester, _k('miscStepMinus${MiP.arpRepeat}'));
    await _tap(tester, _k('miscStepMinus${MiP.arpRepeat}')); // floor 1: no-op
    expect(_misc(c, id)[MiP.arpRepeat], 1);
    expect(_depth(c), d0 + 6);
    expect(fake.miscParams[id]![MiP.arpChord], 5);
  });

  testWidgets('echo: count stepper, ping-pong toggle, fat mode', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openSamplerMisc(tester, c);
    await _tap(tester, _k('miscStepPlus${MiP.echoCount}'));
    expect(_misc(c, id)[MiP.echoCount], 1);
    await _tap(tester, _k('miscSwitch${MiP.echoPingPong}'));
    expect(_misc(c, id)[MiP.echoPingPong], 1);
    await _tap(tester, _k('miscFat'));
    expect(_misc(c, id)[MiP.echoTime], 0);
    expect(find.text('Fat'), findsWidgets);
    await _tap(tester, _k('miscFat'));
    expect(_misc(c, id)[MiP.echoTime], kEchoDefaultTime);
    await _drag(tester, _k('miscParam${MiP.echoFeedback}'), const Offset(0, -30));
    expect(_misc(c, id)[MiP.echoFeedback], greaterThan(0.5));
  });

  testWidgets('levels knobs offer "Criar clipe de automação" (kinds 10..13)', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openSamplerMisc(tester, c);
    for (final (n, kind) in [(MiP.levelPan, 10), (MiP.levelVol, 11), (MiP.levelModX, 12), (MiP.levelModY, 13)]) {
      await tester.ensureVisible(_k('miscParam$n'));
      await tester.pumpAndSettle();
      await tester.tap(_k('miscParam$n'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Criar clipe de automação'));
      await tester.pumpAndSettle();
      expect(c.read(automationsProvider).any((a) => a.target == AutoTarget(kind, id)), isTrue, reason: '$kind');
    }
    // Default vol 1 of 0..2 → flat 0.5.
    final vol = c.read(automationsProvider).firstWhere((a) => a.target.kind == kAutoLevelVol);
    expect(vol.points.first.v, 0.5);
  });

  testWidgets('synth channels open Misc: vol/pan tracking only, no Mod X/Y', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openSynthMisc(tester, c);
    expect(find.text('Arpejador'), findsOneWidget);
    for (final n in [MiP.levelPan, MiP.levelVol, MiP.keyVol, MiP.keyPan, MiP.velVol, MiP.velPan]) {
      expect(_k('miscParam$n'), findsOneWidget, reason: '$n');
    }
    for (final n in kMiscSamplerOnly) {
      expect(_k('miscParam$n'), findsNothing, reason: '$n');
    }
    expect(find.text('Polifonia'), findsNothing);
    await _tap(tester, _k('miscArpDir1'));
    expect(_misc(c, id)[MiP.arpDir], 1);
    expect(fake.miscParams[id]![MiP.arpDir], 1);
    expect(c.read(channelRackProvider.notifier).setMiscParam(id, MiP.keyModX, 0.5), isFalse);
  });

  testWidgets('slot exhaustion shows the Portuguese hint', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openSamplerMisc(tester, c);
    fake.noteFxDroppedOf[id] = -2;
    await _tap(tester, _k('miscArpDir1'));
    expect(c.read(hintProvider), kNoteFxFullHint);
  });

  test('document round trip; replay sends only non-defaults', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final s = await rack.add('/k/kick.wav');
    final y = rack.addSynth();
    rack.setMiscParam(s, MiP.arpDir, 2);
    rack.setMiscParam(s, MiP.levelModX, -0.25);
    rack.setMiscParam(y, MiP.echoCount, 4);
    rack.setMiscParam(y, MiP.velVol, 0.5);
    final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
    final chs = (json['channels'] as List).cast<Map>();
    expect(chs[0]['misc'], {'levelModX': -0.25, 'arpDir': 2.0});
    expect(chs[1]['misc'], {'echoCount': 4.0, 'velVol': 0.5});
    final doc = ProjectDocument.fromJson(json);
    final fake2 = FakeEngine();
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    await c2.read(channelRackProvider.notifier).loadFrom(doc, const {'s1': '/k/kick.wav'});
    final l = c2.read(channelRackProvider);
    expect(l[0].misc[MiP.arpDir], 2);
    expect(l[1].misc[MiP.echoCount], 4);
    expect(fake2.miscCalls, hasLength(4));
  });

  test('old document → defaults; no misc block when all default; clamped', () async {
    expect(ChannelDoc.fromJson({'id': 1, 'name': 'x', 'sample': 'k'}).misc, kMiscDefaults);
    final d = ChannelDoc.fromJson({
      'id': 1, 'name': 'x', 'sample': 'k',
      'misc': {'arpRange': 9, 'nope': 1},
    });
    expect(d.misc[MiP.arpRange], 4);
    expect(() => ChannelDoc.fromJson({'id': 1, 'name': 'x', 'sample': 'k', 'misc': 3}), throwsFormatException);
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await c.read(channelRackProvider.notifier).add('/k/kick.wav');
    final ch = (captureDocument(c).toJson()['channels'] as List).single as Map;
    expect(ch.containsKey('misc'), isFalse);
  });

  test('restore after delete replays misc', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    rack.setMiscParam(id, MiP.shift, 0.5);
    final m = rack.byId(id)!;
    final nid = await rack.restore(m, 1);
    expect(fake.miscParams[nid]![MiP.shift], 0.5);
  });
}

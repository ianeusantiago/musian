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
import 'package:musian/ui/channel_settings/envelope_graph.dart';
import 'package:musian/ui/controls/knob.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
    ]);

Finder _k(String s) => find.byKey(Key(s));

Future<int> _openIns(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.f6);
  await tester.pumpAndSettle();
  final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
  await tester.pumpAndSettle();
  await tester.tap(_k('chName0'));
  await tester.pumpAndSettle();
  await _tap(tester, _k('csTabIns'));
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

void main() {
  test('INS param table: layout, ranges, defaults', () {
    expect(kInsParams, hasLength(86));
    expect(kAllSamplerParams, hasLength(16 + 86));
    expect(kSamplerDefaults, hasLength(102));
    expect(insEnv(1, InsP.on), 16);
    expect(insEnv(4, InsP.tempo), 63);
    expect(insLfo(0, InsP.lfoAmount), 64);
    expect(insLfo(4, InsP.lfoGlobal), 98);
    expect(insFilter(InsP.filterType), 101);
    expect(insAddress(insEnv(3, InsP.decay)), (3, InsP.decay));
    expect(insAddress(insLfo(2, InsP.lfoShape)), (2, InsP.lfoShape));
    expect(insAddress(insFilter(InsP.modX)), (5, 0));
    expect(kSamplerDefaults[insEnv(1, InsP.sustain)], 1);
    expect(kSamplerDefaults[insLfo(0, InsP.lfoSpeed)], 0.5);
    expect(kSamplerDefaults[insFilter(InsP.modX)], 1);
    expect(kAllSamplerParams[insEnv(2, InsP.amount)].min, -1);
    expect(kAllSamplerParams[insLfo(1, InsP.lfoShape)].max, 2);
    expect(kAllSamplerParams[insLfo(1, InsP.lfoShape)].whole, isTrue);
    expect(kAllSamplerParams[insFilter(InsP.filterType)].max, 7);
  });

  testWidgets('5 target buttons; Pan shows the LFO only; LED toggles on', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openIns(tester, c);
    final labels = ['PAN', 'VOL', 'MOD X', 'MOD Y', 'PITCH'];
    for (var i = 0; i < 5; i++) {
      expect(find.descendant(of: _k('insTarget$i'), matching: find.text(labels[i])), findsOneWidget);
    }
    expect(_k('insTarget5'), findsNothing);
    // Opens on VOL.
    expect(_k('insEnvPanel'), findsOneWidget);
    await _tap(tester, _k('insTarget0'));
    expect(_k('insEnvPanel'), findsNothing);
    expect(_k('insLfoPanel'), findsOneWidget);
    await _tap(tester, _k('insTarget1'));
    await _tap(tester, _k('insEnvLed'));
    expect(fake.insParams[(id, 1, InsP.on)], 1);
    expect(c.read(channelRackProvider).single.samplerParams[insEnv(1, InsP.on)], 1);
    await _tap(tester, _k('insEnvLed'));
    expect(fake.insParams[(id, 1, InsP.on)], 0);
  });

  testWidgets('knob drag sends its param, one undo step; graph repaints', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openIns(tester, c);
    await _tap(tester, _k('insTarget2'));
    final n = insEnv(2, InsP.attack);
    final before = _depth(c);
    EnvelopeGraphPainter painter() =>
        tester.widget<CustomPaint>(_k('insEnvGraph')).painter! as EnvelopeGraphPainter;
    expect(painter().attack, 0);
    await _drag(tester, _k('csParam$n'), const Offset(0, -40));
    final v = fake.insParams[(id, 2, InsP.attack)]!;
    expect(v, greaterThan(0));
    expect(_depth(c), before + 1);
    expect(painter().attack, v);
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(fake.insParams[(id, 2, InsP.attack)], 0);
    expect(painter().attack, 0);
  });

  testWidgets('LFO shape buttons, tempo and global toggles', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openIns(tester, c);
    await _tap(tester, _k('insTarget4'));
    await _tap(tester, _k('insShape2'));
    expect(fake.insParams[(id, 4, InsP.lfoShape)], 2);
    await _tap(tester, _k('csSwitch${insLfo(4, InsP.lfoTempo)}'));
    expect(fake.insParams[(id, 4, InsP.lfoTempo)], 1);
    await _tap(tester, _k('csSwitch${insLfo(4, InsP.lfoGlobal)}'));
    expect(fake.insParams[(id, 4, InsP.lfoGlobal)], 1);
    await _tap(tester, _k('csSwitch${insEnv(4, InsP.tempo)}'));
    expect(fake.insParams[(id, 4, InsP.tempo)], 1);
  });

  testWidgets('filter Mod X / Mod Y knobs and type menu', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openIns(tester, c);
    await _drag(tester, _k('csParam${insFilter(InsP.modX)}'), const Offset(0, 40));
    expect(fake.insParams[(id, 5, InsP.modX)], lessThan(1));
    await _drag(tester, _k('csParam${insFilter(InsP.modY)}'), const Offset(0, -40));
    expect(fake.insParams[(id, 5, InsP.modY)], greaterThan(0));
    await _tap(tester, _k('insFilterType'));
    await _tap(tester, find.text('SVF LP').last);
    expect(fake.insParams[(id, 5, InsP.filterType)], 6);
    expect(find.text('SVF LP ▾'), findsOneWidget);
  });

  testWidgets('Mod X / Mod Y "Criar clipe de automação" make kinds 8 / 9', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _openIns(tester, c);
    for (final (n, kind) in [(InsP.modX, kAutoModX), (InsP.modY, kAutoModY)]) {
      final f = _k('csParam${insFilter(n)}');
      await tester.ensureVisible(f);
      await tester.tap(f, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Criar clipe de automação'));
      await tester.pumpAndSettle();
      expect(c.read(automationsProvider).last.target, AutoTarget(kind, id));
    }
    expect(kAutoModX, 8);
    expect(kAutoModY, 9);
    expect(AutoTarget(kAutoModX, id).onChannel, isTrue);
    fake.autoValues[(kAutoModX, id, 0, 0)] = 0.25;
    c.read(projectProvider.notifier).toggleSongMode();
    c.read(projectProvider.notifier).togglePlay();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<Knob>(_k('csParam${insFilter(InsP.modX)}')).value, closeTo(0.25, 1e-6));
  });

  test('document round trip; replay sends only non-default INS params', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/kick.wav');
    rack.setSamplerParam(id, insEnv(1, InsP.on), 1);
    rack.setSamplerParam(id, insEnv(1, InsP.release), 0.4);
    rack.setSamplerParam(id, insLfo(0, InsP.lfoAmount), -0.5);
    rack.setSamplerParam(id, insFilter(InsP.filterType), 3);
    rack.setSamplerParam(id, SmP.reverse, 1);
    final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
    final ch = (json['channels'] as List).single as Map;
    expect(ch['sampler'], {
      'reverse': 1.0,
      'ins': {
        'vol': {'on': 1.0, 'release': 0.4},
        'pan': {'lfoAmount': -0.5},
        'filter': {'type': 3.0},
      },
    });
    final doc = ProjectDocument.fromJson(json);
    final fake2 = FakeEngine();
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    await c2.read(channelRackProvider.notifier).loadFrom(doc, const {'s1': '/k/kick.wav'});
    final m = c2.read(channelRackProvider).single;
    expect(m.samplerParams[insEnv(1, InsP.release)], 0.4);
    expect(m.samplerParams[insFilter(InsP.filterType)], 3);
    expect(fake2.insCalls, hasLength(4));
    expect(fake2.samplerCalls, hasLength(1));
    expect(fake2.insParams[(m.id, 0, InsP.lfoAmount)], -0.5);
  });

  test('old document → INS defaults; bad values clamped', () {
    final d = ChannelDoc.fromJson({'id': 1, 'name': 'x', 'sample': 'k'});
    expect(d.samplerParams, kSamplerDefaults);
    final d2 = ChannelDoc.fromJson({
      'id': 1,
      'name': 'x',
      'sample': 'k',
      'sampler': {
        'ins': {
          'vol': {'attack': 5, 'nope': 1},
          'filter': {'type': 9.3},
        },
      },
    });
    expect(d2.samplerParams[insEnv(1, InsP.attack)], 1);
    expect(d2.samplerParams[insFilter(InsP.filterType)], 7);
    expect(() => ChannelDoc.fromJson({'id': 1, 'name': 'x', 'sample': 'k', 'sampler': {'ins': 3}}),
        throwsFormatException);
  });

  test('synth channels are unaffected', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    expect(rack.setSamplerParam(id, insEnv(1, InsP.on), 1), isFalse);
    expect(rack.applySamplerParam(id, insFilter(InsP.modX), 0.2), isFalse);
    expect(fake.insCalls, isEmpty);
    final ch = (captureDocument(c).toJson()['channels'] as List).single as Map;
    expect(ch.containsKey('sampler'), isFalse);
  });

  test('formatting', () {
    expect(formatSamplerParam(insEnv(1, InsP.attack), 0.5), '1.25 s');
    expect(formatSamplerParam(insEnv(1, InsP.sustain), 0.5), '50 %');
    expect(formatSamplerParam(insLfo(1, InsP.lfoShape), 1), 'Triângulo');
    expect(formatSamplerParam(insFilter(InsP.filterType), 0), 'Fast LP');
    expect(formatSamplerParam(insLfo(1, InsP.lfoSpeed), 0), '0.05 Hz');
  });
}

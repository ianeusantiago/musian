import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_groups.dart';
import 'package:musian/state/channel_misc.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instrument_presets.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sampler_settings.dart';

import 'fake_engine.dart';

/// The project as JSON, with channel ids replaced by rack positions (an undo
/// brings channels back under new ids).
String _fingerprint(ProviderContainer c) {
  final j = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
  final ids = <Object?, int>{};
  for (final (i, x) in (j['channels'] as List).indexed) {
    ids[(x as Map)['id']] = i;
    x['id'] = i;
  }
  for (final x in (j['channels'] as List).cast<Map>()) {
    if (x['layer'] case final List l) x['layer'] = [for (final k in l) ids[k]];
  }
  for (final p in (j['patterns'] as List? ?? []).cast<Map>()) {
    final chans = (p['channels'] as List? ?? []).cast<Map>().toList();
    for (final x in chans) {
      x['channel'] = ids[x['channel']];
    }
    p['channels'] = chans..sort((a, b) => (a['channel'] as int).compareTo(b['channel'] as int));
  }
  final autos = (j['automation'] as List? ?? []).cast<Map>().toList();
  for (final a in autos) {
    final t = a['target'] as Map;
    if (AutoTarget(t['kind'] as int).onChannel) t['a'] = ids[t['a']];
  }
  j['automation'] = autos..sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
  final tracks = j['tracks'] as List;
  while (tracks.isNotEmpty && ((tracks.last as Map)['clips'] as List).isEmpty) {
    tracks.removeLast();
  }
  for (final t in tracks) {
    ((t as Map)['clips'] as List).sort((x, y) => jsonEncode(x).compareTo(jsonEncode(y)));
  }
  return const JsonEncoder.withIndent(' ').convert(j);
}

/// The engine holds the samples the rack shows.
void _expectMirrored(ProviderContainer c, FakeEngine f, String why) {
  expect({
    for (final e in f.padLayers.entries)
      if (f.channels.contains(e.key.$1)) e.key: e.value,
  }, {
    for (final m in c.read(channelRackProvider))
      for (final (i, p) in m.pads.indexed)
        for (final (k, l) in p.layers.indexed)
          if (l != null) (m.id, i, k): (l.path, l.lo, l.hi),
  }, reason: why);
}

/// 60 random edits, undos and redos that overlap slow sample loads; then
/// everything undone and redone must give the same project again.
/// [presets]: presets are opened too, in channels of any kind and as new ones.
Future<void> _session(int seed, {bool presets = false}) async {
  final r = Random(seed);
  final f = FakeEngine()..failNames.add('bad.wav');
  final c = ProviderContainer(overrides: [
    engineProvider.overrideWithValue(f),
    audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
    windowTitleProvider.overrideWithValue((_) {}),
  ]);
  addTearDown(c.dispose);
  c.listen(channelRackProvider, (_, _) {});
  final rack = c.read(channelRackProvider.notifier), h = c.read(historyProvider.notifier);
  final autos = c.read(automationsProvider.notifier);
  var bottom = _fingerprint(c);
  const files = ['/k/a.wav', '/k/b.wav', '/k/a.wav', '/k/bad.wav'];
  final running = <Future<Object?>>[];
  InstrumentSpec spec() => kInstruments[r.nextInt(3)];
  Future<Object?> quiet(Future<Object?> work) =>
      work.then<Object?>((x) => x, onError: (Object e) => e is MusianLoadException ? null : throw e);

  for (var step = 0; step < 60; step++) {
    await Future<void>.delayed(Duration.zero);
    final gate = f.padGate = Completer<void>();
    final ticks = r.nextInt(5);
    unawaited(() async {
      for (var i = 0; i < ticks; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      gate.complete();
    }());
    final chans = c.read(channelRackProvider);
    ChannelModel? pick(bool Function(ChannelModel) t) {
      final l = chans.where(t).toList();
      return l.isEmpty ? null : l[r.nextInt(l.length)];
    }

    final op = r.nextInt(presets ? 34 : 26);
    final inst = pick((x) => x.instrument != null), pads = pick((x) => x.instrument?.hasPads ?? false);
    final any = pick((_) => true);
    final pad = r.nextInt(3), layer = r.nextInt(4);
    Future<Object?>? work;
    switch (op) {
      case 0 when chans.length < 5:
        spec().add(rack);
      case 1 when chans.length < 5:
        r.nextBool() ? rack.addSynthUndoable() : await rack.addFromPicker();
      case 2 when any != null:
        if (r.nextInt(3) == 0) rack.remove(any.id);
      case 3 when any != null && chans.length < 5:
        work = rack.clone(any.id);
      case 4 when any != null:
        rack.replaceInstrument(any.id, r.nextInt(4) == 0 ? null : spec());
      case 5 when any != null:
        if (r.nextInt(3) == 0) {
          c.read(rackSelectionProvider.notifier).set({any.id});
          rack.addLayer();
        }
      case 6 || 7:
        r.nextBool() ? running.add(h.undo()) : await h.undo();
        continue;
      case 8:
        presets && r.nextBool() ? running.add(h.redo()) : await h.redo();
        continue;
      case 9 when inst != null:
        final drag = rack.beginKnobDrag(inst.id, ChannelParam.instrument(r.nextInt(inst.instrumentParams.length)))!
          ..set(r.nextDouble())
          ..set(r.nextDouble());
        if (r.nextInt(3) == 0) {
          await h.undo();
          drag
            ..set(.123)
            ..end();
          continue;
        }
        drag.end();
      case 10 when inst != null:
        rack.setInstrumentParam(inst.id, r.nextInt(inst.instrumentParams.length), r.nextDouble());
      case 11 when inst != null:
        final names = inst.instrument!.presets.keys.toList();
        work = rack.applyInstrumentPreset(inst.id, names[r.nextInt(names.length)]);
      case 12 || 13 || 14 when pads != null:
        work = quiet(rack.loadPadSample(pads.id, pad, files[r.nextInt(4)], layer: layer));
      case 15 when pads != null:
        rack.clearPadLayer(pads.id, pad, layer);
      case 16 when pads != null:
        rack.splitPadLayers(pads.id, pad);
      case 17 when pads != null:
        rack.setPadInsert(pads.id, pad, r.nextInt(34) - 1);
      case 18 when pads != null:
        final lo = r.nextDouble() * .5;
        rack.setPadLayerRange(pads.id, pad, layer, lo, lo + .4);
      case 19 when pads != null:
        final from = pick((x) => x.instrument?.hasPads ?? false)!;
        final json = jsonDecode(jsonEncode(exportInstrument(from))) as Map;
        if (r.nextInt(4) == 0) {
          (json['pads'] ??= <Object?>[]).add({
            'pad': 9,
            'layers': [
              {'layer': 0, 'sample': '/k/bad.wav'},
            ],
          });
        }
        work = quiet(rack.importInstrumentState(pads.id, json));
      case 20 when inst != null:
        autos.createClip(
            AutoTarget(kAutoInstrumentParam, inst.id, r.nextInt(inst.instrumentParams.length)), 'p', .5);
      case 21 when any != null:
        autos.createClip(AutoTarget(const [0, 1, 2, 8, 9, 10, 11, 12, 13][r.nextInt(9)], any.id), 'q', .4);
      case 22 when any != null:
        final p = [SmP.pitchCents, SmP.slideMs, insFilter(InsP.modX), insLfo(1, InsP.lfoAmount)][r.nextInt(4)];
        final s = kAllSamplerParams[p];
        rack.setSamplerParam(any.id, p, s.clamp(s.min + r.nextDouble() * (s.max - s.min)));
      case 23 when any != null:
        final p = r.nextInt(kMiscParams.length);
        final s = kMiscParams[p];
        rack.setMiscParam(any.id, p, s.clamp(s.min + r.nextDouble() * (s.max - s.min)));
      case 24 when any != null:
        rack.setStep(any.id, r.nextInt(16), r.nextBool());
      case 25:
        if (r.nextInt(3) != 0) continue;
        await Future.wait(running);
        await h.settled();
        await pumpEventQueue();
        final saved = _fingerprint(c);
        final doc =
            ProjectDocument.fromJson(jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map<String, Object?>);
        expect(await c.read(projectFileProvider.notifier).replayForTest(doc, doc.samples), isEmpty);
        expect(_fingerprint(c), saved, reason: 'reload');
        bottom = saved;
        continue;
      case >= 31:
        List<int> routes() => [
              for (final m in c.read(channelRackProvider)) ...[m.insert, for (final p in m.pads) p.insert],
            ];
        final from = routes(), used = {...from}.where((i) => i > 0).toList();
        final a = used.isEmpty ? 1 + r.nextInt(5) : used[r.nextInt(used.length)], b = a == 1 ? 2 : a - 1;
        if (c.read(mixerProvider.notifier).moveInsert(a, b - a)) {
          expect(routes(), [for (final i in from) i == a ? b : i == b ? a : i]);
        }
      case >= 26 when any != null && (op != 26 || chans.length < 5):
        final from = pick((x) => instrumentPresetType(x) != null);
        if (from == null) continue;
        final json = jsonDecode(jsonEncode(instrumentPresetData(from))) as Map;
        if (r.nextInt(3) == 0 && (from.instrument?.hasPads ?? false)) {
          (json['pads'] ??= <Object?>[]).add({
            'pad': 9,
            'layers': [
              {'layer': 0, 'sample': files[r.nextInt(4)]},
              {'layer': 1, 'sample': files[r.nextInt(4)]},
            ],
          });
        }
        work = quiet(rack.openInstrumentPreset(instrumentPresetType(from)!, json, channel: op == 26 ? null : any.id));
    }
    if (r.nextInt(3) > 0) {
      if (work != null) running.add(work); // left running
      await Future<void>.delayed(Duration.zero);
      continue;
    }
    await work;
    await pumpEventQueue();
  }

  f.padGate = null;
  await Future.wait(running);
  await h.settled();
  await pumpEventQueue(times: 200);
  _expectMirrored(c, f, 'end');
  expect(f.channels, {for (final m in c.read(channelRackProvider)) m.id}, reason: 'no channel left behind');
  final end = _fingerprint(c), depth = h.depth;
  while (h.depth > 0) {
    await h.undo();
  }
  _expectMirrored(c, f, 'undone');
  expect(_fingerprint(c), bottom, reason: 'all undone');
  while (h.depth < depth) {
    await h.redo();
  }
  _expectMirrored(c, f, 'redone');
  expect(_fingerprint(c), end, reason: 'all undone and redone');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const from = int.fromEnvironment('SEED'), count = int.fromEnvironment('N');
  for (final seed in count > 0 ? [for (var i = 0; i < count; i++) from + i] : [775, 1023, 9199, 1, 2, 3]) {
    test('slow loads, edits and undo mixed (seed $seed)', () => _session(seed));
  }

  for (final seed in count > 0 ? [for (var i = 0; i < count; i++) from + i] : [1, 2, 3, 4, 5, 6]) {
    test('the same with presets (seed $seed)', () => _session(seed, presets: true));
  }

  test('an insert moved while a channel is cloned takes the copy along', () async {
    final fake = FakeEngine();
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    c.listen(channelRackProvider, (_, _) {});
    final rack = c.read(channelRackProvider.notifier);
    final id = instrumentOfType('drumpads')!.add(rack);
    await rack.loadPadSample(id, 0, '/k/a.wav');
    rack.applyInsert(id, 3);
    rack.setPadInsert(id, 0, 4);
    final gate = fake.padGate = Completer<void>();
    final work = rack.clone(id);
    expect(c.read(mixerProvider.notifier).moveInsert(3, 1), isTrue);
    gate.complete();
    final copy = (await work)!;
    for (final x in [id, copy]) {
      final m = rack.byId(x)!;
      expect((m.insert, m.pads[0].insert), (4, 3));
      expect((fake.channelRoute[x], fake.padInserts[(x, 0)]), (4, 3));
    }
  });

  test('what changes while a redo decodes is not put back by it', () async {
    final fake = FakeEngine();
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    c.listen(channelRackProvider, (_, _) {});
    final rack = c.read(channelRackProvider.notifier), h = c.read(historyProvider.notifier);
    final id = instrumentOfType('drumpads')!.add(rack);
    rack.setPadInsert(id, 0, 3);
    rack.setPadInsert(id, 1, 7);
    await rack.importInstrumentState(id, {
      'params': instrumentOfType('drumpads')!.defaults,
      'pads': [
        for (final i in [0, 1]) {'pad': i, 'layers': [{'layer': 0, 'sample': '/k/$i.wav'}]},
      ],
    });
    await h.undo();
    final gate = fake.padGate = Completer<void>();
    final redone = h.redo();
    expect(c.read(mixerProvider.notifier).moveInsert(3, 1), isTrue);
    rack.setPadInsert(id, 1, 9);
    rack.setInstrumentParam(id, PadP.output, .123);
    gate.complete();
    await redone;
    List<Object?> now() => [
          for (final i in [0, 1]) ...[rack.byId(id)!.pads[i].insert, fake.padInserts[(id, i)], rack.byId(id)!.pads[i].first?.path],
          rack.byId(id)!.instrumentParams[PadP.output],
        ];
    expect(now(), [4, 4, '/k/0.wav', 9, 9, '/k/1.wav', .123]);
    fake.padGate = null;
    for (var i = 0; i < 4; i++) {
      await h.undo();
    }
    expect(now().take(6), [3, 3, null, 7, 7, null]);
  });

  group('an import still loading', () {
    late FakeEngine fake;
    late ChannelRack rack;
    late History history;
    late int id;
    final spec = instrumentOfType('drumpads')!;
    setUp(() async {
      fake = FakeEngine()..failNames.add('bad.wav');
      final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
      addTearDown(c.dispose);
      c.listen(channelRackProvider, (_, _) {});
      rack = c.read(channelRackProvider.notifier);
      history = c.read(historyProvider.notifier);
      id = spec.add(rack);
      await pumpEventQueue();
    });
    PadModel pad(int channel, [int i = 0]) => rack.byId(rack.resolve(channel))!.pads[i];
    Map<String, Object?> json(List<(int, int, String)> samples) => {
          'params': spec.defaults,
          'pads': [
            for (final (p, k, s) in samples)
              {
                'pad': p,
                'layers': [
                  {'layer': k, 'sample': s},
                ],
              },
          ],
        };

    /// Imports two samples; returns when only the first has landed.
    Future<(Future<bool>, Completer<void>)> half() async {
      final first = fake.padGate = Completer();
      final work = rack.importInstrumentState(id, json([(0, 0, '/k/a.wav'), (1, 0, '/k/b.wav')]));
      final second = fake.padGate = Completer();
      first.complete();
      await pumpEventQueue();
      expect(pad(id).first?.path, '/k/a.wav');
      return (work, second);
    }

    for (final (how, act) in <(String, FutureOr<void> Function())>[
      ('replaced', () => rack.replaceInstrument(id, instrumentOfType('kick'))),
      ('deleted', () => rack.remove(id)),
      ('taken out by undo', () => history.undo()),
    ]) {
      test('channel $how: it comes back without the sample that had no step', () async {
        final (work, second) = await half();
        await act();
        second.complete();
        expect(await work, isFalse);
        fake.padGate = null;
        how == 'taken out by undo' ? await history.redo() : await history.undo();
        expect(pad(id), const PadModel());
        expect(fake.padLayers.keys.where((k) => k.$1 == rack.resolve(id)), isEmpty);
        expect(history.depth, 1);
      });
    }

    for (final landed in [true, false]) {
      test('undo brings back the same sample ${landed ? 'after' : 'before'} the import put it there: it stays', () async {
        await rack.loadPadSample(id, 0, '/k/a.wav');
        rack.clearPadLayer(id, 0, 0);
        final Future<bool> work;
        if (landed) {
          final (w, second) = await half();
          work = w;
          await history.undo();
          second.complete();
        } else {
          final gate = fake.padGate = Completer();
          work = rack.importInstrumentState(id, json([(0, 0, '/k/a.wav'), (1, 0, '/k/b.wav')]));
          await pumpEventQueue();
          final undone = history.undo();
          gate.complete();
          await undone;
        }
        fake.padGate = null;
        expect(await work, isTrue);
        expect([pad(id).first?.path, pad(id, 1).first?.path], ['/k/a.wav', '/k/b.wav']);
        await history.undo();
        expect([pad(id).first?.path, pad(id, 1).first?.path], ['/k/a.wav', null]);
        await history.undo(); // the first load
        expect(pad(id), const PadModel());
      });
    }

    test('channel cloned: the copy has no part of the import', () async {
      final (work, second) = await half();
      final copy = await rack.clone(id);
      second.complete();
      expect(await work, isTrue);
      expect(pad(copy!), const PadModel());
      expect(pad(id).first!.path, '/k/a.wav');
      await history.undo();
      expect(pad(id), const PadModel());
    });

    test('a pad edit made meanwhile does not bring the sample back when undone', () async {
      final (work, second) = await half();
      expect(rack.setPadInsert(id, 0, 5), isTrue);
      second.complete();
      fake.padGate = null;
      expect(await work, isTrue);
      expect(pad(id).first!.path, '/k/a.wav');
      await history.undo();
      expect(pad(id), const PadModel(insert: 5));
      await history.undo();
      expect(pad(id), const PadModel());
      await history.redo();
      expect(pad(id), const PadModel(insert: 5));
      await history.redo();
      expect(pad(id).first!.path, '/k/a.wav');
    });

    test('a failing import does not take out what another one recorded', () async {
      final gate = fake.padGate = Completer();
      final bad = rack.importInstrumentState(id, json([(0, 0, '/k/b.wav'), (9, 0, '/k/bad.wav')]));
      final good = rack.importInstrumentState(id, json([(0, 0, '/k/b.wav')]));
      gate.complete();
      await expectLater(bad, throwsA(isA<MusianLoadException>()));
      expect(await good, isTrue);
      expect(pad(id).first?.path, '/k/b.wav');
      await history.undo();
      expect(pad(id), const PadModel());
      await history.redo();
      expect(pad(id).first?.path, '/k/b.wav');
    });

    test('a preset or sample that waits its turn is dropped when the channel gets another instrument', () async {
      final other = spec.add(rack);
      final gate = fake.padGate = Completer();
      final first = rack.loadPadSample(other, 0, '/k/a.wav');
      final preset = rack.importInstrumentState(id, json([(3, 0, '/k/b.wav')]));
      final kit = rack.applyInstrumentPreset(id, 'Kit seco');
      final sample = rack.loadPadSample(id, 2, '/k/b.wav');
      final kick = instrumentOfType('kick')!;
      expect(rack.replaceInstrument(id, kick), isTrue);
      final depth = history.depth;
      gate.complete();
      expect(await first, isTrue);
      expect(await Future.wait([preset, kit, sample]), [false, false, false]);
      final now = rack.byId(rack.resolve(id))!;
      expect(now.instrumentParams, kick.defaults);
      expect(now.pads, isEmpty);
      expect(history.depth, depth + 1);
    });

    test('a kit chosen while a sample loads comes after it; a held knob stays held', () async {
      final gate = fake.padGate = Completer();
      final sample = rack.loadPadSample(id, 0, '/k/a.wav');
      final kit = rack.applyInstrumentPreset(id, 'Kit seco');
      final p = const ChannelParam.instrument(PadP.tone);
      final before = rack.knobValue(id, p)!;
      final drag = rack.beginKnobDrag(id, p)!..set(.9);
      gate.complete();
      await sample;
      await kit;
      expect(pad(id), const PadModel());
      expect(drag.active, isTrue);
      drag
        ..set(.7)
        ..end();
      expect(rack.knobValue(id, p), .7);
      await history.undo();
      expect(rack.knobValue(id, p), closeTo(.45, 1e-9));
      await history.undo();
      expect(rack.knobValue(id, p), before);
      expect(pad(id).first!.path, '/k/a.wav');
    });
  });
}

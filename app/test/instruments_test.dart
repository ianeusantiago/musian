import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_groups.dart';
import 'package:musian/state/channel_misc.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sampler_settings.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) {
  final c = ProviderContainer(overrides: [
    engineProvider.overrideWithValue(fake),
    audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
  ]);
  addTearDown(c.dispose);
  c.listen(channelRackProvider, (_, _) {});
  return c;
}

final _kick = instrumentOfType('kick')!;
final _tri = instrumentOfType('triosc')!;
final _pads = instrumentOfType('drumpads')!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeEngine fake;
  late ProviderContainer c;
  late ChannelRack rack;
  late History history;
  setUp(() {
    fake = FakeEngine();
    c = _container(fake);
    rack = c.read(channelRackProvider.notifier);
    history = c.read(historyProvider.notifier);
  });
  ChannelModel ch(int id) => rack.byId(rack.resolve(id))!;

  group('registry', () {
    test('stable ids, sizes, presets in range', () {
      expect([for (final s in kInstruments) s.id], ['inst.kick', 'inst.triosc', 'inst.drumpads']);
      expect([for (final s in kInstruments) s.params.length], [11, 29, 145]);
      for (final s in kInstruments) {
        expect(s.presets.length, greaterThanOrEqualTo(5));
        for (final p in s.presets.values) {
          expect(p.params.length, s.params.length);
          expect(p.params.values.every((v) => v >= 0 && v <= 1), isTrue);
        }
      }
      expect(_pads.presets.keys.where((k) => k.startsWith('Kit')).length, greaterThanOrEqualTo(3));
    });

    test('formats', () {
      expect(_kick.params[KickP.maxHz].format(_kick.defaults[0]), '400 Hz');
      expect(_kick.params[KickP.minHz].format(_kick.defaults[1]), '50 Hz');
      expect(_kick.params[KickP.volDecay].format(.5), '500 ms');
      expect(_tri.params[0].format(.6), 'Serra');
      expect(_tri.params[TriP.coarse].format(1), '+24 st');
      expect(_tri.params[TriP.phase].format(.5), '180°');
      expect(_pads.params[PadP.tune].format(.5), '0.0 st');
      expect(_pads.params[PadP.choke].format(0), '—');
    });

    test('curves and waves', () {
      final d = _kick.defaults;
      expect(kickHzAt(d, 0), closeTo(400, .1));
      expect(kickHzAt(d, 5), closeTo(50, .1));
      expect(kickLevelAt(d, 0), 1);
      expect(kickLevelAt(d, .6), lessThan(.01));
      expect(triOscWaveAt(1, .25), closeTo(1, 1e-9));
      expect(triOscWaveAt(3, 0), -1);
    });
  });

  test('add is one undo step; redo brings params back', () async {
    final id = _kick.add(rack);
    await pumpEventQueue();
    expect(ch(id).name, 'Musian Kick');
    expect(ch(id).instrument, _kick);
    expect(fake.instrumentTypes[id], 2);
    expect(history.depth, 1);
    expect(rack.setInstrumentParam(id, 0, .9), isTrue);
    await history.undo();
    expect(ch(id).instrumentParams[0], _kick.defaults[0]);
    await history.undo();
    expect(c.read(channelRackProvider), isEmpty);
    await history.redo();
    await history.redo();
    expect(ch(id).instrumentParams[0], .9);
    expect(fake.instrumentParams[ch(id).id]![0], .9);
  });

  group('gestures', () {
    late int id;
    setUp(() async {
      id = _kick.add(rack);
      await pumpEventQueue();
    });

    test('a drag is one step; undo mid-drag takes it back', () async {
      final d = rack.beginKnobDrag(id, const ChannelParam.instrument(0))!;
      d.set(.1);
      d.set(.2);
      d.end();
      expect(history.depth, 2);
      final e = rack.beginKnobDrag(id, const ChannelParam.instrument(0))!..set(.7);
      await history.undo();
      expect(e.active, isFalse);
      e.set(.8);
      e.end();
      expect(ch(id).instrumentParams[0], _kick.defaults[0]);
      expect(history.depth, 1);
    });

    test('deleting the channel mid-drag keeps the drag as its own step', () async {
      rack.beginKnobDrag(id, const ChannelParam.instrument(0))!.set(.7);
      rack.remove(ch(id).id);
      expect(history.depth, 3);
      await history.undo();
      expect(ch(id).instrumentParams[0], .7);
      await history.undo();
      expect(ch(id).instrumentParams[0], _kick.defaults[0]);
    });

    test('wheel notches join', () async {
      rack.nudgeKnob(id, const ChannelParam.instrument(0), .4);
      rack.nudgeKnob(id, const ChannelParam.instrument(0), .5, join: true);
      expect(history.depth, 2);
      await history.undo();
      expect(ch(id).instrumentParams[0], _kick.defaults[0]);
    });

    test('a preset is one step', () async {
      expect(await rack.applyInstrumentPreset(id, 'Pista'), isTrue);
      expect(ch(id).instrumentParams, _kick.presets['Pista']!.params.values);
      expect(history.depth, 2);
      await history.undo();
      expect(ch(id).instrumentParams, _kick.defaults);
    });
  });

  group('pads', () {
    late int id;
    setUp(() async {
      id = _pads.add(rack);
      await pumpEventQueue();
    });
    double source(int pad) => ch(id).instrumentParams[pad * 9 + PadP.source];

    test('choosing a sample sets source and tune in the same step', () async {
      rack.setInstrumentParam(id, 3 * 9 + PadP.tune, .7);
      expect(await rack.loadPadSample(id, 3, '/k/a.wav'), isTrue);
      expect(history.depth, 3);
      expect(source(3), closeTo(10 / 15, 1e-9));
      expect(ch(id).instrumentParams[3 * 9 + PadP.tune], .5);
      expect(padName(ch(id), 3), 'a');
      expect(fake.padLayers[(id, 3, 0)], ('/k/a.wav', 0.0, 1.0));
      await history.undo();
      expect(source(3), isNot(closeTo(10 / 15, 1e-9)));
      expect(ch(id).instrumentParams[3 * 9 + PadP.tune], .7);
      expect(ch(id).pads[3], const PadModel());
      expect(fake.padLayers, isEmpty);
      await history.redo();
      expect(fake.padLayers[(id, 3, 0)]!.$1, '/k/a.wav');
      expect(source(3), closeTo(10 / 15, 1e-9));
    });

    double at(int pad, int p) => ch(id).instrumentParams[pad * 9 + p];

    test('the first sample plays whole; on a pad with samples decay and tune stay', () async {
      expect(at(8, PadP.decay), closeTo(.3, 1e-6)); // a short piece
      await rack.loadPadSample(id, 8, '/k/a.wav');
      expect(at(8, PadP.decay), .5);
      rack.setInstrumentParam(id, 8 * 9 + PadP.decay, .4);
      rack.setInstrumentParam(id, 8 * 9 + PadP.tune, .6);
      await rack.loadPadSample(id, 8, '/k/b.wav', layer: 1);
      await rack.loadPadSample(id, 8, '/k/c.wav');
      expect((at(8, PadP.decay), at(8, PadP.tune)), (.4, .6));
      for (var i = 0; i < 5; i++) {
        await history.undo();
      }
      expect(at(8, PadP.decay), closeTo(.3, 1e-6));
    });

    test('a landing sample leaves a held knob alone, on its own param too', () async {
      for (final p in [PadP.volume, PadP.tune]) {
        final before = at(1, p), d = history.depth;
        fake.padGate = Completer();
        final f = rack.loadPadSample(id, 1, '/k/a.wav');
        final drag = rack.beginKnobDrag(id, ChannelParam.instrument(9 + p))!..set(.3);
        fake.padGate!.complete();
        await f;
        expect(drag.active, isTrue);
        drag
          ..set(.1)
          ..end();
        expect(at(1, p), .1);
        expect(history.depth, d + 2);
        await history.undo();
        expect(at(1, p), p == PadP.tune ? .5 : before);
        await history.undo();
        expect(at(1, p), before);
        expect(ch(id).pads[1], const PadModel());
      }
    });

    test('a sample dropped while an undo loads that pad comes after it', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      rack.clearPadLayer(id, 0, 0);
      fake.padGate = Completer();
      final undo = history.undo(); // decodes a.wav again
      final f = rack.loadPadSample(id, 0, '/k/b.wav');
      fake.padGate!.complete();
      await undo;
      expect(await f, isTrue);
      expect(ch(id).pads[0].first!.path, '/k/b.wav');
      expect(fake.padLayers[(id, 0, 0)]!.$1, '/k/b.wav');
      await history.undo();
      expect(ch(id).pads[0].first!.path, '/k/a.wav');
    });

    test('an undo that starts while a sample loads does not swallow it', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      rack.clearPadLayer(id, 0, 0);
      fake.padGate = Completer();
      final f = rack.loadPadSample(id, 0, '/k/b.wav');
      final undo = history.undo();
      fake.padGate!.complete();
      await undo;
      expect(await f, isTrue);
      expect(ch(id).pads[0].first!.path, '/k/b.wav');
      expect(fake.padLayers[(id, 0, 0)]!.$1, '/k/b.wav');
      await history.undo();
      expect(ch(id).pads[0].first!.path, '/k/a.wav');
      expect(fake.padLayers[(id, 0, 0)]!.$1, '/k/a.wav');
    });

    test('an insert changed during an import is what its undo gives back', () async {
      fake.padGate = Completer();
      final f = rack.importInstrumentState(id, {
        'params': _pads.defaults,
        'pads': [
          {'pad': 0, 'layers': [
            {'layer': 0, 'sample': '/k/a.wav', 'hi': .5},
            {'layer': 1, 'sample': '/k/b.wav', 'lo': .5},
          ]},
        ],
      });
      final gate = fake.padGate!;
      fake.padGate = Completer();
      gate.complete();
      await pumpEventQueue();
      expect(ch(id).pads[0].layers[0], isNotNull); // between the two samples
      rack.setPadInsert(id, 0, 6);
      fake.padGate!.complete();
      await f;
      await history.undo();
      expect(ch(id).pads[0], const PadModel(insert: 6));
    });

    test('the narrowest range the bar gives is accepted', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      expect(rack.setPadLayerRange(id, 0, 0, 63 / 127, 64 / 127), isTrue);
      expect(rack.setPadLayerRange(id, 0, 0, 0, 126 / 127), isTrue);
      expect(rack.setPadLayerRange(id, 0, 0, 126 / 127, 1), isTrue);
    });

    test('pending while loading; a late result for a deleted channel is dropped', () async {
      fake.padGate = Completer();
      final f = rack.loadPadSample(id, 0, '/k/a.wav');
      expect(c.read(padLoadingProvider), [(id, 0)]);
      rack.remove(id);
      fake.padGate!.complete();
      expect(await f, isFalse);
      expect(c.read(padLoadingProvider), isEmpty);
      expect(history.depth, 2);
    });

    test('a knob turned while a sample loads stays', () async {
      fake.padGate = Completer();
      final f = rack.loadPadSample(id, 0, '/k/a.wav');
      rack.setInstrumentParam(id, PadP.volume, .3);
      rack.setPadInsert(id, 0, 4);
      fake.padGate!.complete();
      await f;
      expect(ch(id).instrumentParams[PadP.volume], .3);
      expect(ch(id).pads[0].insert, 4);
      await history.undo();
      expect(ch(id).instrumentParams[PadP.volume], .3);
      expect(ch(id).pads[0], const PadModel(insert: 4));
    });

    test('a bad file changes nothing', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      final before = ch(id);
      fake.failNames.add('bad.wav');
      await expectLater(rack.loadPadSample(id, 0, '/k/bad.wav'), throwsA(isA<MusianLoadException>()));
      expect(ch(id).pads, before.pads);
      expect(history.depth, 2);
      expect(c.read(padLoadingProvider), isEmpty);
    });

    test('a kit empties samples, keeps inserts, and undo loads them again', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      rack.setPadInsert(id, 0, 2);
      await rack.applyInstrumentPreset(id, 'Kit seco');
      expect(ch(id).pads[0], const PadModel(insert: 2));
      expect(fake.padLayers, isEmpty);
      await history.undo();
      expect(ch(id).pads[0].first!.path, '/k/a.wav');
      expect(fake.padLayers[(id, 0, 0)]!.$1, '/k/a.wav');
    });

    test('layers: split by velocity, range, clear', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      await rack.loadPadSample(id, 0, '/k/b.wav', layer: 1);
      rack.splitPadLayers(id, 0);
      expect(fake.padLayers[(id, 0, 0)], ('/k/a.wav', 0.0, .5));
      expect(fake.padLayers[(id, 0, 1)], ('/k/b.wav', .5, 1.0));
      expect(rack.setPadLayerRange(id, 0, 1, .7, 1), isTrue);
      expect(rack.setPadLayerRange(id, 0, 1, .7, .7), isFalse);
      rack.clearPadLayer(id, 0, 1);
      expect(fake.padLayers.length, 1);
      await history.undo();
      expect(fake.padLayers[(id, 0, 1)], ('/k/b.wav', .7, 1.0));
    });

    test('export and import give back params and samples; the inserts stay', () async {
      await rack.loadPadSample(id, 5, '/k/a.wav');
      rack.setPadInsert(id, 5, 7);
      rack.setInstrumentParam(id, 144, .3);
      final json = jsonDecode(jsonEncode(exportInstrument(ch(id)))) as Map;
      final other = _pads.add(rack);
      await pumpEventQueue();
      rack.setPadInsert(other, 5, 9);
      final d = history.depth;
      expect(await rack.importInstrumentState(other, json), isTrue);
      expect(history.depth, d + 1);
      expect(ch(other).instrumentParams, ch(id).instrumentParams);
      expect([for (final p in ch(other).pads) p.layers], [for (final p in ch(id).pads) p.layers]);
      expect(fake.padLayers[(other, 5, 0)]!.$1, '/k/a.wav');
      expect((ch(other).pads[5].insert, fake.padInserts[(other, 5)]), (9, 9));
    });

    test('import with a bad sample puts everything back', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      final before = ch(id);
      fake.failNames.add('bad.wav');
      final json = {
        'params': _pads.defaults,
        'pads': [
          {'pad': 0, 'layers': [{'layer': 0, 'sample': '/k/b.wav'}]},
          {'pad': 1, 'layers': [{'layer': 0, 'sample': '/k/bad.wav'}]},
        ],
      };
      await expectLater(rack.importInstrumentState(id, json), throwsA(isA<MusianLoadException>()));
      expect(ch(id).pads, before.pads);
      expect(ch(id).instrumentParams, before.instrumentParams);
      expect(fake.padLayers[(id, 0, 0)]!.$1, '/k/a.wav');
      expect(history.depth, 2);
    });

    test('pad names by note', () {
      expect(padNamesOf(ch(id))[72], 'Bumbo');
      expect(padNamesOf(ch(id)).length, 16);
    });

    test('clone, delete and undo keep pads', () async {
      await rack.loadPadSample(id, 0, '/k/a.wav');
      final copy = await rack.clone(id);
      expect(ch(copy!).pads, ch(id).pads);
      rack.remove(id);
      await history.undo();
      expect(ch(id).pads[0].first!.path, '/k/a.wav');
      expect(fake.padLayers[(ch(id).id, 0, 0)]!.$1, '/k/a.wav');
    });
  });

  test('sampler settings: pitch and slide on every instrument, INS on Tri Osc, Mod X/Y levels', () async {
    final k = _kick.add(rack), t = _tri.add(rack);
    await pumpEventQueue();
    expect(rack.setSamplerParam(k, SmP.pitchCents, 50), isTrue);
    expect(rack.setSamplerParam(k, SmP.reverse, 1), isFalse);
    expect(rack.setSamplerParam(k, insFilter(InsP.modX), .5), isFalse);
    expect(rack.setSamplerParam(t, insFilter(InsP.modX), .5), isTrue);
    expect(rack.setMiscParam(k, MiP.levelModX, .5), isTrue);
    rack.remove(t);
    await history.undo();
    expect(ch(t).samplerParams[insFilter(InsP.modX)], .5);
    expect(fake.insParams[(ch(t).id, 5, 0)], .5);
  });

  group('replace', () {
    test('keeps notes, steps, mixer and what still applies of the automation', () async {
      final id = rack.addSynthUndoable();
      await pumpEventQueue();
      rack.setStep(id, 3, true);
      rack.commitNotes(id, const [], const [NoteModel(id: 1, start: 0, length: 24, pitch: 60)]);
      rack.setInsert(id, 5);
      rack.setSynthParam(id, 1, .2);
      final autos = c.read(automationsProvider.notifier);
      autos.createClip(AutoTarget(kAutoChannelVolume, id), 'Volume', .5);
      autos.createClip(AutoTarget(kAutoSynthParam, id, 1), 'Nível', .5);
      final d = history.depth;
      expect(rack.replaceInstrument(id, _pads), isTrue);
      expect(history.depth, d + 1);
      expect(c.read(channelRackProvider), hasLength(1));
      final m = ch(id);
      expect(m.instrument, _pads);
      expect(m.name, 'Drum Pads');
      expect(m.steps[3], isTrue);
      expect(m.notes, hasLength(1));
      expect(m.insert, 5);
      expect(c.read(automationsProvider).single.target, AutoTarget(kAutoChannelVolume, m.id));
      await history.undo();
      expect(ch(id).isSynth, isTrue);
      expect(ch(id).synthParams[1], .2);
      expect(ch(id).steps[3], isTrue);
      expect(ch(id).notes, hasLength(1));
      expect(c.read(automationsProvider), hasLength(2));
      await history.redo();
      expect(ch(id).instrument, _pads);
      expect(ch(id).notes, hasLength(1));
      await history.undo();
      await history.undo(); // the synth level automation
      expect(c.read(automationsProvider), hasLength(1));
    });

    test('a sampler too; a layer keeps it as a child', () async {
      final id = await rack.add('/k/snare.wav');
      c.read(rackSelectionProvider.notifier).set({id});
      final layer = rack.addLayer();
      await pumpEventQueue();
      rack.replaceInstrument(id, _kick);
      expect(ch(id).instrument, _kick);
      expect(ch(id).path, '');
      expect(ch(layer).layerChildren, [ch(id).id]);
      await history.undo();
      expect(ch(id).isSampler, isTrue);
      expect(ch(id).path, '/k/snare.wav');
      expect(ch(layer).layerChildren, [ch(id).id]);
    });
  });

  test('automation of an instrument param', () async {
    final id = _tri.add(rack);
    await pumpEventQueue();
    final autos = c.read(automationsProvider.notifier);
    expect(autos.createClip(AutoTarget(kAutoInstrumentParam, id, 1), 'Volume 1', .5), isNotNull);
    expect(autos.createClip(AutoTarget(kAutoInstrumentParam, id, 29), 'x', .5), isNull);
    rack.remove(id);
    expect(c.read(automationsProvider), isEmpty);
    await history.undo();
    expect(c.read(automationsProvider).single.target, AutoTarget(kAutoInstrumentParam, ch(id).id, 1));
  });

  group('document', () {
    Future<ProjectDocument> roundTrip() async =>
        ProjectDocument.fromJson(jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map<String, Object?>);

    test('instruments round-trip with pads and samples', () async {
      final k = _kick.add(rack), p = _pads.add(rack), t = _tri.add(rack);
      rack.setInstrumentParam(k, 0, .9);
      rack.setSamplerParam(t, insFilter(InsP.modX), .4);
      rack.setSamplerParam(k, SmP.pitchCents, 20);
      await rack.loadPadSample(p, 2, '/k/a.wav', layer: 1);
      rack.setPadInsert(p, 2, 3);
      final before = c.read(channelRackProvider);
      final doc = await roundTrip();
      expect(doc.toJson()['version'], kProjectVersion);
      expect(doc.samples.values, ['/k/a.wav']);
      rack.reset();
      expect(await rack.loadFrom(doc, doc.samples), isEmpty);
      final after = c.read(channelRackProvider);
      for (var i = 0; i < 3; i++) {
        expect(after[i].instrument, before[i].instrument);
        expect(after[i].instrumentParams, before[i].instrumentParams);
        expect(after[i].samplerParams, before[i].samplerParams);
        expect(after[i].pads, before[i].pads);
      }
      expect(fake.padLayers[(after[1].id, 2, 1)]!.$1, '/k/a.wav');
      expect(fake.padInserts[(after[1].id, 2)], 3);
    });

    test('a pad sample that does not load is reported', () async {
      final p = _pads.add(rack);
      await rack.loadPadSample(p, 2, '/k/a.wav');
      final doc = await roundTrip();
      rack.reset();
      fake.failNames.add('a.wav');
      expect(await rack.loadFrom(doc, doc.samples), ['a.wav']);
    });

    test('an unknown sample key is damaged', () {
      expect(
          () => ProjectDocument.fromJson({
                'format': 'musian', 'version': 2, 'bpm': 120, 'tracks': [], 'samples': <String, Object?>{},
                'channels': [
                  {'id': 1, 'name': 'x', 'kind': 'instrument', 'instrument': 'drumpads',
                   'pads': [{'pad': 0, 'layers': [{'layer': 0, 'sample': 's9'}]}]},
                ],
              }),
          throwsFormatException);
    });

    test('an unknown instrument stays: silent, with its data, and a hint', () async {
      final k = _kick.add(rack);
      rack.setStep(k, 2, true);
      final p = _pads.add(rack);
      await rack.loadPadSample(p, 0, '/k/a.wav');
      final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map<String, Object?>;
      final chans = json['channels'] as List;
      (chans[0] as Map)['instrument'] = 'future';
      (chans[0] as Map)['params'] = [.1, .2];
      (chans[1] as Map)['instrument'] = 'future2';
      rack.reset();
      final doc = ProjectDocument.fromJson(json);
      expect(await rack.loadFrom(doc, doc.samples), isEmpty);
      final m = c.read(channelRackProvider);
      expect(m, hasLength(2));
      expect(m[0].instrumentType, 'future');
      expect(m[0].instrument, isNull);
      expect(m[0].steps[2], isTrue);
      expect(c.read(hintProvider), contains('instrumento'));
      final again = captureDocument(c).toJson()['channels'] as List;
      expect((again[0] as Map)['params'], [.1, .2]);
      expect(captureDocument(c).samples.values, ['/k/a.wav']);
      expect(jsonEncode((again[1] as Map)['pads']), jsonEncode((chans[1] as Map)['pads']));
      expect(rack.setInstrumentParam(m[0].id, 0, .5), isFalse);
      rack.replaceInstrument(m[0].id, _kick);
      expect(ch(m[0].id).steps[2], isTrue);
    });

    test('project file: pad samples inside, kept when the source is gone, missing ones silent', () async {
      final dir = Directory.systemTemp.createTempSync('musian_inst');
      addTearDown(() => dir.deleteSync(recursive: true));
      String at(String n) => '${dir.path}/$n';
      ProviderContainer env(FakeEngine f, [String? save]) {
        final x = ProviderContainer(overrides: [
          engineProvider.overrideWithValue(f),
          projectSavePickerProvider.overrideWithValue((_) async => save),
          projectCacheRootProvider.overrideWithValue(() async => Directory(at('cache'))),
          windowTitleProvider.overrideWithValue((_) {}),
        ]);
        addTearDown(x.dispose);
        x.read(projectFileProvider);
        return x;
      }

      final kick = File(at('a.wav'))..writeAsBytesSync(utf8.encode('RIFF....WAVE1234'));
      final a = env(FakeEngine(), at('song.musian'));
      final r = a.read(channelRackProvider.notifier);
      final id = _pads.add(r);
      await r.loadPadSample(id, 4, kick.path);
      expect(a.read(projectFileProvider).dirty, isTrue);
      expect(await a.read(projectFileProvider.notifier).saveAs(), isTrue);
      expect(a.read(projectFileProvider).dirty, isFalse);
      kick.deleteSync();
      // The copy inside the project is used again.
      expect(await a.read(projectFileProvider.notifier).save(), isTrue);

      final f = FakeEngine(), b = env(f, at('other.musian'));
      final ok = await b.read(projectFileProvider.notifier).open(at('song.musian'));
      expect(ok, isTrue, reason: b.read(hintProvider));
      final m = b.read(channelRackProvider).single;
      expect(File(m.pads[4].first!.path).readAsStringSync(), 'RIFF....WAVE1234');
      expect(padName(m, 4), 'a');
      expect(f.padLayers[(m.id, 4, 0)]!.$1, m.pads[4].first!.path);
      expect(await b.read(projectFileProvider.notifier).saveAs(), isTrue);
      expect((await readMusianFile(at('other.musian'), cacheRoot: Directory(at('out')))).placeholders, isEmpty);

      // Nowhere to be found: marked missing, and the channel still opens.
      final lost = env(FakeEngine(), at('lost.musian'));
      final lr = lost.read(channelRackProvider.notifier);
      await lr.loadPadSample(_pads.add(lr), 0, at('never.wav'));
      expect(await lost.read(projectFileProvider.notifier).saveAs(), isTrue);
      final again = env(FakeEngine());
      expect(await again.read(projectFileProvider.notifier).open(at('lost.musian')), isTrue);
      expect(again.read(hintProvider), contains('never.wav'));
      expect(again.read(channelRackProvider).single.pads[0].hasSamples, isTrue);
    });

    test('automations of an unknown instrument stay, with their clips', () async {
      final id = _tri.add(rack);
      final autos = c.read(automationsProvider.notifier);
      for (final t in [
        AutoTarget(kAutoInstrumentParam, id, 1),
        AutoTarget(kAutoModX, id),
        AutoTarget(kAutoLevelModX, id),
        AutoTarget(kAutoChannelVolume, id),
      ]) {
        autos.createClip(t, 'x', .5);
      }
      final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map<String, Object?>;
      ((json['channels'] as List).single as Map)['instrument'] = 'future';
      final d = _container(FakeEngine());
      final failed = await d.read(projectFileProvider.notifier).replayForTest(ProjectDocument.fromJson(json), const {});
      expect(failed, isEmpty);
      expect(d.read(automationsProvider), hasLength(4));
      final again = jsonDecode(jsonEncode(captureDocument(d).toJson())) as Map<String, Object?>;
      expect([for (final a in again['automation'] as List) ((a as Map)['target'] as Map)['kind']],
          [for (final a in json['automation'] as List) ((a as Map)['target'] as Map)['kind']]);
      int clips(Map<String, Object?> j) =>
          [for (final t in j['tracks'] as List) ...((t as Map)['clips'] as List)].length;
      expect(clips(again), 4);
      // Deleted and brought back, they are all there again.
      final r = d.read(channelRackProvider.notifier);
      r.remove(d.read(channelRackProvider).single.id);
      expect(d.read(automationsProvider), isEmpty);
      await d.read(historyProvider.notifier).undo();
      expect(d.read(automationsProvider), hasLength(4));
    });

    test('whatever an unknown instrument holds is kept as it is', () async {
      await rack.add('/k/z.wav');
      final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map<String, Object?>;
      final odd = <String, Object?>{
        'id': 9, 'name': 'Futuro', 'kind': 'instrument', 'instrument': 'future',
        'params': {'cutoff': .5}, 'misc': 'x', 'sampler': [1],
        'pads': [{'pad': 20, 'layers': [{'layer': 6, 'sample': 's1'}]}],
        'wavetable': {'file': 's7', 'rows': [1, null, 'a']},
      };
      json['samples'] = {'s1': '/k/one.wav', 's7': '/k/seven.wav', 's3': '/k/z.wav', 's9': '/k/unused.wav'};
      final chans = json['channels'] as List;
      (chans[0] as Map)['sample'] = 's3';
      chans.add(odd);
      rack.reset();
      final doc = ProjectDocument.fromJson(json);
      expect(await rack.loadFrom(doc, doc.samples), isEmpty);
      final id = c.read(channelRackProvider).last.id;
      rack.remove(id);
      await history.undo();
      final again = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map<String, Object?>;
      final kept = (again['channels'] as List).last as Map;
      for (final k in ['instrument', 'params', 'misc', 'sampler', 'pads', 'wavetable']) {
        expect(kept[k], odd[k], reason: k);
      }
      final samples = again['samples'] as Map;
      expect((samples['s1'], samples['s7']), ('/k/one.wav', '/k/seven.wav'));
      expect(samples[((again['channels'] as List).first as Map)['sample']], '/k/z.wav');
      expect(samples, hasLength(3));
    });

    test('a channel of an older file has no new keys', () async {
      await rack.add('/k/a.wav');
      rack.addSynth();
      for (final x in captureDocument(c).toJson()['channels'] as List) {
        expect((x as Map).keys, isNot(anyOf(contains('instrument'), contains('params'), contains('pads'))));
      }
    });
  });
}

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/autosave.dart' show appDataRootProvider;
import 'package:musian/state/browser.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instrument_presets.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/plugin_catalog.dart';
import 'package:musian/state/preset_store.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/synth.dart';

import 'fake_engine.dart';

void main() {
  late Directory docs;
  late FakeEngine fake;
  late ProviderContainer c;
  setUp(() {
    docs = Directory.systemTemp.createTempSync('musian_inst');
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      documentsRootProvider.overrideWithValue(() async => docs),
      appDataRootProvider.overrideWithValue(() async => docs),
    ]);
  });
  tearDown(() {
    c.dispose();
    docs.deleteSync(recursive: true);
  });

  ChannelRack rack() => c.read(channelRackProvider.notifier);
  List<ChannelModel> channels() => c.read(channelRackProvider);
  History history() => c.read(historyProvider.notifier);

  /// Saves the preset of channel [id] and gives its file.
  Future<String> saved(int id, String name) async {
    final m = rack().byId(id)!, type = instrumentPresetType(m)!;
    final store = c.read(presetStoreProvider);
    await store.save(PresetKind.instrument, type, name, instrumentPresetData(m));
    return (await store.list(PresetKind.instrument, type)).singleWhere((x) => x.name == name).path;
  }

  Future<String> load(String path, {int? channel}) => c.read(presetLoaderProvider)(path, channel: channel);

  /// The file of a kick preset with drive [v]; the rack and history are empty again.
  Future<String> kick([double v = .9]) async {
    final id = instrumentOfType(kKickType)!.add(rack());
    rack().setInstrumentParam(id, KickP.drive, v);
    final path = await saved(id, 'Forte');
    rack().reset();
    history().reset();
    return path;
  }

  test('the catalogue has the instruments, each one undo step', () async {
    final all = c.read(pluginCatalogProvider).where((e) => !e.isEffect).toList();
    expect([for (final e in all) e.id],
        ['inst.sampler', 'inst.synth', 'inst.layer', 'inst.kick', 'inst.triosc', 'inst.drumpads']);
    expect({for (final e in all) e.category}, {kInstrumentCategory});
    for (final (i, e) in all.skip(3).indexed) {
      await c.read(pluginActionsProvider).add(e);
      expect(history().depth, i + 1);
      expect(channels().last.instrument!.id, e.id);
    }
  });

  test('the folders have the names of the instruments', () async {
    final path = await kick();
    expect(path, endsWith(['Presets', 'Instrumentos', 'Musian Kick', 'Forte.musianpreset'].join(Platform.pathSeparator)));
    final synth = rack().addSynth();
    expect(await saved(synth, 'A'), contains('Musian Synth'));
  });

  test('without a channel: a new one as one step', () async {
    final path = await kick();
    expect(await load(path), 'Preset: Forte');
    expect((channels().single.instrumentType, channels().single.instrumentParams[KickP.drive]), (kKickType, .9));
    expect(history().depth, 1);
    await history().undo();
    expect(channels(), isEmpty);
    await history().redo();
    expect(channels().single.instrumentParams[KickP.drive], .9);
  });

  test('on the same instrument it sets the values, on another it replaces the instrument and keeps the notes', () async {
    final path = await kick();
    final same = instrumentOfType(kKickType)!.add(rack());
    await load(path, channel: same);
    expect(channels().single.instrumentParams[KickP.drive], .9);
    expect(history().depth, 2);

    final synth = rack().addSynthUndoable();
    rack().applyNotes(synth, [const NoteModel(id: 1, start: 0, length: 24, pitch: 60)]);
    final before = history().depth;
    expect(await load(path, channel: synth), 'Preset: Forte');
    expect((channels()[1].instrumentType, channels()[1].instrumentParams[KickP.drive]), (kKickType, .9));
    expect(channels()[1].notes, hasLength(1));
    expect(history().depth, before + 1);
    await history().undo();
    expect((channels()[1].isSynth, channels()[1].notes.length), (true, 1));
    await history().redo();
    expect((channels()[1].instrumentType, channels()[1].instrumentParams[KickP.drive]), (kKickType, .9));
  });

  test('a synth preset: same, other instrument and new channel', () async {
    final id = rack().addSynth();
    final want = kSynthPresets.values.elementAt(2);
    rack().loadSynthPreset(id, kSynthPresets.keys.elementAt(2));
    final path = await saved(id, 'Meu');
    rack().loadSynthPreset(id, 'Init');
    final d = history().depth;
    await load(path, channel: id);
    expect(channels().single.synthParams, want);
    expect(history().depth, d + 1);
    final k = instrumentOfType(kKickType)!.add(rack());
    await load(path, channel: k);
    expect(channels()[1].isSynth, isTrue);
    expect(channels()[1].synthParams, want);
    expect(history().depth, d + 3);
    await load(path);
    expect(channels()[2].synthParams, want);
    expect(history().depth, d + 4);
    await history().undo();
    await history().undo();
    expect(channels()[1].instrumentType, kKickType);
  });

  test('pads with samples: decoded before the step, again on redo', () async {
    final pads = instrumentOfType(kDrumPadsType)!.add(rack());
    await rack().loadPadSample(pads, 3, '/k/clap.wav');
    rack().setPadInsert(pads, 3, 64);
    final path = await saved(pads, 'Kit');
    rack().reset();
    history().reset();
    final synth = rack().addSynth();
    expect(await load(path, channel: synth), 'Preset: Kit');
    expect((channels().single.pads[3].first!.path, channels().single.pads[3].insert), ('/k/clap.wav', 64));
    expect(history().depth, 1);
    await history().undo();
    expect(channels().single.isSynth, isTrue);
    fake.padLayers.clear();
    await history().redo();
    await history().settled();
    expect(channels().single.pads[3].first!.path, '/k/clap.wav');
    expect(fake.padLayers.keys.single, (channels().single.id, 3, 0));
    await load(path);
    expect((channels().length, history().depth), (2, 2));
  });

  test('a missing sample changes nothing and says so', () async {
    final pads = instrumentOfType(kDrumPadsType)!.add(rack());
    await rack().loadPadSample(pads, 3, '/k/clap.wav');
    final path = await saved(pads, 'Kit');
    final synth = rack().addSynth();
    fake.failures['/k/clap.wav'] = -1;
    final made = fake.channels.length, d = history().depth;
    for (final at in [null, synth]) {
      expect(await load(path, channel: at), 'Um sample deste preset não foi encontrado ou não abre');
      expect((channels().length, fake.channels.length, history().depth), (2, made, d));
    }
    expect(channels()[1].isSynth, isTrue);
  });

  test('a project replaced while samples load does not get the preset', () async {
    final pads = instrumentOfType(kDrumPadsType)!.add(rack());
    await rack().loadPadSample(pads, 3, '/k/clap.wav');
    final path = await saved(pads, 'Kit');
    final gate = fake.padGate = Completer<void>();
    final done = load(path);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    history().reset();
    rack().reset();
    c.read(projectProvider.notifier).reset();
    gate.complete();
    expect(await done, 'Não foi possível abrir este preset');
    expect(channels(), isEmpty);
    expect(fake.channels, isEmpty);
    expect(history().depth, 0);
  });

  test('layers, unknown instruments and damaged files', () async {
    final path = await kick();
    final layer = rack().addLayer();
    final d = history().depth;
    expect(await load(path, channel: layer), 'Não foi possível abrir este preset');
    final store = c.read(presetStoreProvider);
    await store.save(PresetKind.instrument, 'harpa', 'X', {});
    await store.save(PresetKind.instrument, kDrumPadsType, 'Ruim', {'pads': 3});
    expect(await load((await store.list(PresetKind.instrument, 'harpa')).single.path),
        'Este preset é de um instrumento que este Musian não tem');
    expect(await load((await store.list(PresetKind.instrument, kDrumPadsType)).single.path),
        'Não foi possível abrir este preset');
    expect((channels().length, history().depth), (1, d));
  });
}

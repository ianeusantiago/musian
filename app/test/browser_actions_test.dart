import 'dart:io';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/history_labels.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/plugin_catalog.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  setUp(() {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => '/picked.wav'),
    ]);
    addTearDown(c.dispose);
    c.listen(historyProvider, (_, _) {});
  });
  History history() => c.read(historyProvider.notifier);
  ProjectState project() => c.read(projectProvider.notifier);
  ChannelRack rack() => c.read(channelRackProvider.notifier);
  List<ClipModel> clips() => project().allClips;

  test('a dropped file is a clip at that place, one undo step', () async {
    final id = await project().addFileAt('/k/kick.wav', lane: 2, frame: 24000);
    expect(id, greaterThan(0));
    expect(c.read(projectProvider).tracks, hasLength(3));
    final t = c.read(projectProvider).tracks[2];
    expect(t.name, 'kick');
    expect(t.clips.single.info.startFrame, 24000);
    expect(t.clips.single.path, '/k/kick.wav');
    expect(history().depth, 1);
    await history().undo();
    expect(clips(), isEmpty);
    expect(c.read(projectProvider).tracks[2].name, 'Track 3');
    await history().redo();
    expect(clips().single.info.startFrame, 24000);
    expect(c.read(projectProvider).tracks[2].name, 'kick');
  });

  test('an existing track keeps its name', () async {
    project().ensureTrack(0);
    await project().addFileAt('/k/kick.wav', lane: 0, frame: 0);
    expect(c.read(projectProvider).tracks.single.name, 'Track 1');
  });

  test('a file that does not load leaves no track, clip or step', () async {
    fake.failures['/bad.wav'] = -3;
    await expectLater(project().addFileAt('/bad.wav', lane: 1, frame: 0), throwsException);
    expect(clips(), isEmpty);
    expect(history().depth, 0);
    expect(c.read(projectProvider).importing, isFalse);
  });

  test('a locked track refuses, also when locked while it loads', () async {
    final track = project().ensureTrack(0);
    void lock(bool on) => project().applyTrackProps(
        track, (colorIndex: 0, locked: on, group: 0, collapsed: false));
    lock(true);
    expect(await project().addFileAt('/a.wav', lane: 0, frame: 0), -1);
    expect(c.read(hintProvider), contains('travada'));
    lock(false);
    final gate = fake.loadGate = Completer<void>();
    final add = project().addFileAt('/a.wav', lane: 0, frame: 0);
    lock(true);
    gate.complete();
    expect(await add, -1);
    expect(clips(), isEmpty);
    expect(fake.clips, isEmpty);
    expect(history().depth, 0);
  });

  test('a project replaced while the file loads does not get it', () async {
    final gate = fake.loadGate = Completer<void>();
    final clip = project().addFileAt('/a.wav', lane: 0, frame: 0);
    final channel = rack().addUndoable('/b.wav');
    history().reset();
    rack().reset();
    project().reset();
    gate.complete();
    expect(await clip, -1);
    expect(await channel, -1);
    expect(clips(), isEmpty);
    expect(c.read(channelRackProvider), isEmpty);
    expect(history().depth, 0);
  });

  test('adding to the rack and replacing a sample are one step each', () async {
    final id = await rack().addUndoable('/a.wav');
    expect(await rack().replaceSample(id, '/b.wav'), isTrue);
    expect(c.read(channelRackProvider).single.path, '/b.wav');
    expect(history().depth, 2);
    await history().undo();
    expect(c.read(channelRackProvider).single.path, '/a.wav');
    await history().undo();
    expect(c.read(channelRackProvider), isEmpty);
    final synth = rack().addSynth();
    expect(await rack().replaceSample(synth, '/b.wav'), isFalse);
  });

  group('history list', () {
    test('goes back and forth to any point', () async {
      final id = rack().addSynth();
      for (final v in [.1, .2, .3, .4]) {
        rack().setVolume(id, v);
      }
      double vol() => c.read(channelRackProvider).single.volume;
      expect(history().labels, List.filled(4, 'Channel volume'));
      await history().goTo(1);
      expect(history().depth, 1);
      expect(vol(), closeTo(.1, 1e-6));
      expect(history().labels, hasLength(4)); // what can be redone too
      await history().goTo(4);
      expect(vol(), closeTo(.4, 1e-6));
      await history().goTo(99);
      expect(history().depth, 4);
      await history().goTo(0);
      expect(history().depth, 0);
      expect(historyLabel('Channel volume'), 'Volume do canal');
      expect(historyLabel('Something new'), 'Something new');
      // Every label of the Mixer's commands.
      final src = File('lib/state/mixer.dart').readAsStringSync();
      final used = {for (final m in RegExp(r"(?:_run(?:<[^(]*>)?|_ValueCommand<[^(]*>)\(\s*'([^']+)'").allMatches(src)) m[1]!};
      expect(used.length, greaterThan(20));
      expect([for (final l in used) if (historyLabel(l) == l) l], isEmpty);
    });

    test('waits for an undo that loads audio, and stops when the project goes', () async {
      await project().addFileAt('/a.wav', lane: 0, frame: 0);
      history().run(DeleteClipsCommand([clips().single.info.id]));
      await rack().addUndoable('/b.wav');
      expect(history().depth, 3);
      final gate = fake.loadGate = Completer<void>();
      final jump = history().goTo(0);
      await Future<void>.delayed(Duration.zero);
      expect(history().busy, isTrue);
      expect(history().depth, 1);
      gate.complete();
      await jump;
      expect(history().depth, 0);
      expect(clips(), isEmpty);
      expect(c.read(channelRackProvider), isEmpty);

      fake.loadGate = null;
      await history().goTo(3);
      expect(history().depth, 3);
      final again = fake.loadGate = Completer<void>();
      final cut = history().goTo(0);
      await Future<void>.delayed(Duration.zero);
      history().reset();
      project().reset();
      rack().reset();
      rack().addSynthUndoable();
      again.complete();
      await cut;
      expect(history().depth, 1); // the new project's step stays
    });

    test('a newer jump takes over', () async {
      await project().addFileAt('/a.wav', lane: 0, frame: 0);
      history().run(DeleteClipsCommand([clips().single.info.id]));
      final gate = fake.loadGate = Completer<void>();
      final a = history().goTo(0);
      final b = history().goTo(2);
      gate.complete();
      await Future.wait([a, b]);
      expect(history().depth, 2);
    });

    test('a jump stops where audio could not come back', () async {
      await project().addFileAt('/a.wav', lane: 0, frame: 0);
      final id = clips().single.info.id;
      history().run(DeleteClipsCommand([id]));
      fake.loadClipThrowAt = 1;
      await history().goTo(0);
      expect(history().depth, 1);
      expect(c.read(hintProvider), kUndoIncompleteHint);
    });
  });

  group('plugins', () {
    test('the catalogue: unique ids, every effect in a category', () {
      final all = c.read(pluginCatalogProvider);
      expect({for (final e in all) e.id}, hasLength(all.length));
      expect(all.where((e) => e.isEffect), hasLength(16));
      expect(all.where((e) => !e.isEffect).map((e) => e.name), containsAll(['Sampler', 'Musian Synth', 'Layer']));
      expect(all.every((e) => e.category.isNotEmpty), isTrue);
      expect(all.firstWhere((e) => e.fxType == 3).id, 'fx.3');
    });

    test('add: instruments go to the rack, effects to the first free slot', () async {
      final add = c.read(pluginActionsProvider);
      final all = c.read(pluginCatalogProvider);
      PluginEntry named(String n) => all.firstWhere((e) => e.name == n);
      await add.add(named('Musian Synth'));
      await add.add(named('Sampler'));
      expect(c.read(channelRackProvider).map((x) => x.name), ['Musian Synth', 'picked']);
      expect(history().depth, 2);

      c.read(selectedInsertProvider.notifier).select(4);
      c.read(mixerProvider.notifier).setFx(4, 0, 1);
      await add.add(named('Reverb'));
      expect(c.read(mixerProvider)[4].slots[1].type, 3);
      add.insertEffect(named('Delay'), insert: 4, slot: 1);
      expect(c.read(mixerProvider)[4].slots[1].type, 2);
      expect(history().depth, 5);
      while (c.read(mixerProvider)[4].slots.any((s) => s.isEmpty)) {
        await add.add(named('Delay'));
      }
      final depth = history().depth;
      await add.add(named('Reverb'));
      expect(history().depth, depth);
      expect(c.read(hintProvider), contains('Sem slot livre'));
    });

    test('other branches can add entries', () async {
      var added = 0;
      final x = ProviderContainer(overrides: [
        engineProvider.overrideWithValue(fake),
        extraPluginsProvider.overrideWithValue([
          PluginEntry.instrument('inst.keys', 'Teclas', category: 'Teclados', add: (_) => added++),
        ]),
      ]);
      addTearDown(x.dispose);
      final e = x.read(pluginCatalogProvider).singleWhere((e) => e.id == 'inst.keys');
      await x.read(pluginActionsProvider).add(e);
      expect(added, 1);
    });
  });
}

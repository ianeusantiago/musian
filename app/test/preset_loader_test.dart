import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/autosave.dart' show appDataRootProvider;
import 'package:musian/state/browser.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/preset_store.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/windows/window_manager.dart';
import 'package:path/path.dart' as p;

import 'fake_engine.dart';

void main() {
  late Directory docs;
  late ProviderContainer c;
  setUp(() {
    docs = Directory.systemTemp.createTempSync('musian_loader');
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(FakeEngine()),
      documentsRootProvider.overrideWithValue(() async => docs),
      appDataRootProvider.overrideWithValue(() async => docs),
    ]);
  });
  tearDown(() {
    c.dispose();
    docs.deleteSync(recursive: true);
  });

  PresetStore store() => c.read(presetStoreProvider);
  Mixer mx() => c.read(mixerProvider.notifier);
  FxSlot slot(int i, int k) => c.read(mixerProvider)[i].slots[k];
  int depth() => c.read(historyProvider.notifier).depth;
  Future<void> undo() => c.read(historyProvider.notifier).undo();
  Future<String> load(String path, {int? insert, int? slot, int? channel}) =>
      c.read(presetLoaderProvider)(path, insert: insert, slot: slot, channel: channel);

  /// A reverb preset file.
  Future<String> reverb() async {
    await store().save(PresetKind.effect, 'fx3', 'Sala', {'params': [.1, .2, .3, .4], 'mix': .5});
    return (await store().list(PresetKind.effect, 'fx3')).single.path;
  }

  test('the store and the Browser use the same folder', () async {
    final path = await reverb();
    final root = c.read(musianFoldersProvider)!.presets;
    expect(p.isWithin(root, path), isTrue);
    expect(root, p.join(docs.path, 'Musian', 'Presets'));
  });

  test('without the folders of the app nothing throws', () async {
    final x = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(FakeEngine()),
      documentsRootProvider.overrideWithValue(() async => throw const FileSystemException('none')),
      appDataRootProvider.overrideWithValue(() async => docs),
    ]);
    addTearDown(x.dispose);
    final s = x.read(presetStoreProvider);
    expect(await s.list(PresetKind.effect, 'fx3'), isEmpty);
    expect(await s.save(PresetKind.effect, 'fx3', 'A', {}), PresetSave.failed);
  });

  test('an effect preset replaces effect and values as one step', () async {
    final path = await reverb();
    mx().setFx(5, 2, 2);
    final before = slot(5, 2), d = depth();
    expect(await load(path, insert: 5, slot: 2), 'Sala: Insert 5, slot 3');
    expect((slot(5, 2).type, slot(5, 2).state), (3, const FxState([.1, .2, .3, .4], .5)));
    expect(depth(), d + 1);
    await undo();
    expect(slot(5, 2), before);
  });

  test('on the same effect: name, window and automation stay', () async {
    final path = await reverb();
    mx().setFx(5, 2, 3);
    mx().renameFx(5, 2, 'Meu');
    c.read(windowManagerProvider.notifier).openEffect(5, 2);
    c.read(automationsProvider.notifier).createClip(const AutoTarget(kAutoFxParam, 5, 2, 0), 'A', .5);
    await load(path, insert: 5, slot: 2);
    expect((slot(5, 2).name, slot(5, 2).mix), ('Meu', .5));
    expect(c.read(windowManagerProvider.notifier).effectTarget, (5, 2));
    expect(c.read(automationsProvider), hasLength(1));
    final d = depth();
    expect(await load(path, insert: 5, slot: 2), contains('Sala')); // already so: fine, no step
    expect(depth(), d);
  });

  test('a slot being dragged when a preset lands is let go and moves nothing', () async {
    final path = await reverb();
    mx().setFx(5, 0, 1);
    mx().setFx(5, 1, 2);
    var ended = 0;
    final drag = mx().beginSlotDrag(5, 0, () => ended++);
    await load(path, insert: 5, slot: 0);
    expect((drag.active, ended), (false, 1));
    drag.drop(3);
    expect([for (var k = 0; k < 4; k++) slot(5, k).type], [3, 2, 0, 0]);
  });

  test('without a slot: the first free one, of the selected insert or of the one given', () async {
    final path = await reverb();
    c.read(selectedInsertProvider.notifier).select(4);
    mx().setFx(4, 0, 1);
    expect(await load(path), 'Sala: Insert 4, slot 2');
    expect(slot(4, 1).type, 3);
    expect(await load(path, insert: 7), 'Sala: Insert 7, slot 1');
    for (var k = 0; k < kFxSlots; k++) {
      mx().setFx(4, k, 1);
    }
    final d = depth();
    expect(await load(path), 'Sem slot livre em Insert 4');
    expect(depth(), d);
  });

  test('a track preset goes to an insert as one step', () async {
    mx().setFx(2, 1, 3);
    await store().save(PresetKind.mixer, kInsertPresetType, 'Voz', {
      ...insertPresetData(c.read(mixerProvider)[2]),
      'params': [.5, -.25, 0],
    });
    final path = (await store().list(PresetKind.mixer, kInsertPresetType)).single.path;
    final before = c.read(mixerProvider)[9], d = depth();
    expect(await load(path, insert: 9), 'Voz: Insert 9');
    expect((c.read(mixerProvider)[9].volume, c.read(mixerProvider)[9].pan, slot(9, 1).type), (.5, -.25, 3));
    expect(depth(), d + 1);
    await undo();
    expect(c.read(mixerProvider)[9].volume, before.volume);
    expect(slot(9, 1).isEmpty, isTrue);
    c.read(selectedInsertProvider.notifier).select(3);
    expect(await load(path), 'Voz: Insert 3');
  });

  test('what cannot be loaded says so and changes nothing', () async {
    await store().save(PresetKind.effect, 'fx999', 'Futuro', {});
    await store().save(PresetKind.instrument, 'kick', 'Bumbo', {});
    final bad = File(p.join(docs.path, 'x.musianpreset'))..writeAsStringSync('{');
    final future = (await store().list(PresetKind.effect, 'fx999')).single.path;
    final kick = (await store().list(PresetKind.instrument, 'kick')).single.path;
    expect(await load(bad.path), 'Não foi possível abrir este preset');
    expect(await load(p.join(docs.path, 'gone.musianpreset')), 'Não foi possível abrir este preset');
    expect(await load(future), 'Este preset é de um efeito que este Musian não tem');
    expect(await load(kick), 'Este preset ainda não pode ser aberto');
    expect(depth(), 0);
  });

  test('an instrument preset goes to the loader of instruments', () async {
    final got = <Object?>[];
    final x = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(FakeEngine()),
      documentsRootProvider.overrideWithValue(() async => docs),
      appDataRootProvider.overrideWithValue(() async => docs),
      instrumentPresetLoaderProvider.overrideWithValue((preset, channel) async {
        got.add((preset.type, channel));
        return true;
      }),
    ]);
    addTearDown(x.dispose);
    final s = x.read(presetStoreProvider);
    await s.save(PresetKind.instrument, 'kick', 'Bumbo', {});
    final path = (await s.list(PresetKind.instrument, 'kick')).single.path;
    expect(await x.read(presetLoaderProvider)(path, channel: 8), 'Preset: Bumbo');
    expect(got, [('kick', 8)]);
  });

  test('saving, renaming and deleting refresh the Browser', () async {
    c.listen(browserProvider, (_, _) {});
    await reverb();
    final dir = p.dirname(await reverb());
    await c.read(browserProvider.notifier).readPath(dir);
    List<String> shown() => [for (final e in c.read(browserProvider).folders[dir]!.entries) p.basename(e.path)];
    Future<void> until(List<String> want) async {
      for (var i = 0; i < 300 && shown().join() != want.join(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(shown(), want);
    }

    expect(shown(), ['Sala.musianpreset']);
    await store().save(PresetKind.effect, 'fx3', 'Alta', {});
    await until(['Alta.musianpreset', 'Sala.musianpreset']);
    final to = await store().rename(p.join(dir, 'Alta.musianpreset'), 'Zebra');
    await until(['Sala.musianpreset', 'Zebra.musianpreset']);
    await store().delete(to!);
    await until(['Sala.musianpreset']);
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/preset_store.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory docs;
  late PresetStore store;
  setUp(() {
    docs = Directory.systemTemp.createTempSync('musian_presets');
    store = PresetStore(() async => p.join(docs.path, 'Musian', 'Presets'));
  });
  tearDown(() => docs.deleteSync(recursive: true));

  String at(String rest) => p.joinAll([docs.path, 'Musian', 'Presets', ...rest.split('/')]);

  test('an effect preset is a file in <Efeitos>/<type name> with the agreed JSON', () async {
    expect(await store.save(PresetKind.effect, 'fx3', 'Sala', {'params': [0.1, 0.2, 0.3, 0.4], 'mix': 0.5}),
        PresetSave.saved);
    final f = File(at('Efeitos/Reverb/Sala.musianpreset'));
    expect(jsonDecode(f.readAsStringSync()),
        {'format': 1, 'kind': 'effect', 'type': 'fx3', 'params': [0.1, 0.2, 0.3, 0.4], 'mix': 0.5});
    final x = (await store.list(PresetKind.effect, 'fx3')).single;
    expect([x.name, x.path, x.params], ['Sala', f.path, [0.1, 0.2, 0.3, 0.4]]);
    expect(fxStateOf(x, 3), const FxState([0.1, 0.2, 0.3, 0.4], 0.5));
    expect(fxStateOf(x, 2), isNull);
    expect(Directory(p.dirname(f.path)).listSync(), hasLength(1)); // no temporary file left
  });

  test('instruments and tracks have their own folders; an unknown type uses its id', () async {
    await store.save(PresetKind.instrument, 'kick', 'A', {'params': []});
    await store.save(PresetKind.instrument, 'harpa', 'C', {'params': []});
    await store.save(PresetKind.mixer, kInsertPresetType, 'B', {});
    expect(File(at('Instrumentos/Musian Kick/A.musianpreset')).existsSync(), isTrue);
    expect(File(at('Instrumentos/harpa/C.musianpreset')).existsSync(), isTrue);
    expect(File(at('Mixer/Insert/B.musianpreset')).existsSync(), isTrue);
  });

  group('samples', () {
    String wav(String name, String content) => (File(p.join(docs.path, name))..writeAsStringSync(content)).path;
    Map<String, Object?> kit(List<String> samples) => {
          'params': const [0.5],
          'pads': [
            for (final (i, s) in samples.indexed)
              {'pad': i, 'layers': [{'layer': 0, 'sample': s, 'lo': 0, 'hi': 1}]},
          ],
        };
    Future<PresetSave> save(String name, List<String> samples, {bool replace = false}) =>
        store.save(PresetKind.instrument, 'drumpads', name, kit(samples), replace: replace);
    String dir() => at('Instrumentos/Drum Pads');
    List<String> copies() {
      final d = Directory(p.join(dir(), 'Samples'));
      return d.existsSync() ? ([for (final f in d.listSync()) p.basename(f.path)]..sort()) : [];
    }
    List<Object?> written(String name) => [
          for (final x in (jsonDecode(File(p.join(dir(), '$name.musianpreset')).readAsStringSync()) as Map)['pads'] as List)
            (((x as Map)['layers'] as List).single as Map)['sample'],
        ];
    Future<List<String>> read(String name) async => [
          for (final x in (await store.load(p.join(dir(), '$name.musianpreset')))!.data['pads']! as List)
            (((x as Map)['layers'] as List).single as Map)['sample'] as String,
        ];
    Future<void> delete(String name) async =>
        expect(await store.delete(p.join(dir(), '$name.musianpreset')), isTrue);

    test('are copied once per content, under a relative path', () async {
      final a = wav('kick.wav', 'AAA'), b = wav('caixa.wav', 'BBB');
      Directory(p.join(docs.path, 'x')).createSync();
      final again = wav('x/outro nome.wav', 'AAA');
      expect(await save('1', [a, b, again, a]), PresetSave.saved);
      expect(copies(), hasLength(2));
      expect(copies(), everyElement(matches(r'^[0-9a-f]{8}_(kick|caixa)\.wav$')));
      expect(written('1'), everyElement(startsWith('Samples/')));
      expect({written('1')[0], written('1')[2], written('1')[3]}, hasLength(1));
      expect([for (final x in await read('1')) File(x).readAsStringSync()], ['AAA', 'BBB', 'AAA', 'AAA']);
      // Saved again from what was opened: the same files.
      final before = copies();
      expect(await save('2', await read('1')), PresetSave.saved);
      expect(copies(), before);
      expect(written('2'), written('1'));
    });

    test('older presets with absolute paths open as they are', () async {
      Directory(dir()).createSync(recursive: true);
      final a = wav('kick.wav', 'AAA');
      File(p.join(dir(), 'velho.musianpreset')).writeAsStringSync(
          jsonEncode({...kit([a, '../../fora.wav']), 'format': 1, 'kind': 'instrument', 'type': 'drumpads'}));
      expect(await read('velho'), [a, '../../fora.wav']);
    });

    test('go with the last preset that uses them, and nothing else does', () async {
      final a = wav('a.wav', 'A'), b = wav('b.wav', 'B');
      await save('1', [a, b]);
      await save('2', [b]);
      File(p.join(dir(), 'Samples', 'meu.wav')).writeAsStringSync('');
      File(p.join(dir(), 'estranho.musianpreset')).writeAsStringSync(jsonEncode({
        ...kit([a, '../b.wav', 'Samples/../../x.wav', 'Samples/meu.wav']),
        'format': 1, 'kind': 'instrument', 'type': 'drumpads'}));
      final out = wav('Musian/Presets/Instrumentos/b.wav', '');
      await delete('estranho');
      expect([File(a).existsSync(), File(out).existsSync(), copies().length], [true, true, 3]);
      await delete('1');
      expect(copies(), [matches('_b.wav'), 'meu.wav']);
      await delete('2');
      expect(copies(), ['meu.wav']);
    });

    test('replacing a preset drops the samples it no longer uses', () async {
      await save('1', [wav('a.wav', 'A')]);
      await save('1', [wav('b.wav', 'B')], replace: true);
      expect(copies(), [matches('_b.wav')]);
    });

    test('one that cannot be copied fails the save and leaves nothing', () async {
      final a = wav('a.wav', 'A');
      expect(await save('1', [a, p.join(docs.path, 'nada.wav')]), PresetSave.sampleFailed);
      expect(copies(), isEmpty);
      expect(await store.list(PresetKind.instrument, 'drumpads'), isEmpty);
      expect(await save('1', [a]), PresetSave.saved);
      expect(await save('1', [p.join(docs.path, 'nada.wav')], replace: true), PresetSave.sampleFailed);
      expect((await read('1')).map((x) => File(x).readAsStringSync()), ['A']);
    });

    test('a save and a delete at once do not lose a shared sample', () async {
      final a = wav('a.wav', 'A');
      await save('1', [a]);
      await Future.wait([delete('1'), save('2', [a]), save('3', [a])]);
      expect([for (final n in ['2', '3']) File((await read(n)).single).existsSync()], [true, true]);
    });
  });

  test('an existing name is only replaced when asked', () async {
    await store.save(PresetKind.effect, 'fx1', 'X', {'params': [0]});
    expect(await store.save(PresetKind.effect, 'fx1', 'X', {'params': [1]}), PresetSave.exists);
    expect((await store.list(PresetKind.effect, 'fx1')).single.params, [0]);
    expect(await store.save(PresetKind.effect, 'fx1', 'X', {'params': [1]}, replace: true), PresetSave.saved);
    expect((await store.list(PresetKind.effect, 'fx1')).single.params, [1]);
  });

  test('names are made safe', () async {
    expect(PresetStore.cleanName(r'..\a/b:c?'), r'.._a_b_c_');
    expect(PresetStore.cleanName('fim. . '), 'fim');
    expect(PresetStore.cleanName(' . '), isNull);
    expect(PresetStore.cleanName('CON'), '_CON');
    expect(PresetStore.cleanName('nul.txt'), '_nul.txt');
    expect(PresetStore.cleanName('x' * 300), hasLength(80));
    expect(await store.save(PresetKind.effect, 'fx1', '  ', {}), PresetSave.failed);
    expect(await store.save(PresetKind.effect, 'fx1', '../../fora', {}), PresetSave.saved);
    expect(File(at('Efeitos/Filter/.._.._fora.musianpreset')).existsSync() ||
        Directory(at('Efeitos')).listSync(recursive: true).whereType<File>().length == 1, isTrue);
  });

  test('unreadable, foreign and newer files are skipped, sorted by name', () async {
    await store.save(PresetKind.effect, 'fx3', 'b', {'params': [0]});
    await store.save(PresetKind.effect, 'fx3', 'A', {'params': [0]});
    final dir = at('Efeitos/Reverb');
    void put(String name, Object content) =>
        File(p.join(dir, name)).writeAsStringSync(content is String ? content : jsonEncode(content));
    put('lixo.musianpreset', '{nope');
    put('lista.musianpreset', [1]);
    put('novo.musianpreset', {'format': 2, 'kind': 'effect', 'type': 'fx3', 'params': []});
    put('outro.musianpreset', {'format': 1, 'kind': 'effect', 'type': 'fx2', 'params': []});
    put('ruim.musianpreset', {'format': 1, 'kind': 'effect', 'type': 'fx3', 'params': ['x']});
    put('sem.musianpreset', {'format': 1, 'kind': 'effect', 'type': 'fx3'});
    put('nota.txt', 'oi');
    File(p.join(dir, 'binario.musianpreset')).writeAsBytesSync([255, 254, 0, 200]);
    Directory(p.join(dir, 'pasta.musianpreset')).createSync();
    expect([for (final x in await store.list(PresetKind.effect, 'fx3')) x.name], ['A', 'b']);
    expect(await store.list(PresetKind.effect, 'fx9'), isEmpty);
  });

  test('delete and rename touch presets only and never overwrite', () async {
    await store.save(PresetKind.effect, 'fx3', 'a', {'params': [0]});
    await store.save(PresetKind.effect, 'fx3', 'b', {'params': [1]});
    final a = at('Efeitos/Reverb/a.musianpreset');
    expect(await store.rename(a, 'b'), isNull);
    expect(await store.rename(a, 'A'), endsWith('A.musianpreset')); // only the case
    final c = await store.rename(a, 'c');
    expect([for (final x in await store.list(PresetKind.effect, 'fx3')) x.name], ['b', 'c']);
    final txt = File(at('Efeitos/Reverb/x.txt'))..writeAsStringSync('');
    expect(await store.delete(txt.path), isFalse);
    expect(await store.rename(txt.path, 'y'), isNull);
    expect(await store.delete(c!), isTrue);
    expect(await store.delete(c), isFalse);
  });

  test('a failed replace keeps the old preset', () async {
    await store.save(PresetKind.effect, 'fx3', 'a', {'params': [0]});
    expect(await store.save(PresetKind.effect, 'fx3', 'a', {'params': [double.nan]}, replace: true), PresetSave.failed);
    expect((await store.list(PresetKind.effect, 'fx3')).single.params, [0]);
  });

  test('hand-edited values are fitted', () {
    Preset fx(Map<String, Object?> d) => Preset(path: 'x', kind: PresetKind.effect, type: 'fx3', data: d);
    final spec = fxType(3)!;
    expect(fxStateOf(fx({'params': [7, -3]}), 3),
        FxState([1, 0, for (final x in spec.params.skip(2)) x.defaultValue], 1));
    expect(fxStateOf(fx({'params': [], 'mix': 'x'}), 3), FxState(spec.defaults, 1));
    Preset track(Map<String, Object?> d) => Preset(path: 'x', kind: PresetKind.mixer, type: kInsertPresetType, data: d);
    final s = insertSoundOf(track({
      'params': [9, 0.5],
      'eq': [{'freq': 100, 'gain': 3, 'q': 2}],
      'fx': [{'slot': 2, 'type': 3}, {'slot': 40, 'type': 3}, {'slot': 1, 'type': 999}],
    }))!;
    expect((s.volume, s.pan, s.stereoSep, s.slotsOn), (1.25, 0.5, 0.0, true));
    expect(s.eq, [const EqBand(100, 3, 2), kEqDefaults[1], kEqDefaults[2]]);
    expect([for (final x in s.slots) x.type], [0, 0, 3, 0, 0, 0, 0, 0, 0, 0]);
    expect(insertSoundOf(track({'params': [], 'fx': 'x'})), isNull);
  });
}

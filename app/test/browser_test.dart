import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/browser_drag.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/file_search.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sample_preview.dart';
import 'package:musian/state/templates.dart';
import 'package:path/path.dart' as p;

import 'fake_engine.dart';

class FakeSearch implements FileSearch {
  final reads = <List<String>>[];
  final asked = <String>[];
  final more = StreamController<void>.broadcast(sync: true);
  SearchHits answer = (paths: const [], total: 0, reading: false);
  Completer<SearchHits>? gate;
  @override
  Stream<void> get changed => more.stream;
  @override
  void read(List<String> folders) => reads.add(folders);
  @override
  Future<SearchHits> find(String query, {int limit = kSearchLimit}) {
    asked.add(query);
    return gate?.future ?? Future.value(answer);
  }

  @override
  void dispose() {}
}

FolderEntry entry(String path, {bool folder = false}) => (name: fileName(path), path: path, folder: folder);

void main() {
  group('reading folders', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('musian_browser'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('folders first, known files, by name without accents', () {
      for (final f in ['b.wav', 'Água.MP3', 'nota.txt', 'c.mid', 'p.musian', 'x.musianpreset']) {
        File(p.join(dir.path, f)).createSync();
      }
      Directory(p.join(dir.path, 'z')).createSync();
      final r = readFolder(dir.path);
      expect(r.failed, isFalse);
      expect(r.entries.map((e) => e.name), ['z', 'Água.MP3', 'b.wav', 'c.mid', 'p.musian', 'x.musianpreset']);
      expect(readFolder(p.join(dir.path, 'missing')).failed, isTrue);
    });

    test('automatic copies: newest first, by project and time', () {
      final s = Directory(p.join(dir.path, 'session'))..createSync();
      for (final f in ['20260101T120000000-1 Velho.musian', '20260201T120000000-2 Novo som.musian', 'lock']) {
        File(p.join(s.path, f)).createSync();
      }
      final r = readCopies(dir.path);
      expect(r.entries.map((e) => e.name.split(' – ').first), ['Novo som', 'Velho']);
      expect(readCopies(p.join(dir.path, 'none')).failed, isFalse);
    });
  });

  group('tree', () {
    late FakeEngine fake;
    late FakeSearch search;
    late Map<String, FolderListing> disk;
    late Completer<void>? slow;
    late ProviderContainer c;
    setUp(() {
      fake = FakeEngine();
      search = FakeSearch();
      slow = null;
      disk = {
        'C:/packs': (entries: [entry('C:/packs/Kits', folder: true), entry('C:/packs/kick.wav')], failed: false),
        'C:/packs/Kits': (entries: const [], failed: false),
      };
      c = ProviderContainer(overrides: [
        engineProvider.overrideWithValue(fake),
        fileSearchProvider.overrideWithValue(search),
        folderPickerProvider.overrideWithValue(() async => 'C:/packs'),
        documentsRootProvider.overrideWithValue(() async => Directory('C:/docs')),
        appDataRootProvider.overrideWithValue(() async => Directory('C:/data')),
        folderReaderProvider.overrideWithValue((path) async {
          if (slow case final g?) await g.future;
          return disk[path] ?? (entries: const <FolderEntry>[], failed: true);
        }),
        copiesReaderProvider.overrideWithValue((_) async => (entries: const <FolderEntry>[], failed: false)),
      ]);
      addTearDown(c.dispose);
      c.listen(browserRowsProvider, (_, _) {});
    });
    Browser browser() => c.read(browserProvider.notifier);
    List<BrowserNode> rows() => c.read(browserRowsProvider);
    List<String> names() => [for (final r in rows()) r.name];
    BrowserNode row(String name) => rows().firstWhere((r) => r.name == name, orElse: () => fail('$name: ${names()}'));
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 1));

    test('samples of the project: the pads of Drum Pads too', () async {
      browser().setTab(BrowserTab.project);
      browser().toggle(row('Samples'));
      expect(names(), contains('Nenhum sample'));
      final rack = c.read(channelRackProvider.notifier);
      final id = instrumentOfType(kDrumPadsType)!.add(rack);
      await rack.loadPadSample(id, 3, 'C:/k/clap.wav');
      await rack.loadPadSample(id, 3, 'C:/k/alto.wav', layer: 1);
      expect([for (final r in rows()) if (r.kind == NodeKind.sample) r.name], ['clap.wav', 'alto.wav']);
      rack.clearPadLayer(id, 3, 0);
      expect([for (final r in rows()) if (r.kind == NodeKind.sample) r.name], ['alto.wav']);
    });

    test('64 inserts: only the ones with effects show, also after one moves', () {
      browser().setTab(BrowserTab.project);
      browser().toggle(row('Efeitos'));
      expect(rows().where((r) => r.kind == NodeKind.insert), isEmpty);
      expect(names(), contains('Nenhum efeito'));
      final mx = c.read(mixerProvider.notifier);
      mx.rename(3, 'Voz');
      mx.setFx(3, 0, 3);
      mx.setFx(64, 9, 2);
      List<(String, Object?)> shown() =>
          [for (final r in rows()) if (r.kind == NodeKind.insert) (r.name, r.ref)];
      expect(shown(), [('Voz', 3), ('Insert 64', 64)]);
      mx.moveInsert(3, 1);
      expect(shown(), [('Voz', 4), ('Insert 64', 64)]);
    });

    test('a preset file that changes: its folders on show are read again, others are not', () async {
      final asked = <String>[];
      c.updateOverrides([
        engineProvider.overrideWithValue(fake),
        fileSearchProvider.overrideWithValue(search),
        folderPickerProvider.overrideWithValue(() async => null),
        documentsRootProvider.overrideWithValue(() async => Directory('C:/docs')),
        appDataRootProvider.overrideWithValue(() async => Directory('C:/data')),
        folderReaderProvider.overrideWithValue((path) async {
          asked.add(path);
          if (slow case final g?) await g.future;
          return disk[path] ?? (entries: const <FolderEntry>[], failed: false);
        }),
        copiesReaderProvider.overrideWithValue((_) async => (entries: const <FolderEntry>[], failed: false)),
      ]);
      await settle();
      final root = c.read(musianFoldersProvider)!.presets;
      final fx = p.join(root, 'Efeitos'), reverb = p.join(fx, 'Reverb');
      await browser().readPath(root);
      await browser().readPath(reverb);
      await browser().readPath('C:/packs');
      asked.clear();
      await browser().folderChanged(reverb);
      expect(asked, unorderedEquals([root, reverb])); // Efeitos was never opened
      // A read that began before the change is not the last word.
      asked.clear();
      slow = Completer();
      final old = browser().readPath(reverb);
      final again = browser().folderChanged(reverb);
      disk[reverb] = (entries: [entry(p.join(reverb, 'Sala.musianpreset'))], failed: false);
      final g = slow!;
      slow = null;
      g.complete();
      await Future.wait([old, again]);
      expect(asked.where((x) => x == reverb), hasLength(2));
      expect(c.read(browserProvider).folders[reverb]!.entries, hasLength(1));
    });

    test('sections of each tab', () {
      expect(rows().where((r) => r.depth == 0).map((r) => r.name),
          ['Projeto atual', 'Plugins', 'Presets', 'Packs', 'Gravações', 'Projetos', 'Modelos', 'Cópias automáticas']);
      browser().setTab(BrowserTab.project);
      expect(names(), ['Patterns', 'Canais', 'Efeitos', 'Automações', 'Samples', 'Histórico']);
      browser().setTab(BrowserTab.plugins);
      expect(names().first, 'Instrumentos');
      browser().toggle(row('Dinâmica'));
      expect(names(), contains('Compressor'));
    });

    test('the project: patterns, channels, effects, samples and history', () async {
      browser().setTab(BrowserTab.project);
      final id = await c.read(channelRackProvider.notifier).addUndoable('C:/x/caixa.wav');
      c.read(mixerProvider.notifier).setFx(2, 1, 3);
      for (final n in ['Patterns', 'Canais', 'Efeitos', 'Samples', 'Histórico']) {
        browser().toggle(row(n));
      }
      expect(row('caixa').ref, id);
      expect(row('caixa.wav').kind, NodeKind.sample);
      browser().toggle(rows().firstWhere((r) => r.kind == NodeKind.insert));
      expect(row('2  Reverb').ref, (2, 1));
      expect(row('Adicionar efeito').current, isTrue);
      await c.read(historyProvider.notifier).goTo(0);
      expect(row('Início').current, isTrue);
      expect(row('Adicionar canal').muted, isTrue); // can be redone
      expect(names(), isNot(contains('caixa')));
    });

    test('a slow folder says so, then shows; what was read stays while read again', () async {
      final gate = slow = Completer<void>();
      final add = browser().addPack();
      await settle();
      expect(names(), contains('Lendo…'));
      gate.complete();
      await add;
      expect(names(), containsAllInOrder(['packs', 'Kits', 'kick.wav', 'Adicionar pasta…']));
      slow = Completer<void>();
      browser()
        ..toggle(row('packs'))
        ..toggle(row('packs'));
      expect(names(), contains('kick.wav'));
      browser().toggle(row('Kits'));
      expect(names(), contains('Lendo…'));
      slow!.complete();
      await settle();
      expect(names(), contains('Vazia'));
    });

    test('packs: remembered, once each, removed; no access is said', () async {
      await browser().addPack();
      await browser().addPack();
      expect(c.read(appSettingsProvider).strings('browser', 'packs'), ['C:/packs']);
      disk.clear();
      await browser().refresh(row('packs'));
      expect(names(), contains('Sem acesso à pasta'));
      browser().removePack('C:/packs');
      expect(names(), isNot(contains('packs')));
    });

    test('sections of the app: folders not made yet are just empty', () async {
      await settle();
      for (final n in ['Presets', 'Gravações', 'Projetos', 'Modelos', 'Cópias automáticas']) {
        browser().toggle(row(n));
      }
      await settle();
      expect(names(), containsAll(
          ['Nenhum preset salvo', 'Nenhuma gravação', 'Nenhum projeto', 'Nenhum modelo salvo', 'Nenhuma cópia']));
      expect(names(), isNot(contains('Lendo…')));
    });

    test('presets are listed by name', () async {
      final root = p.join('C:/docs', 'Musian', 'Presets');
      disk[root] = (entries: [entry('$root/Efeitos/Reverb/Sala.musianpreset')], failed: false);
      await settle();
      browser().toggle(row('Presets'));
      await settle();
      expect(row('Sala').kind, NodeKind.preset);
      expect(presetKind(row('Sala').path!), PresetKind.effect);
      expect(presetKind('C:/x/y.musianpreset'), isNull);
    });

    test("the presets' samples are no type of preset and show no hash", () async {
      final root = p.join('C:/docs', 'Musian', 'Presets'), inst = p.join(root, 'Instrumentos');
      final pads = p.join(inst, 'Drum Pads'), samples = p.join(pads, 'Samples');
      disk[root] = (entries: [entry(inst, folder: true)], failed: false);
      disk[inst] = (entries: [entry(pads, folder: true)], failed: false);
      disk[pads] = (entries: [entry(samples, folder: true)], failed: false);
      disk['C:/packs'] = (entries: [entry('C:/packs/Samples', folder: true)], failed: false);
      await settle();
      await browser().addPack();
      for (final n in ['Presets', 'Instrumentos', 'Drum Pads']) {
        browser().toggle(row(n));
        await settle();
      }
      expect([for (final r in rows()) if (r.name == 'Samples' && r.path != null) r.path], ['C:/packs/Samples']);
      expect(names(), contains('Vazia'));
      disk[pads] = (entries: [entry(samples, folder: true), entry('$pads/Kit.musianpreset')], failed: false);
      await browser().readPath(pads);
      expect(names(), containsAllInOrder(['Drum Pads', 'Kit']));

      browser().setTab(BrowserTab.project);
      browser().toggle(row('Samples'));
      final rack = c.read(channelRackProvider.notifier);
      final id = instrumentOfType(kDrumPadsType)!.add(rack);
      await rack.loadPadSample(id, 0, p.join(samples, '39b73398_k.wav'));
      await rack.loadPadSample(id, 1, 'C:/cache/${'a' * 40}/samples/39b73398_c.wav');
      expect([for (final r in rows()) if (r.kind == NodeKind.sample) r.name], ['k.wav', 'c.wav']);
    });

    test('stars and tags', () async {
      await browser().addPack();
      browser().toggleFavorite(row('kick.wav').favoriteKey!);
      browser().toggle(row('Plugins'));
      browser().toggle(row('Tempo e espaço'));
      browser().toggleFavorite(row('Reverb').favoriteKey!);
      browser().toggleFavorite('plugin:gone');
      browser().setTab(BrowserTab.favorites);
      expect(names(), ['kick.wav', 'Reverb']);
      browser().setTags('C:/packs/kick.wav', ' Grave , 808,, ');
      expect(c.read(browserTagsProvider), {'C:/packs/kick.wav': ['Grave', '808']});
      browser().setQuery('grave');
      expect(names(), ['kick.wav']);
      browser()
        ..setTags('C:/packs/kick.wav', '')
        ..setQuery('')
        ..toggleFavorite('C:/packs/kick.wav');
      expect(c.read(browserTagsProvider), isEmpty);
      expect(names(), ['Reverb']);
    });

    test('search: project, plugins and files; stale answers are dropped', () async {
      await browser().addPack();
      await settle();
      c.read(channelRackProvider.notifier).addSynth();
      final late = search.gate = Completer();
      browser().setQuery('s');
      expect(search.reads.single, contains('C:/packs'));
      expect(names(), contains('Procurando…'));
      search
        ..gate = null
        ..answer = (paths: ['C:/packs/synth.wav'], total: 900, reading: false);
      browser().setQuery('SÝNTH');
      await settle();
      late.complete((paths: ['C:/old.wav'], total: 1, reading: false));
      await settle();
      expect(names(), ['Musian Synth', 'Musian Synth', 'synth.wav', 'Mostrando 1 de 900: continue digitando']);
      search.answer = (paths: ['C:/packs/synth.wav', 'C:/packs/synth2.wav'], total: 2, reading: false);
      search.more.add(null);
      await settle();
      expect(names(), contains('synth2.wav'));
      browser().setTab(BrowserTab.library);
      expect(names(), ['synth.wav', 'synth2.wav']);
      browser().setQuery('');
      expect(names(), contains('Packs'));
    });

    test('a template or a copy found by search or starred stays one', () async {
      await settle();
      final t = p.join('C:/data', 'templates', 'Lo-fi.musian');
      final copy = p.join('C:/data', 'autosave', 's', '20260201T120000000-2 Novo som.musian');
      search.answer = (paths: [t, copy, 'C:/docs/Musian/Projetos/x.musian'], total: 3, reading: false);
      browser().setQuery('o');
      await settle();
      BrowserNode at(String path) => rows().singleWhere((r) => r.path == path);
      expect(at(t).kind, NodeKind.template);
      expect((at(t).ref! as TemplateInfo).path, t);
      expect(at(t).name, 'Lo-fi');
      expect(at(copy).kind, NodeKind.copy);
      expect(at(copy).name, startsWith('Novo som – '));
      expect(at('C:/docs/Musian/Projetos/x.musian').kind, NodeKind.project);
      browser()
        ..setQuery('')
        ..toggleFavorite(t)
        ..setTab(BrowserTab.favorites);
      expect(rows().single.kind, NodeKind.template);
      expect(rows().single.favoriteKey, t); // so it can be taken out
      // A pack that holds the app's own folder changes nothing.
      disk['C:/packs'] = (entries: [entry(t.toUpperCase())], failed: false);
      browser().setTab(BrowserTab.library);
      await browser().addPack();
      expect(rows().singleWhere((r) => r.path == t.toUpperCase()).kind, NodeKind.template);
    });

    test('a tagged folder found by search shows its contents', () async {
      await browser().addPack();
      browser()
        ..setTags('C:/packs/Kits', 'preferidos')
        ..setQuery('preferidos');
      await settle();
      disk['C:/packs/Kits'] = (entries: [entry('C:/packs/Kits/tom.wav')], failed: false);
      browser().toggle(row('Kits'));
      await settle();
      expect(names(), containsAllInOrder(['Kits', 'tom.wav']));
      expect(row('tom.wav').depth, 1);
    });

    test('a folder is read once at a time', () async {
      await browser().addPack();
      var reads = 0;
      final gate = Completer<void>();
      final x = ProviderContainer(overrides: [
        engineProvider.overrideWithValue(fake),
        folderReaderProvider.overrideWithValue((path) async {
          reads++;
          await gate.future;
          return (entries: const <FolderEntry>[], failed: false);
        }),
      ]);
      addTearDown(x.dispose);
      final b = x.read(browserProvider.notifier);
      final all = [for (var i = 0; i < 5; i++) b.readPath('Z:/dead')];
      gate.complete();
      await Future.wait(all);
      expect(reads, 1);
      await b.readPath('Z:/dead');
      expect(reads, 2);
    });

    test('favourites that are all gone say so', () {
      browser()
        ..toggleFavorite('plugin:gone')
        ..setTab(BrowserTab.favorites);
      expect(rows().single.kind, NodeKind.info);
    });

    test('preview: click, click again, another file, errors, export', () async {
      final v = c.read(samplePreviewProvider.notifier);
      SamplePreviewState now() => c.read(samplePreviewProvider);
      v.toggle('/a.wav');
      expect((now().playing, fake.filePreview, fake.filePreviewGain), (true, '/a.wav', .8));
      fake.filePreviewPosition = 1.5;
      v.tick();
      expect(now().seconds, 1.5);
      v.setVolume(.25);
      expect(fake.filePreviewGain, .25);
      v.toggle('/b.wav');
      expect((now().path, fake.filePreview), ('/b.wav', '/b.wav'));
      expect(fake.cancelledOverviews, ['/a.wav']);
      v.toggle('/b.wav');
      expect((now().playing, fake.filePreview), (false, null));
      fake.failures['/bad.wav'] = -4;
      v
        ..toggle('/bad.wav')
        ..tick();
      expect((now().playing, now().error), (false, 'Arquivo de áudio danificado'));
      fake.previewFileResult = -2;
      v.toggle('/a.wav');
      expect((now().playing, now().error), (false, 'Exportação em andamento'));
      expect(c.read(hintProvider), isNull);
    });
  });
}

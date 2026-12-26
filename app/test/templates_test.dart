import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/templates.dart';
import 'package:musian/theme/settings.dart';

import 'fake_engine.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_tpl'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  ProviderContainer app() {
    final c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(FakeEngine()),
      appDataRootProvider.overrideWithValue(() async => Directory('${dir.path}/data')),
      projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      projectSavePickerProvider.overrideWithValue((_) async => null),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    addTearDown(c.dispose);
    c.read(projectFileProvider);
    return c;
  }

  test('created, listed by name and opened as an untitled project', () async {
    final c = app();
    final t = c.read(templatesProvider.notifier);
    await t.refresh();
    expect(c.read(templatesProvider), isEmpty);
    c.read(projectProvider.notifier).setBpm(174);
    c.read(channelRackProvider.notifier).addSynthUndoable();
    expect(await t.save('Drum & bass'), TemplateSave.saved);
    expect(await t.save('  ambiente '), TemplateSave.saved);
    expect(c.read(templatesProvider).map((x) => x.name), ['ambiente', 'Drum & bass']);
    expect(c.read(projectFileProvider).path, isNull);
    expect(c.read(projectFileProvider).dirty, isTrue); // the project itself is not saved

    final d = app();
    await d.read(templatesProvider.notifier).refresh();
    final before = File(d.read(templatesProvider).last.path).readAsBytesSync();
    expect(await d.read(templatesProvider.notifier).open(d.read(templatesProvider).last), isTrue);
    expect(d.read(projectProvider).bpm, 174);
    expect(d.read(channelRackProvider), hasLength(1));
    final f = d.read(projectFileProvider);
    expect((f.path, f.name, f.dirty), (null, kUntitled, false));
    expect(d.read(settingsProvider).recentProjects, isEmpty);
    // Ctrl+S asks where (cancelled here): the template is not the project.
    d.read(projectProvider.notifier).setBpm(100);
    expect(await d.read(projectFileProvider.notifier).save(), isFalse);
    expect(File(d.read(templatesProvider).last.path).readAsBytesSync(), before);
  });

  test('project format: new files say 4, a newer one is refused by name', () async {
    /// The same file as if another version had written it.
    void setVersion(String path, int v) {
      final a = ZipDecoder().decodeBytes(File(path).readAsBytesSync());
      final j = jsonDecode(utf8.decode(a.findFile('project.json')!.readBytes()!)) as Map;
      expect(j['version'], isNot(v));
      j['version'] = v;
      File(path).writeAsBytesSync(ZipEncoder()
          .encodeBytes(Archive()..addFile(ArchiveFile.bytes('project.json', utf8.encode(jsonEncode(j))))));
    }

    final c = app();
    final t = c.read(templatesProvider.notifier), auto = c.read(autosaveProvider.notifier);
    await auto.start();
    c.read(projectProvider.notifier).setBpm(174);
    await t.save('Base');
    expect(await auto.now(), isTrue);
    final template = c.read(templatesProvider).single;
    final copy = Directory('${dir.path}/data/autosave').listSync(recursive: true).whereType<File>()
        .singleWhere((f) => f.path.endsWith('.musian'));
    c.dispose(); // a crash

    for (final path in [template.path, copy.path]) {
      setVersion(path, 5);
    }
    const refused = 'Este projeto foi salvo por uma versão mais nova do Musian e não pode ser aberto nesta';
    final d = app();
    await d.read(autosaveProvider.notifier).start();
    expect(await d.read(templatesProvider.notifier).open(template), isFalse);
    expect(d.read(hintProvider), refused);
    d.read(hintProvider.notifier).clear();
    final offer = d.read(autosaveProvider).offers.single;
    expect(await d.read(autosaveProvider.notifier).recover(offer), isFalse);
    expect(d.read(hintProvider), refused);
    expect(d.read(autosaveProvider).offers, hasLength(1)); // still there for the newer app

    for (final v in [1, 2, 3]) {
      setVersion(template.path, v);
      expect(await d.read(templatesProvider.notifier).open(template), isTrue);
      expect(d.read(projectProvider).bpm, 174);
    }
    setVersion(copy.path, 2);
    expect(d.read(projectFileProvider).dirty, isFalse);
    expect(await d.read(autosaveProvider.notifier).recover(offer), isTrue);
    expect(d.read(projectProvider).bpm, 174);
  });

  test('replacing needs a yes; bad names are refused', () async {
    final c = app();
    final t = c.read(templatesProvider.notifier);
    expect(await t.save('Base'), TemplateSave.saved);
    c.read(projectProvider.notifier).setBpm(99);
    expect(await t.save('base'), TemplateSave.exists);
    expect(await t.save('base', replace: true), TemplateSave.saved);
    expect(c.read(templatesProvider), hasLength(1));
    final l = await readMusianFile(c.read(templatesProvider).single.path,
        cacheRoot: Directory('${dir.path}/check'));
    expect(l.doc.bpm, 99);
    expect(await t.save('  '), TemplateSave.failed);
    expect(await t.save('a/b:c..'), TemplateSave.saved);
    expect(c.read(templatesProvider).map((x) => x.name), contains('a_b_c'));
  });

  test('a damaged template: message, project kept', () async {
    final c = app();
    final t = c.read(templatesProvider.notifier);
    await t.save('x');
    File(c.read(templatesProvider).single.path).writeAsBytesSync([1]);
    c.read(projectProvider.notifier).setBpm(99);
    expect(await t.open(c.read(templatesProvider).single), isFalse);
    expect(c.read(projectProvider).bpm, 99);
    expect(c.read(hintProvider), 'Não foi possível abrir este projeto');
  });

  testWidgets('Arquivo: Salvar como modelo asks for a name; Novo a partir de modelo opens it', (tester) async {
    final c = app();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    Future<void> askName() async {
      await tester.tap(find.text('Arquivo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Salvar como modelo…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('templateName')), 'Lo-fi');
      await tester.tap(find.text('Salvar'));
    }

    c.read(projectProvider.notifier).setBpm(88);
    await askName();
    await until(() => c.read(templatesProvider).isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('templateName')), findsNothing);

    // Again with the same name: asks before replacing.
    await askName();
    await until(() => find.text('Substituir').evaluate().isNotEmpty);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    c.read(projectProvider.notifier).setBpm(120);
    await tester.tap(find.text('Arquivo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Novo a partir de modelo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lo-fi'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Não salvar'));
    await until(() => c.read(projectProvider).bpm == 88);
    await until(() => !c.read(projectFileProvider).busy);
    expect(c.read(projectFileProvider).path, isNull);
    await tester.pump(const Duration(seconds: 11));
  });
}

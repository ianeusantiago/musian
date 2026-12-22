import 'dart:io';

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

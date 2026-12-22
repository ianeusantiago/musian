import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/audio_editor.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake, {String docs = 'C:/docs', String? savePath}) =>
    ProviderContainer(
      overrides: [
        projectSavePickerProvider.overrideWithValue((_) async => savePath),
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(() async => 'C:/s/kick.wav'),
        windowTitleProvider.overrideWithValue((_) {}),
        documentsRootProvider.overrideWithValue(() async => docs),
      ],
    );

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Finder _k(String s) => find.byKey(Key(s));

AudioEditor _ed(ProviderContainer c) => c.read(audioEditorProvider.notifier);
AudioEditorModel _m(ProviderContainer c) => c.read(audioEditorProvider)!;
bool _editorOpen(ProviderContainer c) =>
    c.read(windowManagerProvider).any((w) => w.kind == WindowKind.audioEditor);

/// Adds kick.wav as a clip; returns its id.
Future<int> _clip(ProviderContainer c, [String path = 'C:/s/kick.wav']) async {
  await c.read(projectProvider.notifier).addFile(path);
  return c.read(projectProvider).tracks.last.clips.single.info.id;
}

Future<void> _ctrlKey(WidgetTester tester, LogicalKeyboardKey k) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(k);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  group('pure helpers', () {
    test('Edições folder: next to the saved project, else Documents/Musian', () {
      final sep = Platform.pathSeparator;
      expect(editsFolderFor('C:/p/song.musian', 'C:/d'), 'C:/p${sep}Edições');
      expect(editsFolderFor(null, 'C:/d'), 'C:/d${sep}Musian${sep}Edições');
    });

    test('next edit name never overwrites and counts on from _edN', () {
      final dir = Directory.systemTemp.createTempSync('ae_names');
      addTearDown(() => dir.deleteSync(recursive: true));
      final sep = Platform.pathSeparator;
      expect(nextEditPath(dir.path, 'C:/s/kick.wav'), '${dir.path}${sep}kick_ed1.wav');
      File('${dir.path}${sep}kick_ed1.wav').writeAsStringSync('x');
      File('${dir.path}${sep}kick_ed2.wav').writeAsStringSync('x');
      expect(nextEditPath(dir.path, 'C:/s/kick.wav'), '${dir.path}${sep}kick_ed3.wav');
      expect(nextEditPath(dir.path, '${dir.path}${sep}kick_ed1.wav'), '${dir.path}${sep}kick_ed3.wav');
      // A sample extracted from a project loses the hash the project put there.
      expect(nextEditPath(dir.path, 'C:/c/${'a1' * 20}/samples/0123abcd_snare.wav'), '${dir.path}${sep}snare_ed1.wav');
      expect(nextEditPath(dir.path, 'C:/s/0123abcd_snare.wav'), '${dir.path}${sep}0123abcd_snare_ed1.wav');
    });
  });

  group('state', () {
    test('openClip opens the clip file; errors give hints', () async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      final id = await _clip(c);
      expect(await _ed(c).openClip(id), isTrue);
      expect(fake.editCalls, ['open:C:/s/kick.wav']);
      expect(_m(c).length, 1000);
      expect(_m(c).viewFrames, 1000);
      expect(_editorOpen(c), isTrue);
      _ed(c).closeNow();
      expect(fake.edits, isEmpty);

      fake.editOpenCodes['C:/s/kick.wav'] = -2;
      expect(await _ed(c).openClip(id), isFalse);
      expect(c.read(hintProvider), kEditTooLongHint);
      fake.editOpenCodes['C:/s/kick.wav'] = -1;
      expect(await _ed(c).openClip(id), isFalse);
      expect(c.read(hintProvider), kEditOpenFailedHint);
      expect(c.read(audioEditorProvider), isNull);
    });

    test('selection: drag, Shift-extend, select all; clamped', () async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      final e = _ed(c);
      e.beginSelect(600);
      e.dragSelect(200);
      e.endSelect();
      expect(_m(c).selection, (start: 200, end: 600));
      e.beginSelect(800, extend: true); // anchor = far end (200)
      e.dragSelect(900);
      e.endSelect();
      expect(_m(c).selection, (start: 200, end: 900));
      e.beginSelect(100, extend: true); // anchor = 900
      expect(_m(c).selection, (start: 100, end: 900));
      e.beginSelect(50); // plain click clears, sets the cursor
      expect(_m(c).selection, isNull);
      expect(_m(c).cursor, 50);
      e.dragSelect(5000);
      expect(_m(c).selection, (start: 50, end: 1000));
      e.selectAll();
      expect(_m(c).selection, (start: 0, end: 1000));
    });

    test('zoom keeps the frame under the mouse; scroll is clamped', () async {
      final fake = FakeEngine()..clipLength = 10000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      final e = _ed(c);
      expect(e.frameAt(250, 1000), 2500);
      e.zoomAt(2, 0.25); // frame 2500 stays at 25 %
      expect(_m(c).viewFrames, 5000);
      expect(_m(c).viewStart, 1250);
      expect(e.frameAt(250, 1000), 2500);
      e.scrollBy(100000);
      expect(_m(c).viewStart, 5000);
      e.scrollBy(-100000);
      expect(_m(c).viewStart, 0);
      for (var i = 0; i < 40; i++) {
        e.zoomAt(4, .5);
      }
      expect(_m(c).viewFrames, kMinViewFrames);
      e.zoomAt(0.0001, .5);
      expect(_m(c).viewFrames, 10000);
      expect(_m(c).viewStart, 0);
    });

    test('ops use the selection or whole file; disabled states', () async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      final e = _ed(c);
      for (final op in [EditOp.crop, EditOp.delete, EditOp.silence]) {
        expect(e.canApply(op), isFalse);
        expect(e.apply(op), isFalse);
      }
      expect(fake.editCalls.where((x) => x.startsWith('apply')), isEmpty);
      expect(e.apply(EditOp.normalize), isTrue);
      expect(fake.editCalls.last, 'apply:1:0:0:1000:0.0');
      e.selectAll();
      expect(e.canApply(EditOp.delete), isFalse); // would remove everything
      expect(e.canApply(EditOp.crop), isTrue);
      e.select(100, 300);
      expect(e.apply(EditOp.fadeIn), isTrue);
      expect(fake.editCalls.last, 'apply:1:1:100:300:0.0');
      e.setGainDb(40);
      expect(_m(c).gainDb, kGainMaxDb);
      e.setGainDb(-6);
      expect(e.apply(EditOp.gain), isTrue);
      expect(fake.editCalls.last, 'apply:1:4:100:300:-6.0');
      expect(e.apply(EditOp.delete), isTrue);
      expect(_m(c).length, 800);
      expect(_m(c).selection, isNull);
      expect(_m(c).cursor, 100);
      e.select(200, 400);
      expect(e.apply(EditOp.crop), isTrue);
      expect(_m(c).length, 200);
      expect(_m(c).viewFrames, 200);
      expect(_m(c).depth, 5);
      expect(_m(c).dirty, isTrue);

      fake.editForce = -4;
      e.selectAll();
      expect(e.apply(EditOp.reverse), isFalse);
      expect(c.read(hintProvider), kEditNoMemoryHint);
    });

    test('editor undo/redo is independent of project history', () async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      final h = c.read(historyProvider.notifier);
      final depth = h.depth;
      final e = _ed(c);
      e.select(0, 500);
      e.apply(EditOp.delete);
      expect(_m(c).length, 500);
      expect(h.depth, depth);
      expect(e.undo(), isTrue);
      expect(_m(c).length, 1000);
      expect(_m(c).dirty, isFalse);
      expect(_m(c).canRedo, isTrue);
      expect(e.redo(), isTrue);
      expect(_m(c).length, 500);
      expect(h.depth, depth);
      expect(c.read(projectProvider).tracks.single.clips.single.path, 'C:/s/kick.wav');
    });

    test('preview: from the cursor, or the selection looping; stops the song', () async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      final e = _ed(c);
      c.read(projectProvider.notifier).togglePlay();
      expect(c.read(projectProvider).isPlaying, isTrue);
      e.beginSelect(300);
      e.togglePreview();
      expect(fake.lastPreview, (h: 1, from: 300, to: 1000, loop: false));
      expect(c.read(projectProvider).isPlaying, isFalse);
      expect(_m(c).previewing, isTrue);
      fake.previewPos = 400;
      e.pollPreview();
      expect(_m(c).previewPos, 400);
      e.togglePreview();
      expect(fake.editCalls.last, 'previewStop');
      expect(_m(c).previewing, isFalse);

      e.select(100, 200);
      e.togglePreview();
      expect(fake.lastPreview, (h: 1, from: 100, to: 200, loop: false));
      e.togglePreview();
      e.setLoop(true);
      e.togglePreview();
      expect(fake.lastPreview, (h: 1, from: 100, to: 200, loop: true));
      fake.previewPos = -1; // ended
      e.pollPreview();
      expect(_m(c).previewing, isFalse);
    });

    test('close with changes asks; Cancelar keeps, Descartar frees', () async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      final e = _ed(c);
      final wm = c.read(windowManagerProvider.notifier);
      wm.requestClose(WindowKind.audioEditor); // no changes: closes
      expect(_editorOpen(c), isFalse);
      expect(fake.edits, isEmpty);

      await e.openClip(c.read(projectProvider).tracks.single.clips.single.info.id);
      e.apply(EditOp.reverse);
      wm.requestClose(WindowKind.audioEditor);
      expect(_editorOpen(c), isTrue);
      expect(_m(c).prompting, isTrue);
      e.cancelPrompt();
      expect(_m(c).prompting, isFalse);
      wm.requestClose(WindowKind.audioEditor);
      e.closeNow(); // Descartar
      expect(_editorOpen(c), isFalse);
      expect(fake.edits, isEmpty);
      expect(c.read(projectProvider).tracks.single.clips.single.path, 'C:/s/kick.wav');
    });

    test('Aplicar repoints only that clip, clamps length; one undo restores', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      final ps = c.read(projectProvider.notifier);
      final id = await _clip(c);
      final other = ps.duplicateClips([id], 5000).single;
      ps.trimClip(id, newOffset: 100, newLength: 800);
      final h = c.read(historyProvider.notifier);
      final depth = h.depth;
      await _ed(c).openClip(id);
      _ed(c).select(0, 700);
      _ed(c).apply(EditOp.crop); // file becomes 700 frames
      // An earlier edit file exists: never overwritten.
      final sep = Platform.pathSeparator;
      final folder = '${docs.path}${sep}Musian${sep}Edições';
      Directory(folder).createSync(recursive: true);
      File('$folder${sep}kick_ed1.wav').writeAsStringSync('old');
      expect(await _ed(c).applyChanges(), isTrue);
      final out = '$folder${sep}kick_ed2.wav';
      expect(fake.savedEdits, [out]);
      expect(File('$folder${sep}kick_ed1.wav').readAsStringSync(), 'old');
      expect(c.read(audioEditorProvider), isNull);
      expect(_editorOpen(c), isFalse);
      expect(fake.edits, isEmpty);
      expect(h.depth, depth + 1);

      final now = ps.clipById(ps.resolve(id))!;
      expect(now.path, out);
      expect(now.info.startFrame, 0);
      expect(now.offsetFrames, 0); // length changed: region restarts at 0
      expect(now.info.lengthFrames, 700); // min(800, new file 700)
      expect(ps.clipById(other)!.path, 'C:/s/kick.wav');
      expect(ps.clipById(other)!.info.lengthFrames, 1000);

      await h.undo();
      final back = ps.clipById(ps.resolve(id))!;
      expect(back.path, 'C:/s/kick.wav');
      expect(back.offsetFrames, 100);
      expect(back.info.lengthFrames, 800);
      expect(ps.clipById(other)!.path, 'C:/s/kick.wav');
      h.redo();
      await Future<void>.delayed(Duration.zero);
      await h.undo(); // waits for the pending redo
      expect(ps.clipById(ps.resolve(id))!.path, 'C:/s/kick.wav');
      h.redo();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(ps.clipById(ps.resolve(id))!.path, out);
    });

    Future<ClipModel> applyOn(FakeEngine fake, ProviderContainer c, void Function(AudioEditor) edit) async {
      final ps = c.read(projectProvider.notifier);
      final id = await _clip(c);
      ps.trimClip(id, newOffset: 100, newLength: 800);
      await _ed(c).openClip(id);
      edit(_ed(c));
      expect(await _ed(c).applyChanges(), isTrue);
      return ps.clipById(ps.resolve(id))!;
    }

    test('Apagar (shorter file) resets the region; undo restores it exactly', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      final now = await applyOn(fake, c, (e) {
        e.select(0, 500);
        e.apply(EditOp.delete); // 500 frames left
      });
      expect(now.offsetFrames, 0);
      expect(now.info.lengthFrames, 500);
      await c.read(historyProvider.notifier).undo();
      final ps = c.read(projectProvider.notifier);
      final back = ps.clipById(ps.resolve(now.info.id))!;
      expect((back.path, back.offsetFrames, back.info.lengthFrames), ('C:/s/kick.wav', 100, 800));
    });

    test('same-length ops keep offset and length', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      final now = await applyOn(fake, c, (e) {
        e.apply(EditOp.reverse);
        e.select(10, 20);
        e.apply(EditOp.silence);
      });
      expect(now.path, endsWith('kick_ed1.wav'));
      expect((now.offsetFrames, now.info.lengthFrames), (100, 800));
    });

    test('a repoint undo that cannot load shows a hint', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      final now = await applyOn(fake, c, (e) => e.apply(EditOp.reverse));
      fake.failures['C:/s/kick.wav'] = -1;
      await c.read(historyProvider.notifier).undo();
      expect(c.read(hintProvider), '$kRepointFailedHint: kick.wav');
      final ps = c.read(projectProvider.notifier);
      expect(ps.clipById(ps.resolve(now.info.id))!.path, now.path);
    });

    test('an edit saved under Documents (unsaved project) is bundled on save', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final sep = Platform.pathSeparator;
      final song = '${docs.path}${sep}song.musian';
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path, savePath: song);
      addTearDown(c.dispose);
      final now = await applyOn(fake, c, (e) => e.apply(EditOp.reverse));
      expect(now.path, '${docs.path}${sep}Musian${sep}Edições${sep}kick_ed1.wav');
      expect(await c.read(projectFileProvider.notifier).save(), isTrue);
      final loaded = await readMusianFile(song, cacheRoot: Directory('${docs.path}${sep}cache'));
      final clipKey = loaded.doc.tracks.expand((t) => t.clips).single.sample;
      final extracted = loaded.samplePaths[clipKey]!;
      expect(extracted, endsWith('kick_ed1.wav'));
      expect(File(extracted).readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('Aplicar on a sampler channel repoints it; undo restores', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      final rack = c.read(channelRackProvider.notifier);
      final a = await rack.add('C:/s/kick.wav');
      final b = await rack.add('C:/s/kick.wav');
      await _ed(c).openChannel(a);
      expect(fake.editCalls, ['open:C:/s/kick.wav']);
      _ed(c).apply(EditOp.reverse);
      expect(await _ed(c).applyChanges(), isTrue);
      final out = fake.savedEdits.single;
      expect(out, endsWith('kick_ed1.wav'));
      expect(rack.byId(a)!.path, out);
      expect(fake.channelSamples[a], out);
      expect(rack.byId(b)!.path, 'C:/s/kick.wav');
      expect(fake.channelSamples.containsKey(b), isFalse);
      await c.read(historyProvider.notifier).undo();
      expect(rack.byId(a)!.path, 'C:/s/kick.wav');
      expect(fake.channelSamples[a], 'C:/s/kick.wav');
    });

    test('save failure keeps the editor open with a hint', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..editSaveResult = -1;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      final id = await _clip(c);
      await _ed(c).openClip(id);
      _ed(c).apply(EditOp.reverse);
      expect(await _ed(c).applyChanges(), isFalse);
      expect(c.read(hintProvider), kEditSaveFailedHint);
      expect(_m(c).busy, isFalse);
      expect(c.read(projectProvider).tracks.single.clips.single.path, 'C:/s/kick.wav');
    });

    test('a reset after the save deletes the unused edit file', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      _ed(c).apply(EditOp.reverse);
      fake.afterSave = () => c.read(projectFileProvider.notifier).newProject();
      expect(await _ed(c).applyChanges(), isFalse);
      expect(fake.savedEdits, hasLength(1));
      expect(File(fake.savedEdits.single).existsSync(), isFalse);
      expect(c.read(audioEditorProvider), isNull);
    });

    test('Descartar during an in-flight apply keeps the repointed file', () async {
      final docs = Directory.systemTemp.createTempSync('ae_docs');
      addTearDown(() => docs.deleteSync(recursive: true));
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake, docs: docs.path);
      addTearDown(c.dispose);
      final id = await _clip(c);
      await _ed(c).openClip(id);
      _ed(c).apply(EditOp.reverse);
      fake.afterLoad = (p) {
        if (p.endsWith('_ed1.wav')) _ed(c).closeNow();
      };
      await _ed(c).applyChanges();
      final out = fake.savedEdits.single;
      final ps = c.read(projectProvider.notifier);
      expect(ps.clipById(ps.resolve(id))!.path, out);
      expect(File(out).existsSync(), isTrue);
      expect(c.read(audioEditorProvider), isNull);
    });

    test('New project closes the editor and frees the handle', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      await _ed(c).openClip(await _clip(c));
      _ed(c).apply(EditOp.reverse);
      _ed(c).togglePreview();
      await c.read(projectFileProvider.notifier).newProject();
      expect(c.read(audioEditorProvider), isNull);
      expect(_editorOpen(c), isFalse);
      expect(fake.edits, isEmpty);
      expect(fake.editCalls, contains('previewStop'));
    });

    test('an open finishing after a reset is dropped and freed', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final id = await _clip(c);
      final f = _ed(c).openClip(id);
      _ed(c).closeNow();
      expect(await f, isFalse);
      expect(fake.edits, isEmpty);
      expect(c.read(audioEditorProvider), isNull);
    });

    test('dispose frees the handle', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      await _ed(c).openClip(await _clip(c));
      c.dispose();
      expect(fake.edits, isEmpty);
    });
  });

  group('window', () {
    testWidgets('clip menu "Editar áudio…" opens the editor with the clip file', (tester) async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _pump(tester, c);
      final id = await _clip(c);
      await tester.pumpAndSettle();
      await tester.tap(_k('clipMenu$id'));
      await tester.pumpAndSettle();
      await tester.tap(_k('editAudio'));
      await tester.pumpAndSettle();
      expect(fake.editCalls, ['open:C:/s/kick.wav']);
      expect(_k('ae-wave'), findsOneWidget);
      expect(find.text('Editor de áudio — kick'), findsOneWidget);
    });

    testWidgets('channel menu "Editar áudio…" opens the editor (not for synths)', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      await _pump(tester, c);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pumpAndSettle();
      await c.read(channelRackProvider.notifier).add('C:/s/snare.wav');
      await tester.pumpAndSettle();
      await tester.tap(_k('chName0'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(_k('editAudio'));
      await tester.pumpAndSettle();
      expect(fake.editCalls, ['open:C:/s/snare.wav']);
      expect(_k('ae-wave'), findsOneWidget);
    });

    testWidgets('New with a dirty editor asks first; Cancelar keeps everything', (tester) async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _pump(tester, c);
      await _ed(c).openClip(await _clip(c));
      await tester.pumpAndSettle();
      _ed(c).apply(EditOp.reverse);
      await tester.pump();
      await _ctrlKey(tester, LogicalKeyboardKey.keyN);
      await tester.pumpAndSettle();
      expect(find.text('Aplicar alterações?'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(_editorOpen(c), isTrue);
      expect(_m(c).dirty, isTrue);
      expect(c.read(projectProvider).tracks, hasLength(1));

      await _ctrlKey(tester, LogicalKeyboardKey.keyN);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Descartar'));
      await tester.pumpAndSettle();
      // The project prompt follows; cancelling it keeps the editor too.
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(_editorOpen(c), isTrue);
      expect(_m(c).dirty, isTrue);
      await _ctrlKey(tester, LogicalKeyboardKey.keyN);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Descartar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Não salvar'));
      await tester.pumpAndSettle();
      expect(_editorOpen(c), isFalse);
      expect(fake.edits, isEmpty);
      expect(c.read(projectProvider).tracks, isEmpty);
    });

    testWidgets('toolbar buttons, disabled states, keys and the close prompt', (tester) async {
      final fake = FakeEngine()..clipLength = 1000;
      final c = _container(fake);
      addTearDown(c.dispose);
      await _pump(tester, c);
      await _ed(c).openClip(await _clip(c));
      await tester.pumpAndSettle();
      int applies() => fake.editCalls.where((x) => x.startsWith('apply')).length;

      await tester.tap(_k('ae-crop')); // disabled: no selection
      await tester.tap(_k('ae-delete'));
      await tester.tap(_k('ae-silence'));
      await tester.pump();
      expect(applies(), 0);
      for (final (key, op) in [
        ('ae-normalize', EditOp.normalize),
        ('ae-fadein', EditOp.fadeIn),
        ('ae-fadeout', EditOp.fadeOut),
        ('ae-reverse', EditOp.reverse),
      ]) {
        await tester.tap(_k(key));
        await tester.pump();
        expect(fake.editCalls.last, 'apply:1:$op:0:1000:0.0');
      }
      await tester.enterText(_k('ae-gain-field'), '30');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(_m(c).gainDb, 24);
      await tester.tap(_k('ae-gain'));
      await tester.pump();
      expect(fake.editCalls.last, 'apply:1:4:0:1000:24.0');

      // Double-click selects all; a drag selects a range.
      final wave = tester.getRect(_k('ae-wave'));
      await tester.tapAt(wave.center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(wave.center);
      await tester.pumpAndSettle();
      expect(_m(c).selection, (start: 0, end: 1000));
      await tester.dragFrom(wave.centerLeft + Offset(wave.width * .1, 0), Offset(wave.width * .3, 0));
      await tester.pumpAndSettle();
      final s = _m(c).selection!;
      expect(s.start, closeTo(100, 15));
      expect(s.end, closeTo(400, 25));

      // Keys go to the editor, not the project.
      final depth = c.read(historyProvider.notifier).depth;
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(fake.editCalls.last, startsWith('apply:1:6:'));
      expect(c.read(projectProvider).tracks.single.clips, hasLength(1));
      final len = _m(c).length;
      await _ctrlKey(tester, LogicalKeyboardKey.keyZ);
      expect(_m(c).length, 1000);
      expect(c.read(historyProvider.notifier).depth, depth);
      await _ctrlKey(tester, LogicalKeyboardKey.keyY);
      expect(_m(c).length, len);
      await _ctrlKey(tester, LogicalKeyboardKey.keyA);
      expect(_m(c).selection, (start: 0, end: len));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(_m(c).previewing, isTrue);
      expect(c.read(projectProvider).isPlaying, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(_m(c).previewing, isFalse);

      // Close with changes: the Musian panel; Cancelar keeps, Descartar closes.
      c.read(historyProvider.notifier).run(MuteClipCommand(
          c.read(projectProvider).tracks.single.clips.single.info.id, true));
      final steps = c.read(historyProvider.notifier).depth;
      await tester.tap(_k('win-close'));
      await tester.pumpAndSettle();
      expect(find.text('Aplicar alterações?'), findsOneWidget);
      final calls = fake.editCalls.length;
      await _ctrlKey(tester, LogicalKeyboardKey.keyZ);
      await _ctrlKey(tester, LogicalKeyboardKey.keyY);
      await _ctrlKey(tester, LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(c.read(historyProvider.notifier).depth, steps); // project untouched
      expect(c.read(projectProvider).tracks.single.clips.single.muted, isTrue);
      expect(c.read(projectProvider).isPlaying, isFalse);
      expect(fake.editCalls.length, calls); // editor untouched too
      expect(find.text('Aplicar alterações?'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Aplicar alterações?'), findsNothing);
      _ed(c).requestClose();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(find.text('Aplicar alterações?'), findsNothing);
      expect(_editorOpen(c), isTrue);
      _ed(c).requestClose();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Descartar'));
      await tester.pumpAndSettle();
      expect(_editorOpen(c), isFalse);
      expect(fake.edits, isEmpty);
    });
  });
}

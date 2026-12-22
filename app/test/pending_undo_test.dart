import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/export.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/midi_io.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/templates.dart';

import 'fake_engine.dart';

/// Undo and redo re-load audio, which takes a while: nothing may read, save or
/// replace the project half-way.
void main() {
  late Directory dir;
  late FakeEngine fake;
  late ProviderContainer c;
  late String wav;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('musian_undo');
    fake = FakeEngine();
    wav = '${dir.path}/kick.wav';
    File(wav).writeAsBytesSync([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits, 1, 2, 3, 4]);
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      appDataRootProvider.overrideWithValue(() async => Directory('${dir.path}/data')),
      autosaveTimerProvider.overrideWithValue((_, _) => Timer(Duration.zero, () {})),
      projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      projectSavePickerProvider.overrideWithValue((_) async => '${dir.path}/song.musian'),
      exportSavePickerProvider.overrideWithValue((_) async => '${dir.path}/out.wav'),
      midiSavePickerProvider.overrideWithValue((_) async => '${dir.path}/out.mid'),
      audioPickerProvider.overrideWithValue(() async => wav),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    c.read(projectFileProvider);
  });
  tearDown(() {
    c.dispose();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  History h() => c.read(historyProvider.notifier);
  ProjectFile file() => c.read(projectFileProvider.notifier);
  int clips() => c.read(projectProvider).tracks.expand((t) => t.clips).length;
  Future<void> beat() => Future<void>.delayed(const Duration(milliseconds: 30));

  /// A clip was deleted and its undo waits for `fake.loadGate`.
  Future<({Future<void> done})> undoing() async {
    await c.read(projectProvider.notifier).addFile(wav);
    expect(h().run(DeleteClipsCommand([c.read(projectProvider).tracks.last.clips.single.info.id])), isTrue);
    fake.loadGate = Completer();
    final u = h().undo();
    await beat();
    expect(clips(), 0);
    return (done: u);
  }

  Future<ProjectDocument> read(String path) async =>
      (await readMusianFile(path, cacheRoot: Directory('${dir.path}/check'))).doc;
  int clipsOf(ProjectDocument d) => d.tracks.expand((t) => t.clips).length;

  test('Salvar and Salvar como wait for it', () async {
    for (final save in [file().saveAs, file().save]) {
      await c.read(projectFileProvider.notifier).newProject();
      fake.loadGate = null;
      final (done: u) = await undoing();
      final s = save();
      await beat();
      expect(File('${dir.path}/song.musian').existsSync(), isFalse);
      fake.loadGate!.complete();
      expect(await s, isTrue);
      await u;
      expect(clipsOf(await read('${dir.path}/song.musian')), 1);
      expect(c.read(projectFileProvider).dirty, isFalse);
      File('${dir.path}/song.musian').deleteSync();
    }
  });

  test('an automatic copy waits for it', () async {
    await c.read(autosaveProvider.notifier).start();
    await undoing();
    final s = c.read(autosaveProvider.notifier).now();
    await beat();
    fake.loadGate!.complete();
    expect(await s, isTrue);
    final copy = Directory('${dir.path}/data').listSync(recursive: true).whereType<File>()
        .singleWhere((f) => f.path.endsWith('.musian'));
    expect(clipsOf(await read(copy.path)), 1);
  });

  test('a template waits for it', () async {
    await undoing();
    final s = c.read(templatesProvider.notifier).save('Base');
    await beat();
    fake.loadGate!.complete();
    expect(await s, TemplateSave.saved);
    expect(clipsOf(await read(c.read(templatesProvider).single.path)), 1);
  });

  test('a WAV export waits for it', () async {
    await undoing();
    final s = c.read(exportProvider.notifier).start();
    await beat();
    expect(c.read(exportProvider).running, isFalse);
    expect(c.read(exportProvider).busy, isTrue);
    fake.loadGate!.complete();
    await s;
    expect(clips(), 1);
    expect(c.read(exportProvider).running, isTrue);
    c.read(exportProvider.notifier).cancel();
  });

  test('a MIDI export waits for a channel being restored', () async {
    final rack = c.read(channelRackProvider.notifier);
    await rack.addFromPicker();
    final id = c.read(channelRackProvider).single.id;
    rack.toggleStep(id, 0);
    rack.remove(id);
    fake.loadGate = Completer();
    unawaited(h().undo());
    await beat();
    final s = c.read(midiIoProvider).export(song: false);
    await beat();
    fake.loadGate!.complete();
    expect(await s, isTrue);
    expect(File('${dir.path}/out.mid').existsSync(), isTrue);
  });

  test('a redo that loads is waited for as well', () async {
    final rack = c.read(channelRackProvider.notifier);
    await rack.addFromPicker();
    await h().undo();
    fake.loadGate = Completer();
    unawaited(h().redo());
    final s = file().saveAs();
    await beat();
    fake.loadGate!.complete();
    expect(await s, isTrue);
    expect((await read('${dir.path}/song.musian')).channels, hasLength(1));
  });

  test('further undo and redo take their turn', () async {
    final p = c.read(projectProvider.notifier);
    await p.addFile(wav);
    await p.addFile('${dir.path}/b.wav');
    final ids = [for (final t in c.read(projectProvider).tracks) for (final x in t.clips) x.info.id];
    for (final id in ids) {
      h().run(DeleteClipsCommand([id]));
    }
    fake.loadGate = Completer();
    final all = [h().undo(), h().undo(), h().redo(), h().undo()];
    await beat();
    expect(clips(), 0);
    fake.loadGate!.complete();
    await Future.wait(all);
    expect(clips(), 2);
    expect(c.read(historyProvider).canUndo, isFalse);
  });

  test('an edit made meanwhile is refused with a message', () async {
    final (done: u) = await undoing();
    expect(h().run(_Step()), isFalse);
    expect(c.read(hintProvider), kUndoWaitHint);
    fake.loadGate!.complete();
    await u;
    expect(h().run(_Step()), isTrue);
  });

  test('a channel added and a take placed meanwhile get their undo step', () async {
    final (done: u) = await undoing();
    final gate = fake.loadGate!;
    fake.loadGate = null;
    final add = c.read(channelRackProvider.notifier).addFromPicker();
    c.read(recordingProvider.notifier).toggleRecord();
    c.read(projectProvider.notifier).togglePlay();
    fake.recordStateValue = 2;
    c.read(recordingProvider.notifier).tick();
    c.read(projectProvider.notifier).togglePlay();
    fake
      ..takes = [(insert: 1, path: '${dir.path}/t.wav', startFrame: 0, offsetFrames: 0, channels: 1)]
      ..recordStateValue = 3;
    await beat();
    gate.complete();
    await u;
    await add;
    expect(await c.read(recordingProvider.notifier).lastCollect, isTrue);
    expect(clips(), 2);
    expect(h().depth, 2);
  });

  test('its project gone, it abandons itself', () async {
    final (done: u) = await undoing();
    await file().newProject();
    expect(h().busy, isFalse);
    await u;
    expect(h().run(_Step()), isTrue); // nothing held up
    await h().undo();
    fake.loadGate!.complete();
    await beat();
    expect(clips(), 0);
    expect(fake.clips, isEmpty);
    expect(c.read(historyProvider).canUndo, isFalse);
  });

  test('a channel of a project that is gone does not come back either', () async {
    final rack = c.read(channelRackProvider.notifier);
    await rack.addFromPicker();
    rack.remove(c.read(channelRackProvider).single.id);
    fake.loadGate = Completer();
    unawaited(h().undo());
    await beat();
    await file().newProject();
    fake.loadGate!.complete();
    await beat();
    expect(c.read(channelRackProvider), isEmpty);
    expect(fake.channels, isEmpty);
    expect(c.read(projectFileProvider).dirty, isFalse);
  });

  test('a load that throws lets everything go on', () async {
    await c.read(projectProvider.notifier).addFile(wav);
    h().run(DeleteClipsCommand([c.read(projectProvider).tracks.last.clips.single.info.id]));
    fake.loadClipThrowAt = 1;
    await h().undo();
    expect(h().busy, isFalse);
    expect(c.read(hintProvider), kUndoIncompleteHint);
    expect(await file().saveAs(), isTrue);
  });

  testWidgets('closing the app during one leaves no timer', (tester) async {
    await c.read(projectProvider.notifier).addFile(wav);
    h().run(DeleteClipsCommand([c.read(projectProvider).tracks.last.clips.single.info.id]));
    fake.loadGate = Completer();
    unawaited(h().undo());
    await tester.pump();
    c.dispose();
  });

  testWidgets('a load that hangs is given up: saving says so once, then works', (tester) async {
    await c.read(projectProvider.notifier).addFile(wav);
    h().run(DeleteClipsCommand([c.read(projectProvider).tracks.last.clips.single.info.id]));
    fake.loadGate = Completer();
    final u = h().undo();
    bool? saved;
    unawaited(file().saveAs().then((v) => saved = v));
    await tester.pump(const Duration(seconds: 20));
    expect(saved, isNull);
    expect(h().busy, isTrue);
    await tester.pump(const Duration(seconds: 11));
    await u;
    expect(saved, isFalse);
    expect(h().busy, isFalse);
    expect(c.read(hintProvider), kUndoIncompleteHint);
    // What arrives late does not come in; redo and undo again bring it back.
    fake.loadGate!.complete();
    fake.loadGate = null;
    await tester.pump();
    expect(clips(), 0);
    expect(await tester.runAsync(file().saveAs), isTrue);
    await tester.pump(const Duration(seconds: 61));
  });
}

class _Step implements EditCommand {
  @override
  bool apply(ProjectState s) => true;
  @override
  void revert(ProjectState s) {}
  @override
  String get label => 'step';
}

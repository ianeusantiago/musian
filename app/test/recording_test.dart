import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/export.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/note_recording.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/theme/settings.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake, {List<String>? savePaths}) => ProviderContainer(
      overrides: [
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(() async => 'C:/s/kick.wav'),
        projectSavePickerProvider
            .overrideWithValue((name) async => (savePaths?.isEmpty ?? true) ? null : savePaths!.removeAt(0)),
        windowTitleProvider.overrideWithValue((_) {}),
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

/// Arms insert [i] with the default mic, turns Record on and plays.
void _startPass(ProviderContainer c, FakeEngine fake, {int i = 1}) {
  final r = c.read(recordingProvider.notifier);
  expect(r.setInput(i, 'mic-1', 0), isTrue);
  r.toggleArm(i);
  r.toggleRecord();
  c.read(projectProvider.notifier).togglePlay();
  fake.recordStateValue = 2;
  r.tick();
}

Future<void> _stopPass(ProviderContainer c, FakeEngine fake, List<RecordTake> takes) async {
  fake.takes = takes;
  fake.recordStateValue = 3;
  c.read(projectProvider.notifier).togglePlay();
  await c.read(recordingProvider.notifier).lastCollect;
}

void main() {
  test('input options list devices with (padrão); mono has no canal 2; Master has none', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final r = c.read(recordingProvider.notifier);
    r.refreshDevices();
    final labels = [for (final o in r.inputOptions(1)) o.label];
    expect(labels, [
      'nenhuma',
      'Microfone (padrão) — canal 1',
      'Microfone (padrão) — estéreo',
      'Linha — canal 1',
      'Linha — canal 2',
      'Linha — estéreo',
    ]);
    expect(r.inputOptions(0), isEmpty);
    expect(r.setInput(0, 'mic-1', 0), isFalse);
    expect(fake.inputs, isEmpty);
  });

  test('selecting an input calls set_input; errors map to hints', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final r = c.read(recordingProvider.notifier);
    r.refreshDevices();
    expect(r.setInput(1, 'line-2', 2), isTrue);
    expect(fake.inputs[1], (id: 'line-2', mode: 2));
    expect(r.inputLabel(1), 'Linha — estéreo');
    expect(r.setInput(1, null, 0), isTrue);
    expect(r.inputLabel(1), 'nenhuma');

    fake.inputResults['mic-1'] = -3;
    expect(r.setInput(2, 'mic-1', 0), isFalse);
    expect(c.read(hintProvider), 'Sem acesso ao microfone — verifique a privacidade do Windows');
    fake.inputResults['mic-1'] = -2;
    expect(r.setInput(2, 'mic-1', 0), isFalse);
    expect(c.read(hintProvider), 'Dispositivo de entrada não encontrado');
    expect(c.read(recordingProvider).inputs.containsKey(2), isFalse);
  });

  test('arm / monitor / record / count-in reach the engine', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final r = c.read(recordingProvider.notifier);
    r.toggleArm(3);
    expect(fake.armed[3], isTrue);
    expect(c.read(recordingProvider).armed, {3});
    r.toggleMonitor(3);
    expect(fake.monitor[3], isFalse);
    r.toggleCountIn();
    r.toggleRecord();
    expect(fake.record, (on: true, countIn: true));
    r.toggleRecord();
    expect(fake.record.on, isFalse);
  });

  test('latency compensation setting reaches the engine', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    c.read(recordingProvider);
    c.read(settingsProvider.notifier).setLatencyCompMs(-35);
    expect(c.read(settingsProvider).latencyCompMs, -35);
    expect(fake.latencyComp, -35);
    c.read(settingsProvider.notifier).setLatencyCompMs(900);
    expect(c.read(settingsProvider).latencyCompMs, 200);
  });

  test('Stop places each take on the first free track with its offset, stretch off; one undo step', () async {
    final dir = Directory.systemTemp.createTempSync('musian_rec');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/Voz 90bpm_1.wav')..writeAsBytesSync([0]);
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final p = c.read(projectProvider.notifier);
    await p.addFile('C:/s/kick.wav'); // lane 0: 0..96000
    expect(c.read(settingsProvider).stretchSamplesToBpm, isTrue);

    _startPass(c, fake);
    expect(c.read(recordingProvider).recording, isTrue);
    await _stopPass(c, fake, [
      (insert: 1, path: file.path, startFrame: 12345, offsetFrames: 480, channels: 1),
      (insert: 2, path: '${dir.path}/Insert 2_1.wav', startFrame: 12345, offsetFrames: 480, channels: 2),
    ]);

    final tracks = c.read(projectProvider).tracks;
    final a = tracks[1].clips.single, b = tracks[2].clips.single;
    expect(a.path, file.path);
    expect(a.info.startFrame, 12345);
    expect(a.offsetFrames, 480);
    expect(a.info.lengthFrames, 96000 - 480);
    expect(a.originalBpm, 0);
    expect(fake.originalBpm[(a.info.id, false)], isNull);
    expect(b.info.startFrame, 12345);
    expect(c.read(recordingProvider).recording, isFalse);

    final h = c.read(historyProvider.notifier);
    expect(h.lastLabel, 'Gravar');
    final depth = h.depth;
    await h.undo();
    expect(h.depth, depth - 1);
    expect(c.read(projectProvider).tracks.expand((t) => t.clips).length, 1);
    expect(file.existsSync(), isTrue);
    h.redo();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(projectProvider).tracks.expand((t) => t.clips).length, 3);
  });

  test('a pass that drops audio shows the buffer hint; an error shows a hint', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    fake.dropped = 128;
    await _stopPass(c, fake, const []);
    expect(c.read(hintProvider), 'Gravação perdeu áudio — aumente o buffer');

    fake.dropped = 0;
    fake.recordStateValue = 0; // the engine plans the next pass
    c.read(projectProvider.notifier).togglePlay();
    fake.recordStateValue = 2;
    c.read(recordingProvider.notifier).tick();
    fake.recordStateValue = 4;
    c.read(projectProvider.notifier).togglePlay();
    await c.read(recordingProvider.notifier).lastCollect;
    expect(c.read(hintProvider), 'Erro ao gravar — disco cheio ou sem permissão');
  });

  test('a lost input ends the pass while playing: the partial take is placed', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    fake.takes = [(insert: 1, path: 'C:/g/Insert 1_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)];
    fake.recordStateValue = 3;
    c.read(recordingProvider.notifier).tick();
    await c.read(recordingProvider.notifier).lastCollect;
    expect(c.read(projectProvider).tracks.expand((t) => t.clips).length, 1);
  });

  test('SONG with loop off goes on past the last clip while recording', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final p = c.read(projectProvider.notifier);
    await p.addFile('C:/s/kick.wav'); // ends at 96000
    p.toggleSongMode();
    _startPass(c, fake);
    fake.pos = 50000;
    c.read(recordingProvider.notifier).tick();
    expect(c.read(projectProvider).isPlaying, isTrue);
    fake.pos = 96000;
    c.read(recordingProvider.notifier).tick();
    expect(c.read(projectProvider).isPlaying, isTrue);
    await _stopPass(c, fake, const []);
  });

  test('document round trip keeps insert inputs; a missing device shows (desconectado)', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final r = c.read(recordingProvider.notifier);
    r.refreshDevices();
    r.setInput(2, 'line-2', 1);
    final doc = ProjectDocument.fromJson(captureDocument(c).toJson());
    final ins = doc.mixer.firstWhere((i) => i.index == 2);
    expect((ins.inputDevice, ins.inputMode, ins.inputName), ('line-2', 1, 'Linha'));

    final fake2 = FakeEngine()..devices = const [];
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    await c2.read(projectFileProvider.notifier).replayForTest(doc, const {});
    expect(c2.read(recordingProvider.notifier).inputLabel(2), 'Linha — canal 2 (desconectado)');

    final fake3 = FakeEngine();
    final c3 = _container(fake3);
    addTearDown(c3.dispose);
    await c3.read(projectFileProvider.notifier).replayForTest(doc, const {});
    expect(fake3.inputs[2], (id: 'line-2', mode: 1));
    await c3.read(projectFileProvider.notifier).newProject();
    expect(fake3.inputs[2], (id: null, mode: 0));
    expect(c3.read(recordingProvider).inputs, isEmpty);
  });

  test('recorded takes are bundled as samples; record folder follows the project', () async {
    final dir = Directory.systemTemp.createTempSync('musian_rec');
    addTearDown(() => dir.deleteSync(recursive: true));
    final take = File('${dir.path}/Insert 1_1.wav')..writeAsBytesSync([1, 2, 3]);
    final fake = FakeEngine();
    final c = _container(fake, savePaths: ['${dir.path}/song.musian']);
    addTearDown(c.dispose);
    c.read(projectFileProvider);
    c.read(recordingProvider);
    expect(fake.recordFolder, '');
    _startPass(c, fake);
    await _stopPass(c, fake,
        [(insert: 1, path: take.path, startFrame: 0, offsetFrames: 0, channels: 1)]);
    expect(captureDocument(c).samples.values, contains(take.path));
    expect(await c.read(projectFileProvider.notifier).save(), isTrue);
    expect(fake.recordFolder, '${dir.path}${Platform.pathSeparator}Gravações');
    await c.read(projectFileProvider.notifier).newProject();
    expect(fake.recordFolder, '');
  });

  test('New during a live pass places nothing in the new project', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    fake.takes = [(insert: 1, path: 'C:/g/Insert 1_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)];
    fake.recordStateValue = 3;
    await c.read(projectFileProvider.notifier).newProject();
    await c.read(recordingProvider.notifier).lastCollect;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(c.read(projectProvider).tracks.expand((t) => t.clips), isEmpty);
    expect(c.read(historyProvider.notifier).lastLabel, isNull);
    expect(c.read(recordingProvider).recording, isFalse);
  });

  test('undo right after redo of Gravar removes the restored clips', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    await _stopPass(c, fake, [
      (insert: 1, path: 'C:/g/a_1.wav', startFrame: 0, offsetFrames: 0, channels: 1),
      (insert: 2, path: 'C:/g/b_1.wav', startFrame: 0, offsetFrames: 0, channels: 1),
    ]);
    final h = c.read(historyProvider.notifier);
    int n() => c.read(projectProvider).tracks.expand((t) => t.clips).length;
    for (var k = 0; k < 3; k++) {
      await h.undo();
      expect(n(), 0);
      h.redo();
      await h.undo(); // immediately, before the restore finished
      expect(n(), 0);
      h.redo();
    }
    await h.undo();
    h.redo();
    await h.undo();
    h.redo();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(n(), 2);
  });

  test('takes finishing after New are discarded, never placed later', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    await c.read(projectFileProvider.notifier).newProject(); // writer still draining
    fake.takes = [(insert: 1, path: 'C:/g/Insert 1_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)];
    fake.recordStateValue = 3;
    await c.read(recordingProvider.notifier).lastCollect;
    expect(fake.recordTakes(), isEmpty);
    expect(c.read(hintProvider), 'Gravação descartada');
    // A later pass in the new project gets only its own takes.
    _startPass(c, fake);
    await _stopPass(c, fake, const []);
    expect(c.read(projectProvider).tracks.expand((t) => t.clips), isEmpty);
    expect(c.read(historyProvider.notifier).lastLabel, isNull);
  });

  test('a Gravar redo still restoring is dropped by New', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    await _stopPass(c, fake,
        [(insert: 1, path: 'C:/g/a_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)]);
    final h = c.read(historyProvider.notifier);
    await h.undo();
    h.redo(); // restore in flight
    await c.read(projectFileProvider.notifier).newProject();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.read(projectProvider).tracks.expand((t) => t.clips), isEmpty);
    await h.undo();
    expect(c.read(projectProvider).tracks.expand((t) => t.clips), isEmpty);
  });

  test('export is refused while a pass is live', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    await c.read(exportProvider.notifier).start();
    expect(fake.exportStarts, isEmpty);
    expect(c.read(hintProvider), 'Pare a gravação antes de exportar');
  });

  test('an empty take is skipped', () async {
    final fake = FakeEngine()..clipLength = 0;
    final c = _container(fake);
    addTearDown(c.dispose);
    expect(
        await c.read(projectProvider.notifier).placeTake(
            (insert: 1, path: 'C:/g/e.wav', startFrame: 0, offsetFrames: 10, channels: 1)),
        -1);
    expect(c.read(projectProvider).tracks.expand((t) => t.clips), isEmpty);
  });

  test('a short pass never seen recording is still collected at Stop', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final r = c.read(recordingProvider.notifier);
    r.setInput(1, 'mic-1', 0);
    r.toggleArm(1);
    r.toggleRecord();
    c.read(projectProvider.notifier).togglePlay();
    await _stopPass(c, fake,
        [(insert: 1, path: 'C:/g/s_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)]);
    expect(c.read(projectProvider).tracks.expand((t) => t.clips).length, 1);
  });

  test('Play/Stop with Record off never re-shows an old pass hint', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    fake.dropped = 9;
    await _stopPass(c, fake, const []);
    expect(c.read(hintProvider), kDroppedHint);
    c.read(hintProvider.notifier).clear();
    final p = c.read(projectProvider.notifier);
    for (final rec in [false, true]) {
      if (c.read(recordingProvider).record != rec) c.read(recordingProvider.notifier).toggleRecord();
      p.togglePlay(); // the engine plans no new pass: state stays 3
      c.read(recordingProvider.notifier).tick();
      p.togglePlay();
      await c.read(recordingProvider.notifier).lastCollect;
      expect(c.read(hintProvider), isNull);
    }
    fake.recordStateValue = 4;
    p.togglePlay();
    c.read(recordingProvider.notifier).tick();
    p.togglePlay();
    expect(c.read(hintProvider), isNull);
  });

  test('a pass still finishing at New is discarded in the engine', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _startPass(c, fake);
    await c.read(projectFileProvider.notifier).newProject();
    expect(fake.discards, 1);
    // Much later the writer finishes: its takes never reach the new project.
    fake.takes = [(insert: 1, path: 'C:/g/late_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)];
    fake.recordStateValue = 3;
    expect(fake.recordTakes(), isEmpty);
  });

  test('after the timeout hint the takes are still placed when the writer ends', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    c.read(recordingProvider.notifier).pollTimeout = const Duration(milliseconds: 60);
    _startPass(c, fake);
    c.read(projectProvider.notifier).togglePlay(); // Stop; writer still busy (state 2)
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(c.read(hintProvider), kRecordTimeoutHint);
    fake.takes = [(insert: 1, path: 'C:/g/slow_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)];
    fake.recordStateValue = 3;
    await c.read(recordingProvider.notifier).lastCollect;
    expect(c.read(projectProvider).tracks.expand((t) => t.clips).length, 1);
  });

  testWidgets('disposing mid-wait throws nothing and leaves no timer', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    _startPass(c, fake);
    c.read(projectProvider.notifier).togglePlay(); // Stop; writer busy (state 2)
    final wait = c.read(recordingProvider.notifier).lastCollect!;
    await tester.pump(const Duration(milliseconds: 50));
    c.dispose();
    await tester.pump(const Duration(milliseconds: 100));
    await wait; // completes without a StateError
    // testWidgets fails on any pending timer at the end.
  });

  testWidgets('Mixer strip: input selector (not on Master), arm and monitor buttons', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pumpAndSettle();
    expect(_k('mixInput0'), findsNothing);
    expect(_k('mixInput1'), findsOneWidget);
    await tester.tap(_k('mixInput1'));
    await tester.pumpAndSettle();
    expect(find.text('Microfone (padrão) — canal 1'), findsOneWidget);
    await tester.tap(find.text('Microfone (padrão) — canal 1'));
    await tester.pumpAndSettle();
    expect(fake.inputs[1], (id: 'mic-1', mode: 0));
    await tester.tap(_k('mixArm1'));
    await tester.tap(_k('mixMonitor1'));
    await tester.pump();
    expect(fake.armed[1], isTrue);
    expect(fake.monitor[1], isFalse);
  });

  testWidgets('R and the Record button toggle Record; Contagem toggles count-in', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.pump();
    expect(c.read(recordingProvider).record, isTrue);
    await tester.tap(_k('record'));
    await tester.pump();
    expect(c.read(recordingProvider).record, isFalse);
    await tester.tap(_k('countIn'));
    await tester.pump();
    expect(c.read(recordingProvider).countIn, isTrue);
  });

  group('the folder of the takes', () {
    test('is looked at when Record is turned on', () async {
      final fake = FakeEngine()..folderCheck = 1;
      final c = _container(fake);
      addTearDown(c.dispose);
      c.listen(recordingProvider, (_, _) {});
      c.read(settingsProvider.notifier).setFolder(UserFolder.takes, 'E:/Takes');
      final r = c.read(recordingProvider.notifier)..toggleArm(1);
      r.toggleRecord();
      await pumpEventQueue();
      expect(c.read(hintProvider), allOf(contains('pasta de gravações não está disponível'), contains(r'Documentos\Musian\Gravações')));
      expect(c.read(recordingProvider).record, isTrue);
      c.read(hintProvider.notifier).clear();
      r.toggleRecord();
      await pumpEventQueue();
      expect((fake.folderChecks, c.read(hintProvider)), (1, null));
      fake.folderCheck = 2;
      r.toggleRecord();
      await pumpEventQueue();
      expect(c.read(hintProvider), contains('pouco espaço'));
      r.toggleRecord();
      fake.folderCheck = 0;
      c.read(hintProvider.notifier).clear();
      r.toggleRecord();
      await pumpEventQueue();
      expect(c.read(hintProvider), isNull);
    });

    test('a pass that records elsewhere, or whose file fails, says so while it runs', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      c.listen(recordingProvider, (_, _) {});
      final r = c.read(recordingProvider.notifier);
      _startPass(c, fake);
      r.tick();
      expect(c.read(hintProvider), isNull);
      fake.recordTroubleValue = 1;
      r.tick();
      expect(c.read(hintProvider), kOtherFolderHint);
      c.read(hintProvider.notifier).clear();
      r.tick();
      expect(c.read(hintProvider), isNull); // once
      fake.recordTroubleValue = 3;
      r.tick();
      expect(c.read(hintProvider), kFileFailedHint);
      expect(c.read(recordingProvider).recording, isTrue);
      await _stopPass(c, fake, const []);
      // The next pass tells again.
      fake
        ..recordStateValue = 0
        ..recordTroubleValue = 1;
      c.read(projectProvider.notifier).togglePlay();
      fake.recordStateValue = 2;
      r
        ..tick()
        ..tick();
      expect(c.read(hintProvider), kOtherFolderHint);
    });

    test('is not looked at while no audio would go there', () async {
      final fake = FakeEngine()..folderCheck = 1;
      final c = _container(fake);
      addTearDown(c.dispose);
      c.listen(recordingProvider, (_, _) {});
      final r = c.read(recordingProvider.notifier), kinds = c.read(noteRecordingProvider.notifier);
      r.toggleRecord(); // nothing armed: notes and automation
      await pumpEventQueue();
      expect((fake.folderChecks, c.read(hintProvider)), (0, null));
      kinds.setKinds(audio: false);
      r.toggleArm(1);
      await pumpEventQueue();
      expect((fake.folderChecks, c.read(hintProvider)), (0, null));
      kinds.setKinds(audio: true); // now it is
      await pumpEventQueue();
      expect(fake.folderChecks, 1);
      expect(c.read(hintProvider), contains('Não é possível escrever'));
      r
        ..toggleArm(1)
        ..toggleArm(1);
      await pumpEventQueue();
      expect(fake.folderChecks, 2);
    });

    for (final (what, bits, hint) in [
      ('a write error', 2, kRecordErrorHint),
      ('lost audio', 4, kDroppedHint),
      ('the other folder', 1, kOtherFolderHint),
      ('no trouble', 0, null),
    ]) {
      test('a pass that begins while the last take is written: $what of that one is told', () async {
        final fake = FakeEngine();
        final c = _container(fake);
        addTearDown(c.dispose);
        c.listen(recordingProvider, (_, _) {});
        _startPass(c, fake);
        final r = c.read(recordingProvider.notifier), p = c.read(projectProvider.notifier);
        p.togglePlay(); // Stop: the writer is still at work
        final first = r.lastCollect;
        expect(c.read(recordingProvider).recording, isTrue);
        // Play waited for it, and planned the next pass.
        fake
          ..recordStateValue = 0
          ..recordTroubleBeforeValue = bits;
        p.togglePlay();
        fake.recordStateValue = 2;
        r.tick();
        expect(await first, bits != 2); // a save says that a part is missing
        expect(c.read(hintProvider), hint);
        // It is of the first alone: the second ends well, and a third begins.
        c.read(hintProvider.notifier).clear();
        await _stopPass(c, fake, const []);
        p.togglePlay();
        fake.recordStateValue = 2;
        r.tick();
        await pumpEventQueue();
        expect(c.read(hintProvider), isNull);
        await _stopPass(c, fake, const []);
        expect(c.read(hintProvider), isNull);
      });
    }

    group('the last take is still being written:', () {
      late FakeEngine fake;
      late ProviderContainer c;
      ProjectState p() => c.read(projectProvider.notifier);
      Recording r() => c.read(recordingProvider.notifier);
      const slow = 'A gravação anterior ainda está sendo guardada. Aperte Play de novo em instantes.';

      void begin() {
        fake = FakeEngine();
        c = _container(fake);
        addTearDown(c.dispose);
        c.listen(recordingProvider, (_, _) {});
      }

      void stopSlowly() {
        fake.writerBusy = true;
        p().togglePlay(); // Stop
      }

      void refused() {
        expect(c.read(projectProvider).isPlaying, isFalse);
        expect(fake.playing, isFalse);
        expect(c.read(recordingProvider).record, isTrue);
        expect(c.read(hintProvider), slow);
      }

      Future<void> writerDone() async {
        fake
          ..writerBusy = false
          ..takes = [(insert: 1, path: 'C:/g/slow_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)]
          ..recordStateValue = 3;
        await r().lastCollect;
        expect(c.read(projectProvider).tracks.expand((t) => t.clips), hasLength(1));
      }

      for (final countIn in [false, true]) {
        test('Play does not begin${countIn ? ' its count-in' : ''}, and does once it is done', () async {
          begin();
          _startPass(c, fake);
          if (countIn) r().toggleCountIn();
          stopSlowly();
          p().togglePlay();
          refused();
          r().tick();
          await writerDone();
          expect(c.read(recordingProvider).recording, isFalse);
          fake.recordStateValue = 0;
          p().togglePlay();
          expect(fake.playing, isTrue);
          fake.recordStateValue = countIn ? 1 : 2;
          r().tick();
          expect(c.read(recordingProvider).recording, isTrue);
          await _stopPass(c, fake, const []);
        });
      }

      testWidgets('Space and the toolbar are told so too', (t) async {
        begin();
        await _pump(t, c);
        _startPass(c, fake);
        stopSlowly();
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.space);
        await t.pump();
        refused();
        c.read(hintProvider.notifier).clear();
        await t.tap(_k('play'));
        await t.pump();
        refused();
        fake
          ..writerBusy = false
          ..recordStateValue = 3;
        await t.pump(const Duration(seconds: 20));
      });

      test('"Esperar tocar": the note begins nothing, and Play waits again', () async {
        begin();
        _startPass(c, fake);
        r().toggleCountIn();
        stopSlowly();
        final notes = c.read(noteRecordingProvider.notifier)..toggleWait();
        p().togglePlay();
        expect(c.read(noteRecordingProvider).waiting, isTrue);
        fake.midiQueue.add(const MidiEvent(type: MidiEventType.noteOn, data: 60, value: .5, channel: 1, note: 1));
        c.read(midiInputsProvider.notifier).poll();
        refused();
        expect(c.read(noteRecordingProvider).waiting, isFalse);
        expect(fake.record.countIn, isTrue); // the next pass may count in
        await writerDone();
        p().togglePlay();
        expect(c.read(noteRecordingProvider).waiting, isTrue);
        notes.stopWaiting();
      });

      test('with Record off it plays, and does not look like recording', () async {
        begin();
        _startPass(c, fake);
        stopSlowly();
        r().toggleRecord();
        p().togglePlay();
        expect(c.read(projectProvider).isPlaying, isTrue);
        r().tick();
        expect(c.read(recordingProvider).recording, isFalse);
        expect(r().live, isFalse);
        await writerDone();
        r().tick();
        expect(c.read(projectProvider).isPlaying, isTrue);
        expect(c.read(hintProvider), isNot(slow));
        p().togglePlay();
      });
    });

    test('a pass too short for a tick says so at its end', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      c.listen(recordingProvider, (_, _) {});
      _startPass(c, fake);
      fake.recordTroubleValue = 1;
      await _stopPass(c, fake, const [(insert: 1, path: 'C:/d/Insert 1_1.wav', startFrame: 0, offsetFrames: 0, channels: 1)]);
      expect(c.read(hintProvider), kOtherFolderHint);
    });
  });
}

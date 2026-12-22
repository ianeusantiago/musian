import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/midi_file.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/audio_editor.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/export.dart';
import 'package:musian/state/force_exit.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/midi_io.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/templates.dart';
import 'package:musian/state/track_commands.dart';
import 'package:musian/ui/shell/browser_panel.dart';

import 'fake_engine.dart';

/// Writes and reads wait for [gate], like a big project on a slow disk.
class _SlowFile extends ProjectFile {
  Completer<void>? gate;
  bool fail = false;

  @override
  Future<SaveResult> writeDocument(String path, ProjectDocument doc) async {
    // Automatic copies are not what these tests hold back.
    if (!path.contains('autosave')) {
      await gate?.future;
      if (fail) throw const FileSystemException('disk full');
    }
    return super.writeDocument(path, doc);
  }
}

class _Env {
  _Env(this.dir) {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      appDataRootProvider.overrideWithValue(() async => Directory('${dir.path}/data')),
      autosaveTimerProvider.overrideWithValue((_, _) => Timer(Duration.zero, () {})),
      projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      projectFileProvider.overrideWith(() => file),
      projectSavePickerProvider.overrideWithValue((_) => savePick()),
      projectOpenPickerProvider.overrideWithValue(() => openPick()),
      midiOpenPickerProvider.overrideWithValue(() async => '${dir.path}/m.mid'),
      exportSavePickerProvider.overrideWithValue((_) async => '${dir.path}/out.wav'),
      windowTitleProvider.overrideWithValue((_) {}),
      forceExitProvider.overrideWithValue(() => forced++),
    ]);
  }
  final Directory dir;
  final fake = FakeEngine();
  final file = _SlowFile();
  int forced = 0;
  late Future<String?> Function() savePick = () async => '${dir.path}/song.musian';
  late Future<String?> Function() openPick = () async => '${dir.path}/other.musian';
  late final ProviderContainer c;

  Autosave get auto => c.read(autosaveProvider.notifier);
  ProjectFileState get state => c.read(projectFileProvider);
  String? get hint => c.read(hintProvider);
  double get bpm => c.read(projectProvider).bpm;
  void edit(double v) => c.read(projectProvider.notifier).setBpm(v);
}

RecordTake _take(String path) =>
    (insert: 0, path: path, startFrame: 0, offsetFrames: 0, channels: 2);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_guard'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<_Env> open(WidgetTester tester) async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      // A project to open, at 90 BPM.
      final o = _Env(Directory('${dir.path}/o')..createSync());
      o.c.read(projectFileProvider);
      o.edit(90);
      await o.file.writeDocument('${dir.path}/other.musian', captureDocument(o.c));
      o.c.dispose();
      await e.auto.start();
    });
    await tester.pumpWidget(UncontrolledProviderScope(container: e.c, child: const MusianApp()));
    await tester.pump();
    return e;
  }

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 2000 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(done(), isTrue);
    await tester.pump();
  }

  /// A few rounds of real time: nothing more should happen in them.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
  }

  bool shown(String text) => find.text(text).evaluate().isNotEmpty;

  /// The window's close button; the answer lands in the returned list.
  List<AppExitResponse> close() {
    final r = <AppExitResponse>[];
    unawaited(WidgetsBinding.instance.handleRequestAppExit().then(r.add));
    return r;
  }

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(k);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  List<File> copies() {
    final d = Directory('${dir.path}/data/autosave');
    return d.existsSync()
        ? d.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.musian')).toList()
        : [];
  }

  Future<double> copyBpm(WidgetTester tester) async => (await tester.runAsync(() async =>
      (await readMusianFile(copies().single.path, cacheRoot: Directory('${dir.path}/check'))).doc.bpm))!;

  /// What another start of the app would offer.
  Future<int> offers(WidgetTester tester) async => (await tester.runAsync(() async {
        final e = _Env(dir);
        await e.auto.start();
        final n = e.c.read(autosaveProvider).offers.length;
        e.c.dispose();
        return n;
      }))!;

  Future<void> hintsOut(WidgetTester tester) => tester.pump(const Duration(seconds: 61));

  testWidgets('exit: an edit made while Salvar writes is asked about, not dropped', (tester) async {
    final e = await open(tester);
    e.edit(130);
    e.file.gate = Completer();
    final r = close();
    await until(tester, () => shown('Salvar'));
    await tester.tap(find.text('Salvar'));
    await until(tester, () => e.state.busy);
    e.edit(140);
    e.file.gate!.complete();
    await until(tester, () => shown('Não salvar'));
    expect(r, isEmpty);
    await tester.tap(find.text('Cancelar'));
    await until(tester, () => r.isNotEmpty);
    expect(r, [AppExitResponse.cancel]);
    expect(e.bpm, 140);
    expect(e.state.dirty, isTrue);
    // The app goes on: automatic copies still work.
    await tester.runAsync(() async => expect(await e.auto.now(), isTrue));
    expect(await copyBpm(tester), 140);
    await hintsOut(tester);
  });

  testWidgets('exit waits for a Salvar como of a clean project; a failed one stays open', (tester) async {
    final e = await open(tester);
    e.file.gate = Completer();
    unawaited(e.file.saveAs());
    await until(tester, () => e.state.busy);
    final r = close();
    await settle(tester);
    expect(r, isEmpty);
    expect(e.hint, 'Terminando de salvar…');
    expect(close(), isEmpty); // impatient second click
    await settle(tester);
    e.file.gate!.complete();
    await until(tester, () => r.isNotEmpty);
    expect(r, [AppExitResponse.exit]);
    expect(File('${dir.path}/song.musian').existsSync(), isTrue);

    e.file
      ..gate = Completer()
      ..fail = true;
    unawaited(e.file.saveAs());
    await until(tester, () => e.state.busy);
    final r2 = close();
    await settle(tester);
    e.file.gate!.complete();
    await until(tester, () => r2.isNotEmpty);
    expect(r2, [AppExitResponse.cancel]);
    expect(e.hint, 'Não foi possível salvar o projeto');
    await hintsOut(tester);
  });

  testWidgets('exit is refused while the save dialog is open or a WAV is being exported', (tester) async {
    final e = await open(tester);
    final dialog = Completer<String?>();
    e.savePick = () => dialog.future;
    unawaited(e.file.saveAs());
    final r = close();
    await settle(tester);
    expect(r, [AppExitResponse.cancel]);
    expect(e.hint, 'Feche a janela de salvar antes de sair');
    dialog.complete(null);
    await settle(tester);

    unawaited(e.c.read(exportProvider.notifier).start());
    await until(tester, () => e.c.read(exportProvider).running);
    final r2 = close();
    await settle(tester);
    expect(r2, [AppExitResponse.cancel]);
    expect(e.hint, 'Exportação em andamento: espere ou cancele antes de sair');
    e.c.read(exportProvider.notifier).cancel();
    await tester.pump();
    final r3 = close();
    await until(tester, () => r3.isNotEmpty);
    expect(r3, [AppExitResponse.exit]);
    await hintsOut(tester);
  });

  testWidgets('a save that hangs offers to close anyway; the work is offered next time', (tester) async {
    final e = await open(tester);
    e.edit(130);
    await tester.runAsync(e.auto.now);
    e.file.gate = Completer(); // never ends
    final r = close();
    await until(tester, () => shown('Salvar'));
    await tester.tap(find.text('Salvar'));
    await until(tester, () => e.state.busy);
    await tester.pump(const Duration(seconds: 9));
    expect(shown('Fechar mesmo assim'), isFalse);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.textContaining('incompleto'), findsOneWidget);
    await tester.tap(find.text('Esperar'));
    await tester.pump(const Duration(seconds: 11)); // asks again
    await tester.pump();
    await tester.tap(find.text('Fechar mesmo assim'));
    await settle(tester);
    expect(e.forced, 1);
    expect(r, isEmpty);
    await hintsOut(tester);
    await tester.pumpWidget(const SizedBox());
    e.c.dispose();
    expect(await offers(tester), 1);
  });

  testWidgets('the offer to close anyway goes away when the save ends', (tester) async {
    final e = await open(tester);
    e.file.gate = Completer();
    unawaited(e.file.saveAs());
    await until(tester, () => e.state.busy);
    final r = close();
    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    expect(shown('Fechar mesmo assim'), isTrue);
    e.file.gate!.complete();
    await until(tester, () => r.isNotEmpty);
    expect(r, [AppExitResponse.exit]);
    expect(shown('Fechar mesmo assim'), isFalse);
    expect(e.forced, 0);
    await hintsOut(tester);
  });

  testWidgets('a refusal repeated after 10 s offers to close anyway', (tester) async {
    final e = await open(tester);
    unawaited(e.c.read(exportProvider.notifier).start());
    await until(tester, () => e.c.read(exportProvider).running);
    final r = close();
    await tester.pump(const Duration(seconds: 5));
    final r2 = close();
    await tester.pump();
    expect([...r, ...r2], [AppExitResponse.cancel, AppExitResponse.cancel]);
    expect(shown('Fechar mesmo assim'), isFalse);
    await tester.pump(const Duration(seconds: 6));
    close();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Fechar mesmo assim'));
    await settle(tester);
    expect(e.forced, 1);
    e.c.read(exportProvider.notifier).cancel();
    await hintsOut(tester);
  });

  testWidgets('an Abrir dialog that never answers does not lock the app in', (tester) async {
    final e = await open(tester);
    e.openPick = () => Completer<String?>().future;
    await ctrl(tester, LogicalKeyboardKey.keyO);
    final r = close();
    await tester.pump();
    expect(r, [AppExitResponse.cancel]);
    expect(e.hint, isNotNull); // says why
    await tester.pump(const Duration(seconds: 11));
    close();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Fechar mesmo assim'));
    await settle(tester);
    expect(e.forced, 1);
    await hintsOut(tester);
  });

  testWidgets('closing during a recording asks, keeps the take, then asks to save', (tester) async {
    final e = await open(tester);
    final p = e.c.read(projectProvider.notifier);
    e.c.read(recordingProvider.notifier).toggleRecord();
    p.togglePlay();
    e.fake.recordStateValue = 2;
    await tester.pump(const Duration(milliseconds: 50));
    expect(e.c.read(recordingProvider).recording, isTrue);

    final r = close();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Cancelar'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(r, [AppExitResponse.cancel]);
    expect(e.c.read(projectProvider).isPlaying, isTrue); // still recording
    expect(e.c.read(recordingProvider).recording, isTrue);

    final r2 = close();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Parar e manter'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(e.c.read(projectProvider).isPlaying, isFalse);
    expect(shown('Não salvar'), isFalse); // the writer is still busy
    e.fake
      ..takes = [_take('${dir.path}/take.wav')]
      ..recordStateValue = 3;
    await tester.pump(const Duration(milliseconds: 50));
    await until(tester, () => shown('Não salvar'));
    expect(e.c.read(projectProvider).tracks.expand((t) => t.clips), hasLength(1));
    await tester.tap(find.text('Salvar'));
    await until(tester, () => r2.isNotEmpty);
    expect(r2, [AppExitResponse.exit]);
    await hintsOut(tester);
  });

  group('a recording is asked about and its take kept by', () {
    Future<void> menu(WidgetTester tester, List<Finder> items) async {
      await tester.tap(find.text('Arquivo'));
      await tester.pump(const Duration(milliseconds: 300));
      for (final f in items) {
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    final actions = <String, Future<void> Function(WidgetTester)>{
      'Novo': (t) => ctrl(t, LogicalKeyboardKey.keyN),
      'Abrir': (t) => ctrl(t, LogicalKeyboardKey.keyO),
      'Recentes': (t) => menu(t, [find.byKey(const Key('recent-0'))]),
      'a template': (t) => menu(t, [find.text('Novo a partir de modelo'), find.text('Base')]),
      'a MIDI import': (t) => menu(t, [find.text('Importar MIDI…')]),
    };
    for (final MapEntry(key: name, value: act) in actions.entries) {
      testWidgets(name, (tester) async {
        final e = await open(tester);
        final import = name == 'a MIDI import';
        File('${dir.path}/m.mid').writeAsBytesSync(encodeMidi(MidiSong(tracks: [
          MidiTrack(name: 'A', notes: [MidiNote(start: 0, length: 24, pitch: 60, velocity: 100)]),
        ])));
        await tester.runAsync(() async {
          await e.c.read(templatesProvider.notifier).save('Base');
          expect(await e.file.open('${dir.path}/other.musian'), isTrue);
        });
        final p = e.c.read(projectProvider.notifier);
        int clips() => e.c.read(projectProvider).tracks.expand((t) => t.clips).length;
        e.c.read(recordingProvider.notifier).toggleRecord();
        p.togglePlay();
        e.fake.recordStateValue = 2;
        await tester.pump(const Duration(milliseconds: 50));

        await act(tester);
        await tester.pump();
        await tester.tap(find.text('Cancelar'));
        await tester.pump(const Duration(milliseconds: 50));
        expect(e.c.read(projectProvider).isPlaying, isTrue);
        expect(e.c.read(recordingProvider).recording, isTrue);
        expect(e.fake.discards, 1); // the opening above, none since

        await act(tester);
        await tester.pump();
        await tester.tap(find.text('Parar e manter'));
        await tester.pump(const Duration(milliseconds: 50));
        e.fake
          ..takes = [_take('${dir.path}/take.wav')]
          ..recordStateValue = 3;
        await tester.pump(const Duration(milliseconds: 50));
        if (import) {
          await until(tester, () => e.c.read(channelRackProvider).isNotEmpty);
          expect(clips(), 1);
        } else {
          await until(tester, () => shown('Não salvar'));
          expect(clips(), 1);
          await tester.tap(find.text('Não salvar'));
          await until(tester, () => clips() == 0 && !e.state.busy);
          expect(e.state.dirty, isFalse);
        }
        // The safety copy has the take too.
        final doc = (await tester.runAsync(() async =>
            (await readMusianFile(copies().single.path, cacheRoot: Directory('${dir.path}/check'))).doc))!;
        expect(doc.tracks.expand((t) => t.clips), hasLength(1));
        await hintsOut(tester);
      });
    }

    testWidgets('Abrir, also when it began with the dialog open', (tester) async {
      final e = await open(tester);
      final picked = Completer<String?>();
      e.openPick = () => picked.future;
      await ctrl(tester, LogicalKeyboardKey.keyO);
      await tester.pump();
      e.c.read(recordingProvider.notifier).toggleRecord();
      e.c.read(projectProvider.notifier).togglePlay();
      e.fake.recordStateValue = 2;
      await tester.pump(const Duration(milliseconds: 50));
      picked.complete('${dir.path}/other.musian');
      await until(tester, () => shown('Parar e manter'));
      await tester.tap(find.text('Cancelar'));
      await settle(tester);
      expect(e.c.read(projectProvider).isPlaying, isTrue);
      expect(e.fake.discards, 0);
      await hintsOut(tester);
    });

    testWidgets('an opening whose file was still being read', (tester) async {
      final e = await open(tester);
      final opening = (await tester.runAsync(() async {
        final o = e.file.open('${dir.path}/other.musian');
        e.c.read(recordingProvider.notifier).toggleRecord();
        e.c.read(projectProvider.notifier).togglePlay();
        e.fake.recordStateValue = 2;
        return await o;
      }))!;
      expect(opening, isFalse);
      expect(e.fake.discards, 0);
      expect(e.hint, 'O projeto mudou enquanto o outro era aberto: nada foi aberto');
      await hintsOut(tester);
    });

    testWidgets('Novo, which stays when the take cannot be placed', (tester) async {
      final e = await open(tester);
      e.edit(130);
      e.c.read(recordingProvider.notifier).toggleRecord();
      e.c.read(projectProvider.notifier).togglePlay();
      e.fake.recordStateValue = 2;
      await tester.pump(const Duration(milliseconds: 50));
      await ctrl(tester, LogicalKeyboardKey.keyN);
      await tester.pump();
      await tester.tap(find.text('Parar e manter'));
      e.fake.recordStateValue = 4; // the writer failed, no take
      await tester.pump(const Duration(milliseconds: 100));
      await settle(tester);
      expect(shown('Não salvar'), isFalse);
      expect(e.bpm, 130);
      expect(e.hint, kRecordErrorHint);
      await hintsOut(tester);
    });
  });

  // 120 BPM, 60 from tick 384 (frame 96000): frame 288000 is tick 768.
  for (final how in ['closing', 'Novo', 'Abrir']) {
    testWidgets('a take kept by $how lands on its track and tick under a tempo map', (tester) async {
      final e = await open(tester);
      File('${dir.path}/take.wav').writeAsBytesSync([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits]);
      final p = e.c.read(projectProvider.notifier);
      final autos = e.c.read(automationsProvider.notifier)..createTempoClip(); // on track 1
      autos.setPoints(e.c.read(automationsProvider).single.id, [
        AutoPoint(0, tempoNorm(120), type: CurveType.hold),
        AutoPoint(384, tempoNorm(60), type: CurveType.hold),
        AutoPoint(1536, tempoNorm(60)),
      ]);
      e.c.read(historyProvider.notifier).run(SetTrackPropsCommand(p.ensureTrack(1), 'Lock track', locked: true));
      e.c.read(recordingProvider.notifier).toggleRecord();
      p.togglePlay();
      e.fake.recordStateValue = 2;
      await tester.pump(const Duration(milliseconds: 50));
      final r = how == 'closing' ? close() : null;
      if (how == 'Novo') await ctrl(tester, LogicalKeyboardKey.keyN);
      if (how == 'Abrir') await ctrl(tester, LogicalKeyboardKey.keyO);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.text('Parar e manter'));
      await tester.pump(const Duration(milliseconds: 50));
      e.fake
        ..takes = [(insert: 1, path: '${dir.path}/take.wav', startFrame: 288000, offsetFrames: 500, channels: 2)]
        ..recordStateValue = 3;
      await tester.pump(const Duration(milliseconds: 50));
      await until(tester, () => shown('Não salvar'));

      (int, ClipModel) take(_Env e) => [
            for (final (i, t) in e.c.read(projectProvider).tracks.indexed)
              for (final x in t.clips)
                if (!x.isAutomation) (i, x),
          ].single;
      void placed(_Env e) {
        final (lane, x) = take(e);
        expect(lane, 2);
        expect(e.c.read(projectProvider.notifier).startTick(x), closeTo(768, 1e-3));
        expect(x.offsetFrames, 500);
        expect(e.fake.clips[x.info.id]!.startFrame, 288000);
        expect(e.fake.clips[x.info.id]!.trackId, x.info.trackId);
      }

      placed(e);
      await tester.tap(find.text('Salvar'));
      await until(tester, () => r != null ? r.isNotEmpty : e.fake.tempoMap.isEmpty && !e.state.busy);
      final again = _Env(dir);
      addTearDown(again.c.dispose);
      again.c.read(projectFileProvider);
      expect(await tester.runAsync(() => again.file.open('${dir.path}/song.musian')), isTrue);
      placed(again);
      await hintsOut(tester);
    });
  }

  group('an undo still loading its audio', () {
    /// A saved project with a clip deleted and the undo of that under way.
    Future<_Env> undoing(WidgetTester tester) async {
      final e = await open(tester);
      final wav = File('${dir.path}/kick.wav')..writeAsBytesSync(List.filled(64, 1));
      await tester.runAsync(() async {
        await e.c.read(projectProvider.notifier).addFile(wav.path);
        final h = e.c.read(historyProvider.notifier);
        h.run(DeleteClipsCommand([e.c.read(projectProvider).tracks.last.clips.single.info.id]));
        await e.file.saveAs();
      });
      expect(e.state.dirty, isFalse);
      e.fake.loadGate = Completer();
      unawaited(e.c.read(historyProvider.notifier).undo());
      await settle(tester);
      return e;
    }

    int clips(_Env e) => e.c.read(projectProvider).tracks.expand((t) => t.clips).length;

    testWidgets('holds Novo back, which then asks about it', (tester) async {
      final e = await undoing(tester);
      await ctrl(tester, LogicalKeyboardKey.keyN);
      await settle(tester);
      expect(e.state.path, isNotNull);
      e.fake.loadGate!.complete();
      await until(tester, () => shown('Não salvar'));
      expect(clips(e), 1);
      await tester.tap(find.text('Não salvar'));
      await until(tester, () => e.state.path == null);
      expect(clips(e), 0);
      expect(e.state.dirty, isFalse);
      expect(e.c.read(historyProvider).canRedo, isFalse);
      await hintsOut(tester);
    });

    testWidgets('holds the closing back, which then asks about it', (tester) async {
      final e = await undoing(tester);
      final r = close();
      await settle(tester);
      expect(r, isEmpty);
      e.fake.loadGate!.complete();
      await until(tester, () => shown('Não salvar'));
      await tester.tap(find.text('Cancelar'));
      await until(tester, () => r.isNotEmpty);
      expect(r, [AppExitResponse.cancel]);
      expect(clips(e), 1);
      await hintsOut(tester);
    });

    testWidgets('that hangs lets the window be forced, naming it', (tester) async {
      final e = await undoing(tester);
      final r = close();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.textContaining('o que está sendo desfeito ou refeito'), findsOneWidget);
      await tester.tap(find.text('Fechar mesmo assim'));
      await settle(tester);
      expect(e.forced, 1);
      // Without that it is given up in the end, and closing goes back to normal.
      for (var i = 0; i < 19; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await settle(tester);
      expect(r, [AppExitResponse.cancel]);
      expect(e.hint, kUndoIncompleteHint);
      e.fake.loadGate!.complete();
      await settle(tester);
      expect(clips(e), 0);
      await hintsOut(tester);
    });

    testWidgets('is waited for by a MIDI import', (tester) async {
      final e = await undoing(tester);
      File('${dir.path}/m.mid').writeAsBytesSync(encodeMidi(MidiSong(tracks: [
        MidiTrack(name: 'A', notes: [MidiNote(start: 0, length: 24, pitch: 60, velocity: 100)]),
      ])));
      await tester.tap(find.text('Arquivo'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Importar MIDI…'));
      await settle(tester);
      expect(e.c.read(channelRackProvider), isEmpty);
      e.fake.loadGate!.complete();
      await until(tester, () => e.c.read(channelRackProvider).isNotEmpty);
      expect(clips(e), 1);
      await hintsOut(tester);
    });
  });

  group('closing names what is not saved:', () {
    /// Rounds of the fake clock, with room for real work.
    Future<void> seconds(WidgetTester tester, int n) async {
      for (var i = 0; i < n * 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await settle(tester);
    }

    int clips(_Env e) => e.c.read(projectProvider).tracks.expand((t) => t.clips).length;

    /// A saved project whose recording was stopped; the writer never ends.
    Future<_Env> stuckTake(WidgetTester tester) async {
      final e = await open(tester);
      await tester.runAsync(() => e.file.saveAs());
      e.c.read(recordingProvider.notifier).toggleRecord();
      e.c.read(projectProvider.notifier).togglePlay();
      e.fake.recordStateValue = 2;
      await tester.pump(const Duration(milliseconds: 50));
      e.c.read(projectProvider.notifier).togglePlay(); // a normal Stop
      await tester.pump(const Duration(milliseconds: 50));
      return e;
    }

    Future<void> end(WidgetTester tester, _Env e) async {
      e.fake.recordStateValue = 3;
      await seconds(tester, 1);
      await hintsOut(tester);
    }

    testWidgets('a take whose writer hangs for minutes', (tester) async {
      final e = await stuckTake(tester);
      await seconds(tester, 5);
      expect(e.hint, kRecordTimeoutHint);
      await seconds(tester, 180);
      expect(e.c.read(recordingProvider.notifier).unplaced, isTrue);
      expect(e.state.dirty, isFalse);
      final r = close();
      await seconds(tester, 11);
      expect(r, isEmpty);
      expect(find.textContaining('a gravação que ainda não entrou no projeto'), findsOneWidget);
      expect(find.textContaining('cópia automática'), findsNothing); // the project is saved
      await tester.tap(find.text('Esperar'));
      await seconds(tester, 1);
      // It ends after all: the take is placed, and closing asks to save it.
      e.fake
        ..takes = [_take('${dir.path}/take.wav')]
        ..recordStateValue = 3;
      await seconds(tester, 1);
      await until(tester, () => shown('Não salvar'));
      expect(clips(e), 1);
      await tester.tap(find.text('Cancelar'));
      await until(tester, () => r.isNotEmpty);
      expect(r, [AppExitResponse.cancel]);
      expect(e.forced, 0);
      await end(tester, e);
    });

    testWidgets('and is forced only by saying so', (tester) async {
      final e = await stuckTake(tester);
      final r = close();
      await seconds(tester, 11);
      await tester.tap(find.text('Fechar mesmo assim'));
      await settle(tester);
      expect(e.forced, 1);
      expect(r, isEmpty);
      // Not closed cleanly: the app still makes copies.
      e.edit(130);
      await tester.runAsync(() async => expect(await e.auto.now(), isTrue));
      await end(tester, e);
      await until(tester, () => shown('Não salvar'));
      await tester.tap(find.text('Cancelar'));
      await end(tester, e);
    });

    testWidgets('Novo gives up on a take that hangs, and keeps it', (tester) async {
      final e = await stuckTake(tester);
      await ctrl(tester, LogicalKeyboardKey.keyN);
      await seconds(tester, 11);
      expect(e.hint, kRecordTimeoutHint);
      expect(e.fake.discards, 0);
      expect(e.state.path, isNotNull);
      e.fake.takes = [_take('${dir.path}/take.wav')];
      await end(tester, e);
      expect(clips(e), 1);
    });

    testWidgets('changes in the audio editor', (tester) async {
      final e = await open(tester);
      await tester.runAsync(() async {
        await e.c.read(projectProvider.notifier).addFile('C:/s/kick.wav');
        await e.file.saveAs();
        final id = e.c.read(projectProvider).tracks.last.clips.single.info.id;
        await e.c.read(audioEditorProvider.notifier).openClip(id);
      });
      e.c.read(audioEditorProvider.notifier)
        ..selectAll()
        ..apply(0);
      expect(e.c.read(audioEditorProvider)!.dirty, isTrue);
      expect(e.state.dirty, isFalse);
      e.file.gate = Completer();
      unawaited(e.file.saveAs());
      await until(tester, () => e.state.busy);
      final r = close();
      await seconds(tester, 11);
      expect(find.textContaining('as edições de "kick" no editor de áudio'), findsOneWidget);
      await tester.tap(find.text('Fechar mesmo assim'));
      await settle(tester);
      expect(e.forced, 1);
      e.edit(130);
      e.file.gate!.complete();
      await until(tester, () => shown('Aplicar alterações?'));
      await tester.runAsync(() async => expect(await e.auto.now(), isTrue));
      await tester.tap(find.text('Cancelar'));
      await until(tester, () => r.isNotEmpty);
      await hintsOut(tester);
    });

    testWidgets('no offer to close while a name for the file is being chosen', (tester) async {
      final e = await open(tester);
      final pick = Completer<String?>();
      e.savePick = () => pick.future;
      e.edit(130);
      e.file.gate = Completer();
      final r = close();
      await until(tester, () => shown('Salvar'));
      await tester.tap(find.text('Salvar'));
      await seconds(tester, 30);
      expect(shown('Fechar mesmo assim'), isFalse);
      // From here on it is the writing that counts.
      pick.complete('${dir.path}/song.musian');
      await until(tester, () => e.state.busy);
      await seconds(tester, 8);
      expect(shown('Fechar mesmo assim'), isFalse);
      await seconds(tester, 3);
      expect(shown('Fechar mesmo assim'), isTrue);
      expect(find.textContaining('as alterações do projeto'), findsOneWidget);
      e.file.gate!.complete();
      await until(tester, () => r.isNotEmpty);
      expect(r, [AppExitResponse.exit]);
      await hintsOut(tester);
    });
  });

  testWidgets('closing the window ends the session: nothing is offered next time', (tester) async {
    final e = await open(tester);
    e.edit(130);
    await tester.runAsync(e.auto.now);
    expect(copies(), hasLength(1));
    final r = close();
    await until(tester, () => shown('Não salvar'));
    await tester.tap(find.text('Não salvar'));
    await until(tester, () => r.isNotEmpty);
    expect(r, [AppExitResponse.exit]);
    await hintsOut(tester);
    await tester.pumpWidget(const SizedBox());
    e.c.dispose(); // the process ends
    expect(await offers(tester), 0);
  });

  testWidgets('Abrir: work done while the dialog is open is asked about', (tester) async {
    final e = await open(tester);
    var dialog = Completer<String?>();
    e.openPick = () => dialog.future;
    await ctrl(tester, LogicalKeyboardKey.keyO); // clean: no question
    e.edit(150);
    dialog.complete('${dir.path}/other.musian');
    await until(tester, () => shown('Não salvar'));
    await tester.tap(find.text('Cancelar'));
    await settle(tester);
    expect(e.bpm, 150);
    expect(e.state.path, isNull);

    // Agreed twice: before the dialog, and again for what came after.
    dialog = Completer();
    await ctrl(tester, LogicalKeyboardKey.keyO);
    await until(tester, () => shown('Não salvar'));
    await tester.tap(find.text('Não salvar'));
    await tester.pump();
    e.edit(155);
    dialog.complete('${dir.path}/other.musian');
    await until(tester, () => shown('Não salvar'));
    await tester.tap(find.text('Não salvar'));
    await until(tester, () => e.bpm == 90 && !e.state.busy);
    expect(e.state.path, '${dir.path}/other.musian');
    expect(await copyBpm(tester), 155);
    await hintsOut(tester);
  });

  testWidgets('an edit made while a project is being read is kept', (tester) async {
    final e = await open(tester);
    await tester.runAsync(() async {
      final opening = e.file.open('${dir.path}/other.musian');
      e.edit(170);
      expect(await opening, isFalse);
    });
    expect(e.bpm, 170);
    expect(e.state.dirty, isTrue);
    expect(e.state.busy, isFalse);
    expect(e.hint, 'O projeto mudou enquanto o outro era aberto: nada foi aberto');
    await hintsOut(tester);
  });

  testWidgets('nothing is saved from a half-open project', (tester) async {
    final e = await open(tester);
    var asked = false;
    e.savePick = () async {
      asked = true;
      return '${dir.path}/half.musian';
    };
    await tester.runAsync(() async {
      final opening = e.file.open('${dir.path}/other.musian');
      expect(await e.file.saveAs(), isFalse);
      expect(await e.c.read(templatesProvider.notifier).save('meio'), TemplateSave.failed);
      expect(await opening, isTrue);
    });
    expect(asked, isFalse);
    expect(e.c.read(templatesProvider), isEmpty);
    await hintsOut(tester);
  });

  group('safety copy before', () {
    testWidgets('Abrir', (tester) async {
      final e = await open(tester);
      e.edit(161);
      await ctrl(tester, LogicalKeyboardKey.keyO);
      await until(tester, () => shown('Não salvar'));
      await tester.tap(find.text('Não salvar'));
      await until(tester, () => e.bpm == 90);
      expect(await copyBpm(tester), 161);
      await hintsOut(tester);
    });

    testWidgets('a template', (tester) async {
      final e = await open(tester);
      await tester.runAsync(() => e.c.read(templatesProvider.notifier).save('Base'));
      e.edit(162);
      await tester.pump();
      await tester.tap(find.text('Arquivo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Novo a partir de modelo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Base'));
      await until(tester, () => shown('Não salvar'));
      await tester.tap(find.text('Não salvar'));
      await until(tester, () => e.bpm == 120 && !e.state.busy);
      expect(await copyBpm(tester), 162);
      await hintsOut(tester);
    });

    testWidgets('a MIDI import', (tester) async {
      final e = await open(tester);
      File('${dir.path}/m.mid').writeAsBytesSync(encodeMidi(MidiSong(tracks: [
        MidiTrack(name: 'A', notes: [MidiNote(start: 0, length: 24, pitch: 60, velocity: 100)]),
      ])));
      e.edit(163);
      await tester.runAsync(() async => expect(await e.c.read(midiIoProvider).importFile(), isTrue));
      expect(await copyBpm(tester), 163);
      final doc = (await tester.runAsync(() async =>
          (await readMusianFile(copies().single.path, cacheRoot: Directory('${dir.path}/check'))).doc))!;
      expect(doc.channels, isEmpty); // as it was before the import
      await hintsOut(tester);
    });

    testWidgets('a WAV export', (tester) async {
      final e = await open(tester);
      e.edit(164);
      await tester.runAsync(() async {
        await e.c.read(exportProvider.notifier).start();
        await e.auto.idle;
      });
      expect(await copyBpm(tester), 164);
      e.c.read(exportProvider.notifier).cancel();
      await hintsOut(tester);
    });
  });

  test('open and folder dialogs lock the main window', () async {
    final p = _RecordingPicker();
    final before = FilePickerPlatform.instance;
    FilePickerPlatform.instance = p;
    addTearDown(() => FilePickerPlatform.instance = before);
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await c.read(projectOpenPickerProvider)();
    await c.read(midiOpenPickerProvider)();
    await c.read(audioPickerProvider)();
    await c.read(folderPickerProvider)();
    expect(p.locked, [true, true, true, true]);
  });
}

class _RecordingPicker extends FilePickerPlatform {
  final locked = <bool>[];

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    locked.add(windowsOptions.lockParentWindow);
    return null;
  }

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    locked.add(windowsOptions.lockParentWindow);
    return null;
  }
}

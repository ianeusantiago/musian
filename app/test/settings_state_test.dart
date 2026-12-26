import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/audio_output.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_info.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/startup.dart';
import 'package:musian/state/templates.dart';
import 'package:musian/theme/musian_palette.dart';
import 'package:musian/theme/settings.dart';
import 'package:path/path.dart' as p;

import 'fake_engine.dart';

class _Timer implements Timer {
  _Timer(this.every, this.f);
  final Duration every;
  final void Function(Timer) f;
  @override
  bool isActive = true;
  @override
  int tick = 0;
  @override
  void cancel() => isActive = false;
}

/// One Musian over the shared data folder.
class _App {
  _App(Directory dir, {FakeEngine? engine, this.savePath, bool watch = true}) : fake = engine ?? FakeEngine() {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      appDataRootProvider.overrideWithValue(() async => Directory(p.join(dir.path, 'data'))),
      documentsRootProvider.overrideWithValue(() async => Directory(p.join(dir.path, 'docs'))),
      projectCacheRootProvider.overrideWithValue(() async => Directory(p.join(dir.path, 'cache'))),
      projectSavePickerProvider.overrideWithValue((_) async => savePath),
      windowTitleProvider.overrideWithValue((_) {}),
      autosaveTimerProvider.overrideWithValue((d, f) {
        timers.add(_Timer(d, f));
        return timers.last;
      }),
    ]);
    // Watched by the app all the time: without a listener they would sleep.
    if (watch) {
      for (final x in [recordingProvider, autosaveProvider, projectFileProvider, musianFoldersProvider]) {
        c.listen(x, (_, _) {});
      }
    }
  }
  final FakeEngine fake;
  final timers = <_Timer>[];
  String? savePath;
  late final ProviderContainer c;

  AppSettingsStore get store => c.read(appSettingsProvider.notifier);
  SettingsNotifier get set => c.read(settingsProvider.notifier);
  MusianSettings get settings => c.read(settingsProvider);
  History get history => c.read(historyProvider.notifier);
  ProjectInfos get infos => c.read(projectInfoProvider.notifier);
  ProjectInfo get info => c.read(projectInfoProvider);
  AudioOutput get out => c.read(audioOutputProvider.notifier);

  Future<void> save() async {
    final clock = Stopwatch()..start();
    do {
      await store.flush();
    } while (store.pending && clock.elapsed < const Duration(seconds: 20));
  }
}

OutputStatus _status(OutputState s, String id, String name, [OutputError? e]) => (
      state: s,
      error: e,
      mode: OutputMode.shared,
      bufferFrames: 1056,
      latencyFrames: 1500,
      sampleRate: 48000,
      deviceId: id,
      deviceName: name,
    );

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_set'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<_App> start({FakeEngine? engine, String? savePath, bool watch = true}) async {
    final a = _App(dir, engine: engine, savePath: savePath, watch: watch);
    addTearDown(a.c.dispose);
    await a.store.load();
    return a;
  }

  File settingsFile() => File(p.join(dir.path, 'data', kSettingsFile));

  group('settings', () {
    test('defaults are the values of before', () async {
      final s = (await start()).settings;
      expect((s.themeId, s.glassIntensity, s.stretchSamplesToBpm, s.latencyCompMs),
          (MusianThemeId.labWhite, 1.0, true, 0));
      expect((s.uiScale, s.animations, s.undoLevels, s.startWith, s.hints), (1.0, true, 200, StartWith.empty, true));
      expect((s.output, s.sampleRate), (const OutputChoice(), 48000));
      expect((s.takesFolder, s.projectsFolder, s.presetsFolder), (null, null, null));
      expect((s.autosave, s.autosaveMinutes, s.autosaveKeep), (true, 5, 10));
    });

    test('every value survives a restart', () async {
      final a = await start();
      a.set
        ..setTheme(MusianThemeId.smoke)
        ..setGlassIntensity(.4)
        ..setLatencyCompMs(-30)
        ..setUiScale(1.25)
        ..setAnimations(false)
        ..setUndoLevels(500)
        ..setStartWith(StartWith.template, template: 'Batida')
        ..setHints(false)
        ..setOutput(const OutputChoice(deviceId: 'out-2', mode: OutputMode.exclusive, bufferFrames: 256), name: 'Placa')
        ..setSampleRate(44100)
        ..setFolder(UserFolder.takes, 'D:/takes')
        ..setFolder(UserFolder.projects, 'D:/projetos')
        ..setFolder(UserFolder.presets, 'D:/presets')
        ..setAutosave(false)
        ..setAutosaveMinutes(12)
        ..setAutosaveKeep(30)
        ..addRecentProject('C:/a.musian')
        ..addRecentProject('C:/b.musian');
      await a.save();
      final s = (await start()).settings;
      expect((s.themeId, s.glassIntensity, s.latencyCompMs, s.uiScale, s.animations, s.undoLevels),
          (MusianThemeId.smoke, .4, -30, 1.25, false, 500));
      expect((s.startWith, s.startTemplate, s.hints), (StartWith.template, 'Batida', false));
      expect(s.output, const OutputChoice(deviceId: 'out-2', mode: OutputMode.exclusive, bufferFrames: 256));
      expect((s.outputName, s.sampleRate), ('Placa', 44100));
      expect((s.takesFolder, s.projectsFolder, s.presetsFolder), ('D:/takes', 'D:/projetos', 'D:/presets'));
      expect((s.autosave, s.autosaveMinutes, s.autosaveKeep), (false, 12, 30));
      expect(s.recentProjects, ['C:/b.musian', 'C:/a.musian']);
    });

    test('stretch belongs to the project: another setting keeps it, a restart does not', () async {
      final a = await start();
      a.set.setStretchSamplesToBpm(false);
      a.set.setTheme(MusianThemeId.smoke);
      expect(a.settings.stretchSamplesToBpm, isFalse);
      await a.save();
      expect((await start()).settings.stretchSamplesToBpm, isTrue);
    });

    test('values out of range or of another type read as something usable', () async {
      settingsFile()
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(jsonEncode({
          'version': 1,
          'general': {'theme': 'gone', 'glass': 7, 'scale': 0, 'undoLevels': 5, 'startWith': 3, 'hints': 'no'},
          'audio': {'mode': 'warp', 'buffer': -4, 'rate': 12345, 'latencyComp': 9000, 'device': 5},
          'files': {'autosaveMinutes': 0, 'autosaveKeep': 1, 'takes': '', 'recent': ['a.musian', 4]},
        }));
      final s = (await start()).settings;
      expect((s.themeId, s.glassIntensity, s.uiScale, s.undoLevels, s.startWith, s.hints),
          (MusianThemeId.labWhite, 1.0, .8, 20, StartWith.empty, true));
      expect((s.output, s.sampleRate, s.latencyCompMs), (const OutputChoice(), 48000, 200));
      expect((s.autosaveMinutes, s.autosaveKeep, s.takesFolder), (1, 3, null));
      expect(s.recentProjects, ['a.musian']);
    });

    test('a file of before keeps what it has', () async {
      settingsFile()
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(jsonEncode({
          'version': 1,
          'browser': {'width': 300, 'packs': ['C:/packs']},
          'later': {'x': 1},
        }));
      final a = await start();
      expect(a.settings.themeId, MusianThemeId.labWhite);
      a.set.setTheme(MusianThemeId.smoke);
      await a.save();
      final raw = jsonDecode(settingsFile().readAsStringSync()) as Map;
      expect(raw['browser'], {'width': 300, 'packs': ['C:/packs']});
      expect(raw['later'], {'x': 1});
      expect((raw['general'] as Map)['theme'], 'smoke');
    });

    test('two windows add recent projects', () async {
      final a = await start(), b = await start();
      a.set.addRecentProject('C:/a.musian');
      await a.save();
      b.set.addRecentProject('C:/b.musian');
      await b.save();
      expect((await start()).settings.recentProjects, ['C:/b.musian', 'C:/a.musian']);
    });
  });

  group('what the settings change', () {
    test('undo levels', () async {
      final a = await start();
      a.set.setUndoLevels(20);
      for (var i = 0; i < 30; i++) {
        expect(a.infos.edit(InfoField.title, 't$i'), isTrue);
        a.infos.endEdit();
      }
      expect(a.history.depth, 20);
      a.set.setUndoLevels(1000);
      for (var i = 0; i < 250; i++) {
        a.infos.edit(InfoField.title, 'u$i');
        a.infos.endEdit();
      }
      expect(a.history.depth, 270);
      a.set.setUndoLevels(50);
      expect(a.history.depth, 50);
      await a.history.undo();
      expect(a.info.title, 'u248'); // the oldest ones went
    });

    test('hints off hide what the mouse is over, not messages', () async {
      final a = await start();
      final h = a.c.read(hintProvider.notifier);
      h.tip('Arraste');
      expect(a.c.read(hintProvider), 'Arraste');
      h.clear();
      a.set.setHints(false);
      h.tip('Arraste');
      expect(a.c.read(hintProvider), isNull);
      h.show('Projeto salvo');
      expect(a.c.read(hintProvider), 'Projeto salvo');
      h.clear();
    });

    test('folders: presets and projects move at once, back to the default; nothing is touched', () async {
      final a = await start();
      final mine = Directory(p.join(dir.path, 'mine'))..createSync();
      final old = File(p.join(dir.path, 'docs', 'Musian', 'Presets', 'x.txt'))..createSync(recursive: true);
      final folders = a.c.read(musianFoldersProvider.notifier);
      final before = (await folders.find())!;
      expect(before.presets, p.join(dir.path, 'docs', 'Musian', 'Presets'));
      a.set
        ..setFolder(UserFolder.presets, mine.path)
        ..setFolder(UserFolder.projects, mine.path)
        ..setFolder(UserFolder.takes, mine.path);
      final now = (await folders.find())!;
      expect((now.presets, now.projects, now.recordings), (mine.path, mine.path, mine.path));
      expect((now.copies, now.templates), (before.copies, before.templates));
      a.set.setFolder(UserFolder.presets, null);
      expect((await folders.find())!.presets, before.presets);
      expect(old.existsSync(), isTrue);
      expect(mine.listSync(), isEmpty);
    });

    test('takes go to the chosen folder, else beside the project', () async {
      final a = await start();
      final rec = a.c.read(recordingProvider.notifier);
      rec.setProjectPath(p.join('C:', 'songs', 'a.musian'));
      expect(a.fake.recordFolder, p.join('C:', 'songs', kRecordFolderName));
      a.set.setFolder(UserFolder.takes, 'D:/takes');
      a.c.read(recordingProvider);
      await Future<void>.delayed(Duration.zero);
      expect(a.fake.recordFolder, 'D:/takes');
      rec.setProjectPath(null);
      expect(a.fake.recordFolder, 'D:/takes');
      a.set.setFolder(UserFolder.takes, null);
      await Future<void>.delayed(Duration.zero);
      expect(a.fake.recordFolder, '');
    });

    test('automatic copies: interval, off and on, at once', () async {
      final a = await start();
      a.set.setAutosaveMinutes(7);
      await a.c.read(autosaveProvider.notifier).start();
      expect(a.timers.single.every, const Duration(minutes: 7));
      a.set.setAutosaveMinutes(2);
      await Future<void>.delayed(Duration.zero);
      expect([for (final t in a.timers) t.isActive], [false, true]);
      expect(a.timers.last.every, const Duration(minutes: 2));
      a.set.setAutosave(false);
      await Future<void>.delayed(Duration.zero);
      expect(a.timers.any((t) => t.isActive), isFalse);
      a.set.setAutosave(true);
      await Future<void>.delayed(Duration.zero);
      expect(a.timers.last.isActive, isTrue);
      // Closing ends it for good.
      await a.c.read(autosaveProvider.notifier).closeCleanly();
      a.set.setAutosaveMinutes(9);
      await Future<void>.delayed(Duration.zero);
      expect(a.timers.any((t) => t.isActive), isFalse);
    });

    test('automatic copies: how many', () async {
      final a = await start();
      a.set.setAutosaveKeep(3);
      final auto = a.c.read(autosaveProvider.notifier);
      await auto.start();
      for (var i = 0; i < 6; i++) {
        a.c.read(projectProvider.notifier).setBpm(100.0 + i);
        expect(await auto.now(), isTrue);
      }
      int copies() => Directory(p.join(dir.path, 'data', 'autosave'))
          .listSync(recursive: true)
          .where((f) => f.path.endsWith('.musian'))
          .length;
      expect(copies(), 3);
      a.set.setAutosaveKeep(50);
      for (var i = 0; i < 9; i++) {
        a.c.read(projectProvider.notifier).setBpm(130.0 + i);
        await auto.now();
      }
      expect(copies(), 12);
    });
  });

  group('audio output', () {
    test('a choice is applied and remembered; a refused one changes nothing', () async {
      final a = await start();
      a.fake.outputRefusals[('out-2', OutputMode.exclusive)] = OutputError.inUse;
      expect(await a.out.choose(const OutputChoice(deviceId: 'out-2')), isTrue);
      expect(a.settings.output, const OutputChoice(deviceId: 'out-2'));
      expect(a.settings.outputName, 'Placa USB');
      expect(a.c.read(audioOutputProvider).status.deviceId, 'out-2');
      expect(await a.out.choose(const OutputChoice(deviceId: 'out-2', mode: OutputMode.exclusive)), isFalse);
      expect(a.settings.output, const OutputChoice(deviceId: 'out-2'));
      expect(a.fake.output, const OutputChoice(deviceId: 'out-2'));
      expect(a.c.read(audioOutputProvider).refused, OutputError.inUse);
      expect(await a.out.choose(const OutputChoice()), isTrue);
      expect(a.c.read(audioOutputProvider).refused, isNull);
    });

    test('with the device closed the choice is checked first', () async {
      final a = await start();
      a.fake.suspendDevice();
      a.fake.outputRefusals[('out-2', OutputMode.lowLatency)] = OutputError.rate;
      expect(await a.out.choose(const OutputChoice(deviceId: 'out-2', mode: OutputMode.lowLatency)), isFalse);
      expect(a.c.read(audioOutputProvider).refused, OutputError.rate);
      expect(a.settings.output, const OutputChoice());
      expect(await a.out.choose(const OutputChoice(deviceId: 'out-2')), isTrue);
      expect(a.settings.output.deviceId, 'out-2');
    });

    test('the poll follows a lost device and its return', () async {
      final a = await start();
      a.c.read(projectProvider);
      a.fake.nextOutputStatus = _status(OutputState.lost, '', '', OutputError.missing);
      a.out.poll();
      expect(a.c.read(projectProvider).audioOk, isFalse);
      expect(a.c.read(audioOutputProvider).status.state, OutputState.lost);
      a.fake.nextOutputStatus = _status(OutputState.substitute, 'out-1', 'Alto-falantes', OutputError.missing);
      a.out.poll();
      expect(a.c.read(projectProvider).audioOk, isTrue);
      expect(a.c.read(hintProvider), contains('Alto-falantes'));
      a.fake.nextOutputStatus = _status(OutputState.running, 'out-2', 'Placa USB');
      a.out.poll();
      expect(a.c.read(hintProvider), contains('Placa USB'));
      a.c.read(hintProvider.notifier).clear();
    });

    test('while playing a dead device is replaced without waiting for the poll', () async {
      final a = await start();
      a.c.read(projectProvider);
      a.fake.killDevice();
      a.fake.nextOutputStatus = _status(OutputState.substitute, 'out-1', 'Alto-falantes', OutputError.missing);
      a.out.refresh();
      a.fake.outputs = [a.fake.outputs.first];
      a.c.read(projectProvider.notifier).tick();
      expect(a.c.read(projectProvider).audioOk, isTrue);
      expect(a.c.read(hintProvider), contains('Alto-falantes')); // and says so, list included
      expect(a.c.read(audioOutputProvider).devices, hasLength(1));
      a.c.read(hintProvider.notifier).clear();
      a.fake.killDevice(); // and with nothing to replace it, the notice shows
      a.c.read(projectProvider.notifier).tick();
      expect(a.c.read(projectProvider).audioOk, isFalse);
    });

    test('the engine starts with what was chosen, and the project takes its rate', () async {
      final a = await start();
      a.set
        ..setOutput(const OutputChoice(deviceId: 'out-2', bufferFrames: 960), name: 'Placa USB')
        ..setSampleRate(44100);
      await a.save();
      final b = await start(watch: false);
      await startEngine(b.c);
      expect(b.fake.output, const OutputChoice(deviceId: 'out-2', bufferFrames: 960));
      expect(b.fake.engineRate, 44100);
      expect(b.c.read(projectProvider).sampleRate, 44100);
      expect(b.c.read(projectProvider.notifier).tickFrames(96), 22050);
    });

    test('"Testar som" plays a file and never touches the project', () async {
      final a = await start();
      expect(await a.out.testSound(), isTrue);
      expect(a.fake.filePreview, endsWith('teste-de-som.wav'));
      expect(a.c.read(projectFileProvider).dirty, isFalse);
    });
  });

  group('project tab', () {
    test('a run of typing is one undo step', () async {
      final a = await start();
      a.infos.edit(InfoField.title, 'A');
      a.infos.edit(InfoField.title, 'Ab');
      a.infos.edit(InfoField.title, 'Abc');
      expect((a.info.title, a.history.depth), ('Abc', 1));
      a.infos.edit(InfoField.author, 'Eu');
      expect(a.history.depth, 2);
      await a.history.undo();
      expect((a.info.title, a.info.author), ('Abc', ''));
      await a.history.undo();
      expect(a.info.title, '');
      await a.history.redo();
      expect(a.info.title, 'Abc');
      // Typing after an undo is a new step, not part of the old one.
      a.infos.edit(InfoField.title, 'Abcd');
      expect(a.history.depth, 2);
      expect(a.c.read(projectFileProvider).dirty, isTrue);
    });

    test('pan law: engine, undo, file', () async {
      final a = await start(savePath: p.join(dir.path, 'x.musian'));
      expect(a.infos.setPanLaw(PanLaw.triangular), isTrue);
      expect(a.fake.panLaw, 1);
      a.infos
        ..edit(InfoField.title, 'Noite')
        ..edit(InfoField.author, 'Ana')
        ..edit(InfoField.genre, 'Techno')
        ..edit(InfoField.comments, 'linha 1\nlinha 2');
      expect(await a.c.read(projectFileProvider.notifier).save(), isTrue);
      await a.c.read(projectFileProvider.notifier).newProject();
      expect((a.info, a.fake.panLaw), (const ProjectInfo(), 0));
      expect(await a.c.read(projectFileProvider.notifier).open(p.join(dir.path, 'x.musian')), isTrue);
      expect(a.info,
          const ProjectInfo(title: 'Noite', author: 'Ana', genre: 'Techno', comments: 'linha 1\nlinha 2', panLaw: PanLaw.triangular));
      expect(a.fake.panLaw, 1);
      expect(a.c.read(projectFileProvider).dirty, isFalse);
    });

    test('a project without them writes the same file as before', () async {
      final a = await start();
      final json = captureDocument(a.c).toJson();
      expect(json.keys, isNot(anyOf(contains('info'), contains('panLaw'))));
      expect(json['version'], 3);
      // Damaged or unknown values are ignored.
      final doc = ProjectDocument.fromJson({...json, 'info': 5, 'panLaw': 'x'});
      expect(doc.info, isEmpty);
      expect(doc.panLaw, 0);
      expect(ProjectDocument.fromJson({...json, 'info': {'title': 3, 'author': 'A'}}).info, {'author': 'A'});
    });

    test('BPM and time signature are undo steps', () async {
      final a = await start();
      final project = a.c.read(projectProvider.notifier), marks = a.c.read(markersProvider.notifier);
      expect(project.setBpmUndoable(140), isTrue);
      expect(project.setBpmUndoable(5), isFalse);
      expect((a.c.read(projectProvider).bpm, a.history.depth), (140, 1));
      await a.history.undo();
      expect(a.c.read(projectProvider).bpm, 120);
      expect(marks.setStartSignature(3, 4), isTrue);
      expect(marks.startSignature, (3, 4));
      expect(marks.setStartSignature(7, 8), isTrue);
      expect(a.c.read(markersProvider), hasLength(1));
      expect(marks.setStartSignature(4, 4), isTrue);
      expect(a.c.read(markersProvider), isEmpty);
      await a.history.undo();
      expect(marks.startSignature, (7, 8));
    });
  });

  test('settings that come late: the output chosen there is not in use, and that is said', () async {
    final a = await start();
    a.set.setOutput(const OutputChoice(deviceId: 'out-2'), name: 'Placa USB');
    await a.save();
    for (final late in [false, true]) {
      final gate = Completer<void>();
      final fake = FakeEngine();
      final c = ProviderContainer(overrides: [
        engineProvider.overrideWithValue(fake),
        appDataRootProvider.overrideWithValue(() async {
          if (late) await gate.future;
          return Directory(p.join(dir.path, 'data'));
        }),
      ]);
      addTearDown(c.dispose);
      await loadSettings(c, limit: Duration(milliseconds: late ? 20 : 20000));
      await startEngine(c);
      gate.complete();
      for (var i = 0; i < 200 && c.read(settingsProvider).output.deviceId == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await pumpEventQueue();
      expect(c.read(settingsProvider).output.deviceId, 'out-2');
      expect(c.read(hintProvider), late ? kLateSettingsHint : null);
    }
  });

  group('start with', () {
    Future<String> project(double bpm) async {
      final path = p.join(dir.path, 'p$bpm.musian');
      await writeMusianFile(path, ProjectDocument(bpm: bpm), sources: SampleSources());
      return path;
    }

    test('the last project', () async {
      final path = await project(99);
      final a = await start();
      a.set
        ..setStartWith(StartWith.last)
        ..addRecentProject(path);
      await openStartProject(a.c);
      expect(a.c.read(projectProvider).bpm, 99);
      expect(a.c.read(projectFileProvider).path, path);
    });

    /// A start with the last project at [path].
    Future<_App> begin(String path, {bool empty = false}) async {
      final a = await start();
      a.set
        ..setStartWith(StartWith.last)
        ..addRecentProject(path);
      await a.save();
      await openStartProject(a.c, empty: empty);
      return a;
    }

    Iterable<String> marks() => [
          for (final f in Directory(p.join(dir.path, 'data')).listSync())
            if (p.basename(f.path).startsWith('abrindo')) p.basename(f.path),
        ];
    void seconds(_App a, int n) {
      for (var i = 0; i < n; i++) {
        for (final t in [...a.timers]) {
          if (t.isActive && t.every == const Duration(seconds: 1)) t.f(t);
        }
      }
    }

    test('a project that took the program down is not opened again by itself', () async {
      final path = await project(99);
      final a = await begin(path);
      expect(a.c.read(projectFileProvider).path, path);
      seconds(a, 2);
      a.c.dispose(); // crash
      final b = await begin(path);
      expect(b.c.read(projectFileProvider).path, isNull);
      expect(b.c.read(hintProvider), allOf(contains(p.basename(path)), contains('recentes')));
      expect(b.settings.recentProjects, [path]);
      expect(marks(), isEmpty); // told once: the user may open it, or start again
    });

    test('one that is open and sounding for some seconds is trusted', () async {
      final path = await project(99);
      final a = await begin(path);
      expect(marks(), hasLength(1));
      a.fake.deviceOn = false; // the audio stopped answering: not yet
      seconds(a, 20);
      expect(marks(), hasLength(1));
      a.fake.deviceOn = true;
      seconds(a, 6);
      expect(marks(), isEmpty);
      a.c.dispose();
      expect((await begin(path)).c.read(projectFileProvider).path, path);
    });

    test('closing in time, a failed opening and another open window are no crash', () async {
      final path = await project(99);
      final a = await begin(path);
      a.c.read(startMarkProvider).clear(); // as the window does when it closes
      expect(marks(), isEmpty);
      final other = await begin(path); // still in its first seconds
      expect((await begin(path)).c.read(projectFileProvider).path, path);
      other.c.read(startMarkProvider).clear();
      final bad = p.join(dir.path, 'bad.musian');
      File(bad).writeAsStringSync('x');
      final b = await begin(bad);
      expect(b.c.read(projectFileProvider).path, isNull);
      expect(b.c.read(hintProvider), 'Não foi possível abrir este projeto');
    });

    test('Shift begins empty', () async {
      final a = await begin(await project(99), empty: true);
      expect(a.c.read(projectFileProvider).path, isNull);
      expect(a.c.read(hintProvider), contains('Shift'));
    });

    test('a last project that is gone, or work begun meanwhile: stays empty', () async {
      final path = await project(99);
      final a = await start();
      a.set
        ..setStartWith(StartWith.last)
        ..addRecentProject(p.join(dir.path, 'gone.musian'));
      await openStartProject(a.c);
      expect(a.c.read(projectFileProvider).path, isNull);
      a.set.addRecentProject(path);
      a.c.read(projectProvider.notifier).setBpm(150);
      await openStartProject(a.c);
      expect(a.c.read(projectProvider).bpm, 150);
    });

    test('a template opens untitled', () async {
      final a = await start();
      a.c.read(projectProvider.notifier).setBpm(77);
      await a.c.read(templatesProvider.notifier).save('Batida');
      final b = await start();
      b.set.setStartWith(StartWith.template, template: 'Batida');
      await b.c.read(templatesProvider.notifier).refresh();
      await openStartProject(b.c);
      expect(b.c.read(projectProvider).bpm, 77);
      expect(b.c.read(projectFileProvider).path, isNull);
    });

    test('work to recover comes first', () async {
      final path = await project(99);
      final a = await start();
      await a.c.read(autosaveProvider.notifier).start();
      a.c.read(projectProvider.notifier).setBpm(111);
      await a.c.read(autosaveProvider.notifier).now();
      a.c.dispose(); // crash
      final b = await start();
      b.set
        ..setStartWith(StartWith.last)
        ..addRecentProject(path);
      await b.c.read(autosaveProvider.notifier).start();
      expect(b.c.read(autosaveProvider).offers, isNotEmpty);
      await openStartProject(b.c);
      expect(b.c.read(projectFileProvider).path, isNull);
    });
  });
}

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/project/safe_file.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/export.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/save_dialog.dart';
import 'package:musian/theme/settings.dart';

import 'fake_engine.dart';

/// Behaves like windows_file_picker's saveFile: the moment the user accepts
/// "replace?", the chosen file is rewritten with the given bytes.
class _TruncatingPicker extends FilePickerPlatform {
  _TruncatingPicker(this.path);
  final String path;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    File(path).writeAsBytesSync(bytes);
    return Uri.file(path);
  }
}

class _Env {
  _Env(this.dir) {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => '${dir.path}/a.wav'),
      projectSavePickerProvider.overrideWithValue((name) async => savePaths.isEmpty
          ? null
          : savePaths.removeAt(0)),
      projectOpenPickerProvider.overrideWithValue(() async => openPath),
      projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      windowTitleProvider.overrideWithValue(titles.add),
    ]);
    c.read(projectFileProvider);
  }
  final Directory dir;
  final fake = FakeEngine();
  final titles = <String>[];
  final savePaths = <String>[];
  String? openPath;
  late final ProviderContainer c;
}

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey k, {bool shift = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(k);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

/// Lets real file I/O (isolates) finish inside a widget test.
Future<void> _settle(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

ProjectDocument _doc(Map<String, String> samples) => ProjectDocument(
      bpm: 128,
      swing: 0.25,
      patternLength: 32,
      songMode: true,
      metronome: true,
      masterVolume: 0.6,
      stretch: false,
      sampleRate: 48000,
      tracks: const [
        TrackDoc(id: 7, name: 'drums', colorIndex: 3, volume: 0.5, mute: true, insert: 2, clips: [
          ClipDoc(sample: 'k', start: 4800, offset: 1000, length: 5000, gain: 0.5, muted: true),
        ]),
      ],
      channels: const [
        ChannelDoc(
          id: 3,
          name: 'kick',
          sample: 'k',
          volume: 0.9,
          pan: -0.5,
          insert: 4,
          steps: [true, false, true, false],
          notes: [NoteDoc(start: 0, length: 24, pitch: 72), NoteDoc(start: 24, length: 24, pitch: 60)],
        ),
      ],
      mixer: const [
        InsertDoc(index: 2, name: 'Bateria', volume: 0.5, pan: 0.3, eq: [(200, 3), (1000, 0), (8000, -2)]),
      ],
      samples: samples,
    );

/// Minimal RIFF/WAVE header bytes (the fake engine does not decode).
final _wav = [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits];

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_pf'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<String> writeDoc(String name) async {
    final kick = File('${dir.path}/kick.wav')..writeAsBytesSync(_wav);
    final path = '${dir.path}/$name.musian';
    await writeMusianFile(path, _doc({'k': kick.path}));
    return path;
  }

  /// Two tracks with a clip each and two channels (for mid-replay throws).
  Future<String> writeDoc2() async {
    final kick = File('${dir.path}/kick.wav')..writeAsBytesSync(_wav);
    final d = _doc({'k': kick.path});
    final path = '${dir.path}/two.musian';
    await writeMusianFile(
        path,
        ProjectDocument(
          bpm: d.bpm,
          swing: d.swing,
          patternLength: d.patternLength,
          songMode: d.songMode,
          metronome: d.metronome,
          masterVolume: d.masterVolume,
          stretch: d.stretch,
          sampleRate: d.sampleRate,
          tracks: [d.tracks.first, d.tracks.first],
          channels: [d.channels.first, d.channels.first],
          mixer: d.mixer,
          samples: d.samples,
        ));
    return path;
  }

  /// Engine holds only the previous project: one clip, no channels, every
  /// spare lane unmuted.
  void expectNoLeftovers(_Env e) {
    expect(e.fake.clips, hasLength(1));
    expect(e.fake.channels, isEmpty);
    final lastMute = <String, String>{};
    for (final c in e.fake.calls.where((c) => c.startsWith('mute:'))) {
      final parts = c.split(':');
      lastMute[parts[1]] = parts[2];
    }
    expect(lastMute.values.where((v) => v == 'true'), isEmpty);
  }

  test('open replays the document into the engine', () async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    final path = await writeDoc('song');
    expect(await e.c.read(projectFileProvider.notifier).open(path), isTrue);

    final f = e.fake;
    final clip = f.clips.values.single;
    expect(clip.startFrame, 4800);
    expect(f.regions[clip.id], (offset: 1000, length: 5000));
    expect(f.gains[clip.id], 0.5);
    expect(f.mutes[clip.id], isTrue);
    expect(f.trackRoute[clip.trackId], 2);
    expect(f.calls, contains('mute:${clip.trackId}:true'));

    final ch = f.channels.single;
    expect(f.calls, containsAll(['step:$ch:0:true', 'step:$ch:2:true', 'chPan:$ch:-0.5']));
    expect(f.notes[ch], hasLength(2));
    expect(f.channelRoute[ch], 4);

    expect(f.insertVolume[2], 0.5);
    expect(f.insertPan[2], 0.3);
    expect(f.insertEq[(2, 0)], (200.0, 3.0));
    expect(f.insertEq[(2, 2)], (8000.0, -2.0));
    expect(f.bpm, 128);
    expect(f.swing, 0.25);
    expect(f.calls, contains('patLen:32'));
    expect(f.songMode, isTrue);
    expect(f.metronome, isTrue);
    expect(f.masterVolume, 0.6);
    expect(f.stretchCalls.last, isFalse);

    final p = e.c.read(projectProvider);
    expect(p.tracks.single.name, 'drums');
    expect(p.swing, 0.25);
    expect(p.patternLength, 32);
    expect(e.c.read(channelRackProvider).single.name, 'kick');
    expect(e.c.read(mixerProvider)[2].name, 'Bateria');
    expect(e.c.read(projectFileProvider).dirty, isFalse);
    expect(e.c.read(projectFileProvider).name, 'song');
    expect(e.c.read(projectFileProvider).title, 'Musian — song');

    // Round trip: capture equals what was opened (modulo sample paths).
    final again = captureDocument(e.c);
    expect(again.tracks.single.clips.single.offset, 1000);
    expect(again.channels.single.steps, [true, false, true, false]);
    expect(again.swing, 0.25);
    expect(again.patternLength, 32);
  });

  test('corrupt file leaves the project untouched and shows a hint', () async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    await e.c.read(projectProvider.notifier).addFile('${dir.path}/x.wav');
    final calls = e.fake.calls.length;
    final bad = File('${dir.path}/bad.musian')..writeAsBytesSync([80, 75, 3, 4, 9, 9, 9]);
    expect(await e.c.read(projectFileProvider.notifier).open(bad.path), isFalse);
    expect(e.c.read(projectProvider).tracks, hasLength(1));
    expect(e.fake.clips, hasLength(1));
    expect(e.fake.calls.length, calls);
    expect(e.c.read(hintProvider), 'Não foi possível abrir este projeto');
  });

  Future<void> expectRolledBack(_Env e, String path) async {
    final pf = e.c.read(projectFileProvider.notifier);
    expect(await pf.open(path), isFalse);
    expect(e.c.read(projectFileProvider).busy, isFalse);
    expect(e.c.read(projectFileProvider).path, isNull);
    expect(e.c.read(hintProvider), 'Não foi possível abrir este projeto');
    final p = e.c.read(projectProvider);
    expect(p.tracks.single.name, 'x');
    expect(p.bpm, 140);
    expect(e.fake.bpm, 140);
    expect(e.fake.clips.values.single.trackId, p.tracks.single.id);
    expect(e.c.read(channelRackProvider), isEmpty);
    expect(e.fake.channels, isEmpty);
    e.fake.failNames.clear();
    e.fake.addChannelThrows = null;
    expect(await pf.open(path), isTrue);
    expect(e.c.read(channelRackProvider).single.name, 'kick');
  }

  test('a sample that fails to load keeps the previous project', () async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    await e.c.read(projectProvider.notifier).addFile('${dir.path}/x.wav');
    e.c.read(projectProvider.notifier).setBpm(140);
    final path = await writeDoc('song');
    // Any extracted sample fails to decode.
    e.fake.failNames.add('kick.wav');
    await expectRolledBack(e, path);
  });

  test('replay throwing mid-way keeps the previous project', () async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    await e.c.read(projectProvider.notifier).addFile('${dir.path}/x.wav');
    e.c.read(projectProvider.notifier).setBpm(140);
    final path = await writeDoc('song');
    e.fake.addChannelThrows = StateError('boom');
    await expectRolledBack(e, path);
  });

  for (final which in ['clip', 'channel']) {
    test('throw on the 2nd $which leaves no engine leftovers after rollback', () async {
      final e = _Env(dir);
      addTearDown(e.c.dispose);
      await e.c.read(projectProvider.notifier).addFile('${dir.path}/x.wav');
      final path = await writeDoc2();
      e.fake.loadClipThrowAt = which == 'clip' ? 2 : 0;
      e.fake.addChannelThrowAt = which == 'channel' ? 2 : 0;
      expect(await e.c.read(projectFileProvider.notifier).open(path), isFalse);
      expect(e.c.read(projectProvider).tracks.single.name, 'x');
      expectNoLeftovers(e);
    });
  }

  test('a sample with a bad header is rejected before anything is reset', () async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    await e.c.read(projectProvider.notifier).addFile('${dir.path}/x.wav');
    final id = e.c.read(projectProvider).tracks.single.clips.single.info.id;
    e.c.read(projectProvider.notifier).seek(4800);
    expect(e.c.read(historyProvider.notifier).run(MuteClipCommand(id, true)), isTrue);
    final kick = File('${dir.path}/kick.wav')..writeAsBytesSync([1, 2, 3, 4]);
    final path = '${dir.path}/bad.musian';
    await writeMusianFile(path, _doc({'k': kick.path}));
    final calls = e.fake.calls.length;
    expect(await e.c.read(projectFileProvider.notifier).open(path), isFalse);
    expect(e.fake.calls.length, calls);
    expect(e.c.read(historyProvider).canUndo, isTrue);
    expect(e.c.read(projectProvider).positionFrames, 4800);
    expect(e.c.read(hintProvider), contains('Não foi possível abrir este projeto'));
  });

  test('reused lanes get the default volume back', () async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    final ps = e.c.read(projectProvider.notifier);
    await ps.addFile('${dir.path}/x.wav');
    final tid = e.c.read(projectProvider).tracks.single.id;
    ps.setVolume(tid, 0.2);
    await e.c.read(projectFileProvider.notifier).newProject();
    expect(e.fake.trackVolume[tid], const TrackModel(id: 0, name: '', colorIndex: 0).volume);
    await ps.addFile('${dir.path}/y.wav');
    final t = e.c.read(projectProvider).tracks.single;
    expect(t.id, tid);
    expect(t.volume, 0.8);
    expect(e.fake.trackVolume[tid], 0.8);
  });

  test('recent list keeps 5, newest first', () async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    final pf = e.c.read(projectFileProvider.notifier);
    for (var i = 1; i <= 6; i++) {
      e.savePaths.add('${dir.path}/p$i.musian');
      expect(await pf.saveAs(), isTrue);
    }
    e.savePaths.add('${dir.path}/p3.musian');
    await pf.saveAs();
    expect(e.c.read(settingsProvider).recentProjects,
        [for (final i in [3, 6, 5, 4, 2]) '${dir.path}/p$i.musian']);
  });

  group('safe save', () {
    /// Keeps [f] open the way another program would: it cannot be replaced.
    RandomAccessFile lock(File f) {
      final h = f.openSync(mode: FileMode.append);
      addTearDown(() {
        try {
          h.closeSync();
        } on FileSystemException {
          // already closed
        }
      });
      return h;
    }

    List<String> names() => [
          for (final f in dir.listSync()) f.path.split(RegExp(r'[\\/]')).last,
        ]..sort();

    test('choosing an existing file in the save dialogs does not touch it', () async {
      final song = File('${dir.path}\\song.musian')..writeAsBytesSync([5, 5, 5]);
      final before = FilePickerPlatform.instance;
      addTearDown(() => FilePickerPlatform.instance = before);
      FilePickerPlatform.instance = _TruncatingPicker(song.path);
      final c = ProviderContainer(overrides: [
        saveDialogProvider.overrideWithValue(
            ({required title, required fileName, required ext}) async => song.path),
      ]);
      addTearDown(c.dispose);
      expect(await c.read(projectSavePickerProvider)('song.musian'), song.path);
      expect(song.readAsBytesSync(), [5, 5, 5], reason: 'project dialog');
      expect(await c.read(exportSavePickerProvider)('song.wav'), song.path);
      expect(song.readAsBytesSync(), [5, 5, 5], reason: 'export dialog');
    });

    test('target locked: old file intact, project still dirty, message, no temp left', () async {
      final e = _Env(dir);
      addTearDown(e.c.dispose);
      final pf = e.c.read(projectFileProvider.notifier);
      e.c.read(projectProvider.notifier).setBpm(140);
      final old = File('${dir.path}/old.musian')..writeAsBytesSync([5, 5, 5]);
      e.savePaths.addAll([old.path, old.path]);
      final h = lock(old);
      expect(await pf.saveAs(), isFalse);
      expect(old.readAsBytesSync(), [5, 5, 5]);
      expect(names(), ['old.musian']);
      expect(e.c.read(projectFileProvider).dirty, isTrue);
      expect(e.c.read(projectFileProvider).busy, isFalse);
      expect(e.c.read(projectFileProvider).path, isNull);
      expect(e.c.read(hintProvider), 'Não foi possível salvar o projeto');
      h.closeSync();
      expect(await pf.saveAs(), isTrue);
      expect(e.c.read(projectFileProvider).dirty, isFalse);
      expect(names(), ['old.musian']);
      final l = await readMusianFile(old.path, cacheRoot: Directory('${dir.path}/cache'));
      expect(l.doc.bpm, 140);
    }, testOn: 'windows');

    test('cancelling the dialog, or a dialog that fails, changes nothing', () async {
      final e = _Env(dir);
      addTearDown(e.c.dispose);
      e.c.read(projectProvider.notifier).setBpm(140);
      expect(await e.c.read(projectFileProvider.notifier).saveAs(), isFalse);
      expect(e.c.read(projectFileProvider).dirty, isTrue);
      expect(names(), isEmpty);

      final c = ProviderContainer(overrides: [
        engineProvider.overrideWithValue(FakeEngine()),
        projectSavePickerProvider.overrideWithValue((_) async => throw StateError('no dialog')),
      ]);
      addTearDown(c.dispose);
      expect(await c.read(projectFileProvider.notifier).saveAs(), isFalse);
      expect(c.read(hintProvider), 'Não foi possível salvar o projeto');
    });

    test('an extension added after the dialog never replaces an unconfirmed file', () async {
      final e = _Env(dir);
      addTearDown(e.c.dispose);
      final old = File('${dir.path}/v1.0.musian')..writeAsBytesSync([5, 5, 5]);
      e.savePaths.add('${dir.path}/v1.0');
      expect(await e.c.read(projectFileProvider.notifier).saveAs(), isFalse);
      expect(old.readAsBytesSync(), [5, 5, 5]);
      expect(e.c.read(hintProvider), contains('v1.0.musian'));
    });

    /// A project whose save dialog stays open until the completer ends.
    (ProviderContainer, List<Completer<String?>>) slowDialog() {
      final asked = <Completer<String?>>[];
      final c = ProviderContainer(overrides: [
        engineProvider.overrideWithValue(FakeEngine()),
        projectSavePickerProvider.overrideWithValue((_) {
          asked.add(Completer());
          return asked.last.future;
        }),
        exportSavePickerProvider.overrideWithValue((_) {
          asked.add(Completer());
          return asked.last.future;
        }),
        projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      ]);
      addTearDown(c.dispose);
      return (c, asked);
    }

    test('only one save dialog at a time', () async {
      final (c, asked) = slowDialog();
      final pf = c.read(projectFileProvider.notifier);
      final first = pf.saveAs();
      expect(await pf.saveAs(), isFalse);
      expect(c.read(hintProvider), 'Já há uma janela de salvar aberta');
      await c.read(exportProvider.notifier).start();
      expect(asked, hasLength(1));
      asked.single.complete('${dir.path}/a.musian');
      expect(await first, isTrue);
      final again = pf.saveAs(); // free again
      asked.last.complete(null);
      expect(await again, isFalse);
    });

    test('saves the project as it was when the dialog opened', () async {
      final (c, asked) = slowDialog();
      final pf = c.read(projectFileProvider.notifier);
      c.read(projectProvider.notifier).setBpm(130);
      final done = pf.saveAs();
      c.read(projectProvider.notifier).setBpm(140);
      asked.single.complete('${dir.path}/a.musian');
      expect(await done, isTrue);
      final l = await readMusianFile('${dir.path}/a.musian', cacheRoot: Directory('${dir.path}/cache'));
      expect(l.doc.bpm, 130);
      expect(c.read(projectFileProvider).dirty, isTrue);
    });

    test('nothing is written when the project was replaced while the dialog was open', () async {
      final (c, asked) = slowDialog();
      final pf = c.read(projectFileProvider.notifier);
      final old = File('${dir.path}/old.musian')..writeAsBytesSync([5, 5, 5]);
      c.read(projectProvider.notifier).setBpm(130);
      final done = pf.saveAs();
      await pf.newProject();
      asked.single.complete(old.path);
      expect(await done, isFalse);
      expect(old.readAsBytesSync(), [5, 5, 5]);
      expect(c.read(projectFileProvider).path, isNull);
      expect(c.read(hintProvider), contains('projeto mudou'));
    });

    test('Novo during a write does not inherit the path being written', () async {
      final (c, asked) = slowDialog();
      final pf = c.read(projectFileProvider.notifier);
      final done = pf.saveAs();
      asked.single.complete('${dir.path}/a.musian');
      await Future<void>.delayed(Duration.zero);
      expect(c.read(projectFileProvider).busy, isTrue);
      await pf.newProject();
      await done;
      expect(c.read(projectFileProvider).path, isNull);
    });

    test('long names and leftovers of a crashed save', () async {
      final name = '${'n' * 245}.x';
      final path = '${Directory.systemTemp.createTempSync('m').path}\\$name';
      addTearDown(() => File(path).parent.deleteSync(recursive: true));
      final left = File('${File(path).parent.path}\\~musian-1-0.tmp')..writeAsBytesSync([1]);
      final fresh = File('${File(path).parent.path}\\~musian-2-0.tmp')..writeAsBytesSync([1]);
      left.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
      await writeFileAtomically(path, (tmp) => File(tmp).writeAsBytes([1]));
      expect(File(path).existsSync(), isTrue);
      expect(left.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue); // may be another instance saving
    });

    test('writeFileAtomically: disk full while writing, or a failed replace', () async {
      final old = File('${dir.path}/x.bin')..writeAsBytesSync([5, 5, 5]);
      await expectLater(
          writeFileAtomically(old.path, (tmp) async {
            File(tmp).writeAsBytesSync([1]); // partly written
            throw const FileSystemException('disk full');
          }),
          throwsA(isA<FileSystemException>()));
      expect(old.readAsBytesSync(), [5, 5, 5]);
      expect(names(), ['x.bin']);

      await expectLater(
          writeFileAtomically(old.path, (tmp) => File(tmp).writeAsBytes([1, 2]),
              replace: (tmp, path) async => throw const FileSystemException('denied')),
          throwsA(isA<FileSystemException>()));
      expect(old.readAsBytesSync(), [5, 5, 5]);
      expect(names(), ['x.bin']);

      // Two saves at once (two windows of the app) do not share a temp file.
      final temps = <String>[];
      await Future.wait([
        for (var i = 0; i < 2; i++)
          writeFileAtomically(old.path, (tmp) async {
            temps.add(tmp);
            await File(tmp).writeAsBytes([9, i], flush: true);
          }),
      ]);
      expect(temps.toSet(), hasLength(2));
      expect(old.readAsBytesSync().first, 9);
      expect(names(), ['x.bin']);
    });

    test('native dialog arguments', () {
      expect(openFileNameSize, 152, reason: 'sizeof(OPENFILENAMEW) on x64');
      expect(saveDialogFilter('musian'), '*.musian\x00*.musian\x00\x00');
      expect(safeFileName('a/b:c*?"<>|.mid'), 'a_b_c______.mid');
    });
  });

  group('samples whose source is gone', () {
    /// A project with an audio clip and a sampler channel on kick.wav.
    Future<(_Env, File, String)> project() async {
      final e = _Env(dir);
      addTearDown(e.c.dispose);
      final src = Directory('${dir.path}/src')..createSync();
      final kick = File('${src.path}/kick.wav')..writeAsBytesSync([..._wav, 7]);
      await e.c.read(projectProvider.notifier).addFile(kick.path);
      await e.c.read(channelRackProvider.notifier).add(kick.path);
      return (e, kick, '${dir.path}/song.musian');
    }

    Future<LoadedProject> read(String path) =>
        readMusianFile(path, cacheRoot: Directory('${dir.path}/check'));

    Future<bool> save(_Env e, String path) {
      e.savePaths.add(path);
      return e.c.read(projectFileProvider.notifier).saveAs();
    }

    void expectWhole(LoadedProject l) {
      expect(l.placeholders, isEmpty);
      expect(l.doc.tracks.single.clips, hasLength(1));
      expect(l.doc.channels, hasLength(1));
      expect(File(l.samplePaths.values.first).readAsBytesSync(), [..._wav, 7]);
    }

    test('the copy inside the saved project is reused, in place and in Salvar como', () async {
      final (e, kick, song) = await project();
      expect(await save(e, song), isTrue);
      kick.deleteSync();
      expect(await e.c.read(projectFileProvider.notifier).save(), isTrue);
      expect(e.c.read(hintProvider), 'Projeto salvo');
      expectWhole(await read(song));
      expect(await save(e, '${dir.path}/other.musian'), isTrue);
      expectWhole(await read('${dir.path}/other.musian'));
      expect(File('$song.bak').existsSync(), isFalse);
    });

    test('an opened project survives losing its extracted cache', () async {
      final (a, kick, song) = await project();
      await save(a, song);
      kick.deleteSync();
      final e = _Env(dir);
      addTearDown(e.c.dispose);
      final pf = e.c.read(projectFileProvider.notifier);
      expect(await pf.open(song), isTrue);
      for (final d in Directory('${dir.path}/cache').listSync().whereType<Directory>()) {
        d.deleteSync(recursive: true);
      }
      expect(await pf.save(), isTrue);
      expectWhole(await read(song));
    });

    test('a changed copy is not mistaken for the sample', () async {
      final (e, kick, song) = await project();
      await save(e, song);
      // Another project now sits at the same path.
      final other = File('${dir.path}/src/x.wav')..writeAsBytesSync([..._wav, 1]);
      await writeMusianFile(song, _doc({'k': other.path}));
      kick.deleteSync();
      expect(await e.c.read(projectFileProvider.notifier).save(), isTrue);
      expect((await read(song)).placeholders, isNotEmpty);
      expect(File('$song.bak').existsSync(), isTrue);
    });

    test('a new version with a missing sample has no version before it to keep', () async {
      final (e, kick, song) = await project();
      kick.deleteSync();
      expect(await save(e, song), isTrue);
      expect(await e.c.read(projectFileProvider.notifier).saveNewVersion(), isTrue);
      expect(e.c.read(projectFileProvider).name, 'song_2');
      expect(dir.listSync().where((f) => f.path.contains('.bak')), isEmpty);
      expect(e.c.read(hintProvider), 'Projeto salvo. Amostras não encontradas: kick.wav');
    });

    test('no copy anywhere: marked missing, previous project kept as .bak, message', () async {
      final (e, kick, song) = await project();
      File(song).writeAsBytesSync([5, 5, 5]);
      kick.deleteSync();
      expect(await save(e, song), isTrue);
      expect(File('$song.bak').readAsBytesSync(), [5, 5, 5]);
      expect(e.c.read(hintProvider),
          'Projeto salvo. Amostras não encontradas: kick.wav. Versão anterior em song.musian.bak');

      // Saving again must not replace the backup with the poorer version.
      e.c.read(projectProvider.notifier).setBpm(141);
      expect(await e.c.read(projectFileProvider.notifier).save(), isTrue);
      expect(File('$song.bak').readAsBytesSync(), [5, 5, 5]);
      expect(dir.listSync().where((f) => f.path.contains('.bak')), hasLength(1));

      // Reopened: channel and clip are there, silent, with their geometry.
      final f = _Env(dir);
      addTearDown(f.c.dispose);
      final pf = f.c.read(projectFileProvider.notifier);
      expect(await pf.open(song), isTrue);
      expect(f.c.read(hintProvider), contains('kick.wav'));
      expect(f.c.read(channelRackProvider).single.name, 'kick');
      expect(f.c.read(projectProvider).tracks.single.clips, hasLength(1));
      expect(f.fake.regions.values.single.length, 96000);

      // Still marked missing after another save, and no new backup.
      expect(await pf.save(), isTrue);
      expect(dir.listSync().where((x) => x.path.contains('.bak')), hasLength(1));
      final l = await read(song);
      expect(l.placeholders.values.toSet(), {kick.path});
      expect(l.doc.channels, hasLength(1));

      // The file came back: linked again on open, embedded on save.
      kick.writeAsBytesSync([..._wav, 7]);
      final g = _Env(dir);
      addTearDown(g.c.dispose);
      expect(await g.c.read(projectFileProvider.notifier).open(song), isTrue);
      expect(g.fake.loadedPaths.values.single, kick.path);
      expect(await g.c.read(projectFileProvider.notifier).save(), isTrue);
      kick.deleteSync();
      expectWhole(await read(song));
    });

    test('an earlier .bak is never overwritten; a failed save leaves no .bak', () async {
      final (e, kick, song) = await project();
      File(song).writeAsBytesSync([5]);
      File('$song.bak').writeAsBytesSync([4]);
      kick.deleteSync();
      final lock = File(song).openSync(mode: FileMode.append);
      expect(await save(e, song), isFalse);
      lock.closeSync();
      expect(File('$song.bak2').existsSync(), isFalse);
      expect(await save(e, song), isTrue);
      expect(File('$song.bak').readAsBytesSync(), [4]);
      expect(File('$song.bak2').readAsBytesSync(), [5]);
    }, testOn: 'windows');
  });

  testWidgets('Ctrl+S saves an untitled project; edits mark dirty, undo keeps dirty',
      (tester) async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    await _pump(tester, e.c);
    expect(e.titles.last, 'Musian — Sem título');
    await tester.runAsync(() => e.c.read(channelRackProvider.notifier).add('${dir.path}/k.wav'));
    await tester.pump();
    expect(e.titles.last, '• Musian — Sem título');

    e.savePaths.add('${dir.path}/beat.musian');
    await _ctrl(tester, LogicalKeyboardKey.keyS);
    await _settle(tester, () => !e.c.read(projectFileProvider).dirty);
    expect(File('${dir.path}/beat.musian').existsSync(), isTrue);
    expect(e.titles.last, 'Musian — beat');

    final id = e.c.read(channelRackProvider).single.id;
    e.c.read(channelRackProvider.notifier).toggleStep(id, 0);
    await tester.pump();
    expect(e.titles.last, '• Musian — beat');

    await _ctrl(tester, LogicalKeyboardKey.keyZ);
    await tester.pump();
    expect(e.c.read(channelRackProvider).single.steps[0], isFalse);
    expect(e.titles.last, '• Musian — beat');
  });

  testWidgets('Novo with unsaved changes prompts; Cancelar keeps, Não salvar resets',
      (tester) async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    await _pump(tester, e.c);
    await tester.runAsync(() async {
      await e.c.read(projectProvider.notifier).addFile('${dir.path}/a.wav');
      await e.c.read(channelRackProvider.notifier).add('${dir.path}/k.wav');
    });
    e.c.read(projectProvider.notifier).setBpm(140);
    e.c.read(mixerProvider.notifier).applyVolume(3, 0.2);
    await tester.pump();

    await _ctrl(tester, LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.text('Salvar'), findsOneWidget);
    expect(find.text('Não salvar'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(e.c.read(projectProvider).tracks, hasLength(1));
    expect(e.fake.clips, hasLength(1));

    await _ctrl(tester, LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Não salvar'));
    await tester.pumpAndSettle();
    expect(e.c.read(projectProvider).tracks, isEmpty);
    expect(e.c.read(channelRackProvider), isEmpty);
    expect(e.fake.clips, isEmpty);
    expect(e.fake.channels, isEmpty);
    expect(e.fake.bpm, 120);
    expect(e.fake.insertVolume[3], kInsertDefaultVolume);
    expect(e.c.read(mixerProvider)[3].volume, kInsertDefaultVolume);
    expect(e.c.read(projectFileProvider).dirty, isFalse);
  });

  testWidgets('Importar áudio is Ctrl+I', (tester) async {
    final e = _Env(dir);
    addTearDown(e.c.dispose);
    await _pump(tester, e.c);
    await _ctrl(tester, LogicalKeyboardKey.keyI);
    await tester.pump();
    await tester.pump();
    expect(e.c.read(projectProvider).tracks, hasLength(1));
  });
}

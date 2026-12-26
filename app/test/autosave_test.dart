import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/project/sample_cache.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

/// Time that only moves when told to.
class _Clock {
  DateTime now = DateTime.utc(2026, 1, 1, 12);
  final _timers = <_FakeTimer>[];

  Timer periodic(Duration d, void Function(Timer) f) {
    final t = _FakeTimer(d, f, now.add(d));
    _timers.add(t);
    return t;
  }

  void advance(Duration d) {
    final end = now.add(d);
    for (final t in _timers) {
      while (t.isActive && !t.next.isAfter(end)) {
        now = t.next;
        t.next = t.next.add(t.every);
        t.f(t);
      }
    }
    now = end;
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this.every, this.f, this.next);
  final Duration every;
  final void Function(Timer) f;
  DateTime next;
  @override
  bool isActive = true;
  @override
  int tick = 0;
  @override
  void cancel() => isActive = false;
}

/// Fails to write while [fail].
class _File extends ProjectFile {
  bool fail = false;
  @override
  Future<SaveResult> writeDocument(String path, ProjectDocument doc) =>
      fail ? Future.error(const FileSystemException('disk full')) : super.writeDocument(path, doc);
}

/// One running Musian over the shared app-data folder `data`.
class _App {
  _App(this.dir, [_Clock? clock, int? maxBytes]) : clock = clock ?? _Clock() {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      appDataRootProvider.overrideWithValue(() async => Directory('${dir.path}/data')),
      autosaveClockProvider.overrideWithValue(() => this.clock.now),
      if (maxBytes != null) autosaveMaxBytesProvider.overrideWithValue(maxBytes),
      projectFileProvider.overrideWith(_File.new),
      autosaveTimerProvider.overrideWithValue(this.clock.periodic),
      projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      projectSavePickerProvider.overrideWithValue((_) async => savePath),
      windowTitleProvider.overrideWithValue(titles.add),
    ]);
  }
  final Directory dir;
  final _Clock clock;
  final fake = FakeEngine();
  final titles = <String>[];
  String? savePath;
  late final ProviderContainer c;
  bool _dead = false;

  Autosave get auto => c.read(autosaveProvider.notifier);
  _File get file => c.read(projectFileProvider.notifier) as _File;
  ProjectFileState get fileState => c.read(projectFileProvider);
  List<RecoveryOffer> get offers => c.read(autosaveProvider).offers;
  void bpm(double v) => c.read(projectProvider.notifier).setBpm(v);
  double get bpmNow => c.read(projectProvider).bpm;

  /// The timer fires; waits for the copy.
  Future<void> fiveMinutes() async {
    clock.advance(const Duration(minutes: 5));
    await auto.idle;
  }

  /// The process dies: locks go, nothing is tidied up.
  void crash() {
    if (!_dead) c.dispose();
    _dead = true;
  }

  Future<void> exit() async {
    await auto.closeCleanly();
    crash();
  }
}

final _wav = [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits];

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_auto'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<_App> start([_Clock? clock, int? maxBytes]) async {
    final a = _App(dir, clock, maxBytes);
    addTearDown(a.crash);
    await a.auto.start();
    return a;
  }

  List<File> copies() {
    final d = Directory('${dir.path}/data/autosave');
    return d.existsSync()
        ? (d.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.musian')).toList()
          ..sort((a, b) => a.path.compareTo(b.path)))
        : [];
  }

  Future<double> bpmIn(File f) async =>
      (await readMusianFile(f.path, cacheRoot: Directory('${dir.path}/check'))).doc.bpm;

  test('every 5 minutes, only when dirty and changed', () async {
    final a = await start();
    await a.fiveMinutes();
    expect(copies(), isEmpty);
    a.bpm(130);
    a.clock.advance(const Duration(minutes: 4, seconds: 59));
    await a.auto.idle;
    expect(copies(), isEmpty);
    a.clock.advance(const Duration(seconds: 1));
    await a.auto.idle;
    expect(copies(), hasLength(1));
    expect(await bpmIn(copies().single), 130);
    expect(a.fileState.dirty, isTrue);
    expect(a.fileState.path, isNull);
    await a.fiveMinutes(); // still dirty, nothing new
    expect(copies(), hasLength(1));
    a.bpm(131);
    await a.fiveMinutes();
    expect(copies(), hasLength(2));
  });

  test('never touches the user file', () async {
    final a = await start();
    a.savePath = '${dir.path}/song.musian';
    expect(await a.file.saveAs(), isTrue);
    final before = File(a.savePath!).readAsBytesSync();
    a.bpm(150);
    await a.fiveMinutes();
    expect(File(a.savePath!).readAsBytesSync(), before);
    expect(a.fileState.path, a.savePath);
    expect(copies(), hasLength(1));
    expect(copies().single.path, contains('song'));
  });

  test('keeps the last 10, over clean sessions too', () async {
    final clock = _Clock();
    final a = await start(clock);
    for (var i = 0; i < 12; i++) {
      a.bpm(100.0 + i);
      await a.fiveMinutes();
    }
    expect(copies(), hasLength(10));
    expect([for (final f in copies()) await bpmIn(f)], [for (var i = 2; i < 12; i++) 100.0 + i]);
    await a.exit();
    final b = await start(clock);
    expect(b.offers, isEmpty);
    b.bpm(200);
    await b.fiveMinutes();
    expect(copies(), hasLength(10));
    expect(await bpmIn(copies().last), 200);
    expect(await bpmIn(copies().first), 103);
  });

  test('stays within the size limit, oldest first, but keeps the 2 newest', () async {
    final clock = _Clock();
    final a = await start(clock);
    a.bpm(100);
    await a.fiveMinutes();
    final size = copies().single.lengthSync();
    await a.exit();

    final b = await start(clock, (size * 3.5).round());
    for (var i = 1; i < 6; i++) {
      b.bpm(100.0 + i);
      await b.fiveMinutes();
    }
    expect([for (final f in copies()) await bpmIn(f)], [103, 104, 105]); // a clean session's went first
    // Nothing goes until the new copy is safe.
    b.file.fail = true;
    b.bpm(106);
    await b.fiveMinutes();
    expect([for (final f in copies()) await bpmIn(f)], [103, 104, 105]);
    await b.exit();

    final c = await start(clock, 1); // each copy alone is over the limit
    for (var i = 7; i < 10; i++) {
      c.bpm(100.0 + i);
      await c.fiveMinutes();
    }
    expect([for (final f in copies()) await bpmIn(f)], [108, 109]);
  });

  test('extracted samples of dead sessions are cleared, never those in use or offered', () async {
    final cache = Directory('${dir.path}/cache');
    List<String> folders() => cache.existsSync()
        ? [
            for (final d in cache.listSync().whereType<Directory>())
              if (Directory('${d.path}/samples').listSync().isNotEmpty)
                Directory('${d.path}/samples').listSync().first.path.split('_').last.split('.').first,
          ]
        : [];
    // Projects with one sample each, named after the project.
    for (final n in ['dead', 'crashed', 'live', 'old']) {
      final wav = File('${dir.path}/$n.wav')..writeAsBytesSync([..._wav, ...n.codeUnits]);
      final x = _App(Directory('${dir.path}/x$n')..createSync());
      await x.c.read(channelRackProvider.notifier).add(wav.path);
      await x.file.writeDocument('${dir.path}/$n.musian', captureDocument(x.c));
      x.crash();
    }
    final dead = await start();
    expect(await dead.file.open('${dir.path}/dead.musian'), isTrue);
    dead.crash();
    final crashed = await start();
    await crashed.auto.idle;
    expect(folders(), isEmpty); // had no unsaved work

    expect(await crashed.file.open('${dir.path}/crashed.musian'), isTrue);
    crashed.bpm(130);
    await crashed.fiveMinutes();
    crashed.crash();
    final live = await start();
    expect(await live.file.open('${dir.path}/live.musian'), isTrue);
    // No mark: nobody knows whose it is, so it stays.
    await readMusianFile('${dir.path}/old.musian', cacheRoot: cache);

    final a = await start();
    await a.auto.idle;
    expect(folders()..sort(), ['crashed', 'live', 'old']);
    a.crash();
    live.crash();
    final b = await start(); // `live` left no unsaved work
    await b.auto.idle;
    expect(folders()..sort(), ['crashed', 'old']);
    await b.auto.discard(b.offers.single);
    b.crash();
    final last = await start();
    await last.auto.idle;
    expect(folders(), ['old']);
    expect(cache.listSync(), hasLength(1)); // no marks left either
    expect(File('${dir.path}/dead.wav').existsSync(), isTrue);
  });

  test('"Limpar samples sem uso": only the copies nobody can need, and says how much', () async {
    Set<String> folders() => {
          for (final d in Directory('${dir.path}/cache').listSync().whereType<Directory>())
            Directory('${d.path}/samples').listSync().first.path.split('_').last.split('.').first,
        };
    for (final n in ['dead', 'other', 'first', 'second']) {
      final wav = File('${dir.path}/$n.wav')..writeAsBytesSync([..._wav, ...n.codeUnits]);
      final x = _App(Directory('${dir.path}/x$n')..createSync());
      await x.c.read(channelRackProvider.notifier).add(wav.path);
      await x.file.writeDocument('${dir.path}/$n.musian', captureDocument(x.c));
      x.crash();
    }
    final me = await start(), other = await start(), dead = await start();
    expect(await other.file.open('${dir.path}/other.musian'), isTrue);
    expect(await dead.file.open('${dir.path}/dead.musian'), isTrue);
    expect(await me.file.open('${dir.path}/first.musian'), isTrue);
    expect(await me.file.open('${dir.path}/second.musian'), isTrue); // the first is still kept
    dead.crash();
    expect(await me.auto.cleanSamples(), greaterThanOrEqualTo(_wav.length));
    expect(folders(), {'other', 'first', 'second'});
    expect(await me.auto.cleanSamples(), 0);
    for (final n in ['dead', 'other', 'first', 'second']) {
      expect(File('${dir.path}/$n.wav').existsSync(), isTrue);
      expect(File('${dir.path}/$n.musian').existsSync(), isTrue);
    }
  });

  group('the clean-up', () {
    void setBack(_Clock clock, Duration d) {
      clock.now = clock.now.subtract(d);
      for (final t in clock._timers) {
        t.next = clock.now.add(t.every);
      }
    }

    Future<void> work(_App a, int from, int count) async {
      for (var i = from; i < from + count; i++) {
        a.bpm(i.toDouble());
        await a.fiveMinutes();
      }
    }

    Future<Set<double>> kept() async => {for (final f in copies()) await bpmIn(f)};

    test('goes by copy number when the clock is set back', () async {
      final clock = _Clock();
      final a = await start(clock, 1);
      await work(a, 100, 2);
      setBack(clock, const Duration(hours: 1));
      await work(a, 102, 4);
      expect(await kept(), {104, 105});
    });

    test('a closed session from "the future" does not evict the running one', () async {
      final a = await start();
      await work(a, 100, 10);
      await a.exit();
      final b = await start(_Clock()..now = DateTime.utc(2025, 12, 1));
      await work(b, 200, 4);
      expect(await kept(), {200, 201, 202, 203, for (var i = 104.0; i < 110; i++) i});
      // Among closed sessions too, the clock never puts an old copy first.
      await b.exit();
      final c = await start(_Clock()..now = DateTime.utc(2025, 11, 1));
      await work(c, 300, 9);
      expect(await kept(), {for (var i = 300.0; i < 309; i++) i, 109});
    });

    test('leaves a copy the user renamed, and its folder', () async {
      final clock = _Clock();
      final a = await start(clock, 1);
      await work(a, 100, 2);
      final mine = copies().first.renameSync('${copies().first.parent.path}/minha musica.musian');
      await a.exit();
      final b = await start(clock, 1);
      await work(b, 110, 3);
      expect(mine.existsSync(), isTrue);
      expect(await kept(), {100, 111, 112});
      // Our own files are gone from there; a folder with nothing else goes too.
      expect(mine.parent.listSync(), hasLength(1));
      await b.exit();
      final c = await start(clock, 1);
      await work(c, 130, 2);
      expect(mine.existsSync(), isTrue);
      expect(Directory('${dir.path}/data/autosave').listSync(), hasLength(2));
    });

    test('never touches folders that are not sessions', () async {
      final root = '${dir.path}/data/autosave';
      final files = [
        File('$root/backup/song.musian'),
        File('$root/backup 2/20200101T000000000-0001 velha.musian'),
        File('$root/backup 2/closed'),
        File('$root/20200101T000000000-12/20200101T000000000-0001 velha.musian'),
        File('$root/20200101T000000000-12/closed'),
      ];
      for (final f in files) {
        f.createSync(recursive: true);
      }
      final r = Process.runSync('powershell', [
        '-NoProfile', '-Command',
        "Get-ChildItem -LiteralPath '$root' | ForEach-Object { \$_.LastWriteTime = (Get-Date).AddDays(-3) }",
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final a = await start(null, 1);
      expect(a.offers, isEmpty);
      await work(a, 100, 3);
      expect(files.where((f) => !f.existsSync()), isEmpty);
    });

    test('goes on past a copy it cannot delete', () async {
      final a = await start(null, 1);
      await work(a, 100, 1);
      final held = copies().single.openSync();
      await work(a, 101, 5);
      held.closeSync();
      expect(await kept(), {100, 104, 105});
    });
  });

  test('a session that does not say its samples keeps its own, not all of them', () async {
    final root = Directory('${dir.path}/cache')..createSync();
    final session = Directory('${dir.path}/data/autosave/20260101T000000000-1234-0000abcd')
      ..createSync(recursive: true);
    File('${session.path}/20260101T000000000-0001 x.musian').writeAsStringSync('?');
    File('${session.path}/session.json').writeAsStringSync('{"na');
    for (final (folder, owner) in [('a' * 40, 1234), ('b' * 40, 5678)]) {
      File('${root.path}/$folder/kick.wav').createSync(recursive: true);
      File('${root.path}/$folder.$owner-0.use').createSync();
    }
    final a = await start();
    await a.auto.idle;
    expect(Directory('${root.path}/${'a' * 40}').existsSync(), isTrue);
    expect(Directory('${root.path}/${'b' * 40}').existsSync(), isFalse);
  });

  test('two instances with the same project have their own samples', () async {
    final wav = File('${dir.path}/kick.wav')..writeAsBytesSync([..._wav, 7]);
    final a = await start(), b = await start();
    await a.c.read(channelRackProvider.notifier).add(wav.path);
    await a.file.writeDocument('${dir.path}/k.musian', captureDocument(a.c));
    expect(await a.file.open('${dir.path}/k.musian'), isTrue);
    final sample = File(a.c.read(channelRackProvider).single.path);
    final held = sample.openSync(); // being read by the first one
    expect(await b.file.open('${dir.path}/k.musian'), isTrue);
    held.closeSync();
    expect(b.c.read(channelRackProvider).single.path, isNot(sample.path));
    expect(sample.readAsBytesSync(), [..._wav, 7]);
  });

  test('a mark another instance is looking at does not fail the opening', () {
    final root = Directory('${dir.path}/cache')..createSync();
    final cache = SampleCache();
    addTearDown(cache.release);
    cache.claim(root, 'a' * 40);
    final name = root.listSync().single.uri.pathSegments.last;
    final n = int.parse(RegExp(r'-(\d+)\.use$').firstMatch(name)!.group(1)!);
    final probing = File('${root.path}/${'b' * 40}.$pid-${n + 1}.use').openSync(mode: FileMode.append)
      ..lockSync(FileLock.exclusive);
    addTearDown(probing.closeSync);
    cache.claim(root, 'b' * 40);
    expect(cache.folders, {'a' * 40, 'b' * 40});
  });

  test('a clean exit, a save and a new project leave nothing to recover', () async {
    final a = await start();
    a.bpm(130);
    await a.fiveMinutes();
    await a.exit(); // "Não salvar"
    expect((await start()).offers, isEmpty);

    final b = await start();
    b.bpm(131);
    await b.fiveMinutes();
    b.savePath = '${dir.path}/b.musian';
    expect(await b.file.saveAs(), isTrue);
    await b.auto.idle;
    b.crash();
    final c = await start();
    expect(c.offers, isEmpty);

    c.bpm(132);
    await c.fiveMinutes();
    await c.file.newProject();
    await c.auto.idle;
    c.crash();
    expect((await start()).offers, isEmpty);
  });

  test('after a crash the last copy is offered and opens as unsaved', () async {
    final a = await start();
    a.savePath = '${dir.path}/tema.musian';
    await a.file.saveAs();
    a.bpm(130);
    await a.fiveMinutes();
    a.bpm(140);
    await a.fiveMinutes();
    a.crash();
    final saved = File('${dir.path}/tema.musian').readAsBytesSync();

    final b = await start();
    final o = b.offers.single;
    expect(o.name, 'tema');
    expect(o.projectPath, '${dir.path}/tema.musian');
    expect(o.time.toUtc(), DateTime.utc(2026, 1, 1, 12, 10));
    expect(await b.auto.recover(o), isTrue);
    expect(b.offers, isEmpty);
    expect(b.bpmNow, 140);
    expect(b.fileState.dirty, isTrue);
    expect(b.fileState.path, isNull); // saving asks where
    expect(b.fileState.name, 'tema (recuperado)');
    expect(File('${dir.path}/tema.musian').readAsBytesSync(), saved);

    // It is safe again at once: a second crash offers it, once.
    b.crash();
    final c = await start();
    expect(c.offers, hasLength(1));
    expect(await c.auto.recover(c.offers.single), isTrue);
    expect(c.bpmNow, 140);
    expect(c.fileState.name, 'tema (recuperado)');
  });

  test('a damaged last copy falls back to the one before', () async {
    final a = await start();
    a.bpm(130);
    await a.fiveMinutes();
    a.bpm(140);
    await a.fiveMinutes();
    a.crash();
    copies().last.writeAsBytesSync([1, 2, 3]);
    final b = await start();
    expect(await b.auto.recover(b.offers.single), isTrue);
    expect(b.bpmNow, 130);
  });

  test('nothing readable: message, still offered, current project kept', () async {
    final a = await start();
    a.bpm(130);
    await a.fiveMinutes();
    a.crash();
    copies().single.writeAsBytesSync([1, 2, 3]);
    final b = await start();
    expect(await b.auto.recover(b.offers.single), isFalse);
    expect(b.c.read(hintProvider), 'Não foi possível recuperar este projeto');
    expect(b.offers, hasLength(1));
    expect(b.bpmNow, 120);
  });

  test('work copied after a save is offered; a copy cut short by the exit is not', () async {
    final a = await start();
    a.savePath = '${dir.path}/s.musian';
    a.bpm(130);
    await a.fiveMinutes();
    await a.file.saveAs();
    await a.auto.idle;
    a.bpm(131);
    await a.fiveMinutes();
    a.crash();
    final b = await start();
    expect(await b.auto.recover(b.offers.single), isTrue);
    expect(b.bpmNow, 131);
    b.bpm(132);
    final copying = b.auto.now();
    await b.auto.closeCleanly(); // does not wait for it
    await copying;
    b.crash();
    expect((await start()).offers, isEmpty);
  });

  test('leaving at any moment of a copy leaves no offer', () async {
    for (var turns = 0; turns < 40; turns++) {
      final a = await start();
      expect(a.offers, isEmpty, reason: 'left after ${turns - 1} turns');
      a.bpm(130);
      await a.auto.now(); // the session exists
      a.bpm(131);
      final copying = a.auto.now();
      for (var i = 0; i < turns; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      await a.auto.closeCleanly();
      await copying; // the process may live long enough to finish it
      a.crash();
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a cleaned data folder gets its copy again', () async {
    final a = await start();
    a.bpm(130);
    await a.fiveMinutes();
    final session = copies().single.parent;
    for (final f in session.listSync().whereType<File>()) {
      try {
        f.deleteSync();
      } on FileSystemException {
        // the lock
      }
    }
    expect(copies(), isEmpty);
    expect(await a.auto.now(), isTrue);
    expect(copies(), hasLength(1));
  });

  test('discard is final; later asks again next time', () async {
    final a = await start();
    a.bpm(130);
    await a.fiveMinutes();
    a.crash();
    final b = await start();
    await b.auto.later();
    expect(b.offers, isEmpty);
    b.crash();
    final c = await start();
    await c.auto.discard(c.offers.single);
    expect(c.offers, isEmpty);
    c.crash();
    expect((await start()).offers, isEmpty);
    expect(copies(), hasLength(1)); // still among the last 10
  });

  test('a live instance is not offered, not pruned and not overwritten', () async {
    final clock = _Clock(); // both write at the very same instants
    final a = await start(clock), b = await start(clock);
    expect(b.offers, isEmpty);
    a.bpm(130);
    b.bpm(140);
    clock.advance(const Duration(minutes: 5));
    await a.auto.idle;
    await b.auto.idle;
    expect((await Future.wait(copies().map(bpmIn))).toSet(), {130, 140});
    final c = await start(clock);
    expect(c.offers, isEmpty);
    for (var i = 0; i < 11; i++) {
      b.bpm(150.0 + i);
      clock.advance(const Duration(minutes: 5));
      await a.auto.idle;
      await b.auto.idle;
    }
    expect(copies(), hasLength(11));
    a.crash();
    final d = await start(clock);
    expect(d.offers, hasLength(1));
    // Only one window asks about the same crash.
    expect((await start(clock)).offers, isEmpty);
    expect(await d.auto.recover(d.offers.single), isTrue);
    expect(d.bpmNow, 130);
  });

  test('samples travel with the copy, also when their source is gone', () async {
    final a = await start();
    final kick = File('${dir.path}/kick.wav')..writeAsBytesSync([..._wav, 7]);
    await a.c.read(channelRackProvider.notifier).add(kick.path);
    await a.fiveMinutes();
    kick.deleteSync();
    a.bpm(133);
    await a.fiveMinutes();
    copies().first.deleteSync();
    a.crash();
    final b = await start();
    expect(await b.auto.recover(b.offers.single), isTrue);
    final ch = b.c.read(channelRackProvider).single;
    expect(File(ch.path).readAsBytesSync(), [..._wav, 7]);
    // The cache may go too: the copy still feeds the save.
    for (final d in Directory('${dir.path}/cache').listSync().whereType<Directory>()) {
      d.deleteSync(recursive: true);
    }
    b.savePath = '${dir.path}/ok.musian';
    expect(await b.file.save(), isTrue);
    final l = await readMusianFile(b.savePath!, cacheRoot: Directory('${dir.path}/check'));
    expect(l.placeholders, isEmpty);
  });

  test('a folder that cannot be written: message, app goes on', () async {
    Directory('${dir.path}/data').createSync();
    File('${dir.path}/data/autosave').writeAsBytesSync([1]); // blocks the folder
    final a = await start();
    a.bpm(130);
    await a.fiveMinutes();
    expect(a.c.read(hintProvider), 'As cópias automáticas não estão funcionando');
    expect(a.bpmNow, 130);
    await a.exit();
  });

  /// Lets the real disk work until [done]; a loaded machine may take long.
  Future<void> until(WidgetTester tester, bool Function() done) async {
    final clock = Stopwatch()..start();
    while (!done() && clock.elapsed < const Duration(seconds: 25)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
  }

  testWidgets('the panel offers recovery and blocks the window until answered', (tester) async {
    late _App b;
    await tester.runAsync(() async {
      final a = _App(dir);
      await a.auto.start();
      a.bpm(137);
      await a.fiveMinutes();
      a.crash();
      b = _App(dir);
      await b.auto.start();
    });
    addTearDown(b.crash);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: b.c, child: const MusianApp()));
    await tester.pump();
    expect(find.byKey(const Key('recoveryPanel')), findsOneWidget);
    expect(find.textContaining('Sem título'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(b.c.read(projectProvider).isPlaying, isFalse);
    await tester.tap(find.text('Recuperar'));
    await until(tester, () => b.offers.isEmpty);
    expect(b.offers, isEmpty);
    await tester.pump();
    expect(find.byKey(const Key('recoveryPanel')), findsNothing);
    expect(b.bpmNow, 137);
    expect(b.titles.last, '• Musian — Sem título (recuperado)');
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('Novo keeps a copy of what was not saved', (tester) async {
    final a = _App(dir);
    addTearDown(a.crash);
    await tester.runAsync(a.auto.start);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: a.c, child: const MusianApp()));
    a.bpm(161);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Não salvar'));
    await until(tester, () => a.bpmNow == 120);
    expect(a.bpmNow, 120);
    expect(copies(), hasLength(1));
    await tester.runAsync(() async => expect(await bpmIn(copies().single), 161));
    await tester.pump(const Duration(seconds: 11));
  });
}

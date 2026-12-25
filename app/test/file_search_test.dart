import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/file_search.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_search'));
  tearDown(() => dir.deleteSync(recursive: true));
  void make(String rel) => File(p.join(dir.path, rel))
    ..createSync(recursive: true)
    ..writeAsBytesSync(const []);

  Future<SearchHits> settled(FileSearch s, String q) async {
    for (var i = 0; i < 400; i++) {
      final r = await s.find(q);
      if (!r.reading) return r;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    fail('still reading');
  }

  test('folding', () {
    expect(foldName('ÇÃO Ünï ÆØ'), 'cao uni aeo');
    expect(foldName('Ca\u0303o'), 'cao');
    expect(fileExt(r'C:\a.b\Kick.WAV'), '.wav');
    expect(fileExt(r'C:\a.b\Kick'), '');
  });

  test('finds by words, without case or accents, names that start so first', () async {
    make('Percussão/Caixa AÇÃO 01.wav');
    make('Percussão/fundo/acao.FLAC');
    make('Percussão/nota.txt');
    make('Bumbo.mp3');
    final s = IsolateFileSearch();
    addTearDown(s.dispose);
    s.read([dir.path, p.join(dir.path, 'Percussão')]); // the inner one counts once
    final r = await settled(s, 'acao');
    expect(r.paths.map(p.basename), ['acao.FLAC', 'Caixa AÇÃO 01.wav']);
    expect(r.total, 2);
    expect((await s.find('01 CAIXA')).paths, hasLength(1));
    expect((await s.find('nota')).paths, isEmpty);
    expect((await s.find('  ')).paths, isEmpty);
  });

  test("the copies of samples beside the presets are not found", () async {
    make('Instrumentos/Drum Pads/Samples/0123abcd_kick.wav');
    make('Instrumentos/Drum Pads/kick.musianpreset');
    make('Samples/kick.wav');
    final s = IsolateFileSearch();
    addTearDown(s.dispose);
    s.read([dir.path]);
    expect((await settled(s, 'kick')).paths.map(p.basename), unorderedEquals(['kick.musianpreset', 'kick.wav']));
  });

  test('missing folders and link loops do no harm; a new read replaces the old', () async {
    make('a/kick.wav');
    Process.runSync('cmd', ['/c', 'mklink', '/J', p.join(dir.path, 'a', 'loop'), dir.path]);
    final s = IsolateFileSearch();
    addTearDown(s.dispose);
    s.read([dir.path, p.join(dir.path, 'missing'), r'Z:\not\there']);
    expect((await settled(s, 'kick')).total, 1);
    make('b/kick2.wav');
    s.read([p.join(dir.path, 'b')]);
    final r = await settled(s, 'kick');
    expect(r.paths.map(p.basename), ['kick2.wav']);
    s.read(const []);
    expect((await settled(s, 'kick')).total, 0);
    Directory(p.join(dir.path, 'a', 'loop')).deleteSync();
  }, testOn: 'windows');

  test('reading again: a folder that is done shows, one still read keeps its old names', () async {
    make('a/kick 1.wav');
    make('b/kick 2.wav');
    final slow = Completer<void>();
    final names = FileNames(() {}, list: (dir) async* {
      if (p.basename(dir) == 'dead') await slow.future;
      yield* Directory(dir).list(followLinks: false);
    });
    final a = p.join(dir.path, 'a'), b = p.join(dir.path, 'b'), dead = p.join(dir.path, 'dead');
    Directory(dead).createSync();
    names.read([a, dead]);
    Future<List<String>> until(int n) async {
      for (var i = 0; i < 200 && names.find('kick', 9).total != n; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return names.find('kick', 9).paths.map(p.basename).toList();
    }

    expect(await until(1), ['kick 1.wav']);
    names.read([a, b, dead]); // the new one does not wait for the dead one
    expect(await until(2), ['kick 1.wav', 'kick 2.wav']);
    expect(names.find('kick', 9).reading, isTrue);
    make('a/kick 3.wav');
    names.read([a, b, dead]);
    expect(await until(3), hasLength(3));
    make('dead/kick 4.wav');
    slow.complete();
    expect(await until(4), hasLength(4));
    expect(names.find('kick', 9).reading, isFalse);
  });

  test('10,000 files: answers while reading, capped, without holding this isolate', () async {
    for (var d = 0; d < 20; d++) {
      final sub = Directory(p.join(dir.path, 'd$d'))..createSync();
      for (var i = 0; i < 500; i++) {
        File('${sub.path}/kick $d $i.wav').createSync();
      }
    }
    final s = IsolateFileSearch();
    addTearDown(s.dispose);
    var worst = Duration.zero;
    final beat = Stopwatch()..start();
    var last = Duration.zero;
    s.read([dir.path]);
    SearchHits r;
    do {
      r = await s.find('kick');
      expect(r.paths.length, lessThanOrEqualTo(kSearchLimit));
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final now = beat.elapsed;
      if (now - last > worst) worst = now - last;
      last = now;
    } while (r.reading);
    expect(r.total, 10000);
    expect(r.paths, hasLength(kSearchLimit));
    expect(worst, lessThan(const Duration(seconds: 1))); // generous: a loaded machine
  }, timeout: const Timeout(Duration(minutes: 5)));
}

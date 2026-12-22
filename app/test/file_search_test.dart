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

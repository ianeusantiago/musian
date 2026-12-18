import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

ProjectDocument _doc(Map<String, String> samples) => ProjectDocument(
      bpm: 128,
      swing: 0.2,
      patternLength: 16,
      songMode: true,
      metronome: true,
      masterVolume: 0.7,
      stretch: false,
      sampleRate: 44100,
      tracks: const [
        TrackDoc(id: 1, name: 'kick', colorIndex: 0, insert: 2, clips: [
          ClipDoc(sample: 'a', start: 0, offset: 1000, length: 5000, gain: 0.5),
          ClipDoc(sample: 'a', start: 96000, offset: 0, length: 9000, muted: true, originalBpm: 90),
        ]),
        TrackDoc(id: 2, name: 'snare', colorIndex: 1, volume: 0.4, mute: true, solo: true),
      ],
      channels: const [
        ChannelDoc(
          id: 1,
          name: 'kick',
          sample: 'a',
          insert: 4,
          steps: [true, false, true, false],
          notes: [
            NoteDoc(start: 0, length: 24, pitch: 72),
            NoteDoc(start: 24, length: 48, pitch: 60, velocity: 0.5),
            NoteDoc(start: 96, length: 24, pitch: 75, muted: true),
          ],
        ),
        ChannelDoc(id: 2, name: 'hat', sample: 'b', pan: -0.3),
      ],
      mixer: [
        const InsertDoc(index: 0, name: 'Master'),
        const InsertDoc(
            index: 1,
            name: 'Drums',
            volume: 1.1,
            pan: 0.2,
            stereoSep: 0.5,
            phase: true,
            swap: true,
            eq: [(120, 3), (900, -6), (9000, 12)]),
      ],
      samples: samples,
    );

Map<String, Object?> _noSamples(ProjectDocument d) => d.toJson()..remove('samples');

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('musian_doc'));
  tearDown(() => tmp.deleteSync(recursive: true));

  File put(String rel, List<int> bytes) =>
      File('${tmp.path}/$rel')..createSync(recursive: true)..writeAsBytesSync(bytes);

  group('document json', () {
    test('round trip', () {
      final d = _doc({'a': 'x', 'b': 'y'});
      final back = ProjectDocument.fromJson(jsonDecode(jsonEncode(d.toJson())) as Map);
      expect(back.toJson(), d.toJson());
    });

    test('newer version', () {
      final j = _doc({'a': 'x', 'b': 'y'}).toJson()..['version'] = 2;
      expect(() => ProjectDocument.fromJson(j), throwsA(isA<UnsupportedProjectVersion>()));
    });

    test('bad shape', () {
      final j = _doc({'a': 'x', 'b': 'y'}).toJson()..remove('format');
      expect(() => ProjectDocument.fromJson(j), throwsFormatException);
      final k = _doc({'a': 'x', 'b': 'y'}).toJson()..['tracks'] = 'nope';
      expect(() => ProjectDocument.fromJson(k), throwsFormatException);
      final u = _doc({'a': 'x'}).toJson(); // channel uses sample 'b'
      expect(() => ProjectDocument.fromJson(u), throwsFormatException);
    });

    test('unknown fields are ignored', () {
      final j = _doc({'a': 'x', 'b': 'y'}).toJson()..['future'] = 1;
      expect(ProjectDocument.fromJson(j).bpm, 128);
    });
  });

  group('zip', () {
    test('write + read restores document and bytes', () async {
      final a = put('src/a.wav', [1, 2, 3]);
      final b = put('src/b.wav', [4, 5]);
      final file = '${tmp.path}/song.musian';
      final r = await writeMusianFile(file, _doc({'a': a.path, 'b': b.path}));
      expect(r.missing, isEmpty);
      expect(File('$file.tmp').existsSync(), isFalse);
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(file, cacheRoot: cache);
      expect(_noSamples(l.doc), _noSamples(_doc({})));
      expect(File(l.samplePaths['a']!).readAsBytesSync(), [1, 2, 3]);
      expect(File(l.samplePaths['b']!).readAsBytesSync(), [4, 5]);
      expect(l.samplePaths['a']!.startsWith(cache.path), isTrue);
    });

    test('same name different content stored twice; same file once', () async {
      final k1 = put('one/kick.wav', [1]);
      final k2 = put('two/kick.wav', [2]);
      final doc = _doc({'a': k1.path, 'b': k2.path, 'c': k1.path});
      final file = '${tmp.path}/s.musian';
      await writeMusianFile(file, doc);
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(file, cacheRoot: cache);
      expect(l.doc.samples['a'], isNot(l.doc.samples['b']));
      expect(l.doc.samples['a'], l.doc.samples['c']);
      final files = Directory(File(l.samplePaths['a']!).parent.path).listSync();
      expect(files.length, 2);
      expect(File(l.samplePaths['a']!).readAsBytesSync(), [1]);
      expect(File(l.samplePaths['b']!).readAsBytesSync(), [2]);
    });

    test('missing source is skipped and reported', () async {
      final a = put('src/a.wav', [1]);
      final file = '${tmp.path}/s.musian';
      final r = await writeMusianFile(file, _doc({'a': a.path, 'b': '${tmp.path}/gone.wav'}));
      expect(r.missing, ['gone.wav']);
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(file, cacheRoot: cache);
      expect(l.doc.channels.map((c) => c.name), ['kick']);
      expect(l.doc.tracks.first.clips.length, 2);
    });

    test('truncated zip throws and leaves no files', () async {
      final a = put('src/a.wav', List.filled(5000, 7));
      final b = put('src/b.wav', [4]);
      final file = '${tmp.path}/s.musian';
      await writeMusianFile(file, _doc({'a': a.path, 'b': b.path}));
      final bytes = File(file).readAsBytesSync();
      File(file).writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));
      final cache = Directory('${tmp.path}/cache')..createSync();
      await expectLater(readMusianFile(file, cacheRoot: cache), throwsA(anything));
      expect(cache.listSync(), isEmpty);
    });

    test('garbage file throws FormatException', () async {
      final f = put('junk.musian', utf8.encode('hello'));
      final cache = Directory('${tmp.path}/cache')..createSync();
      await expectLater(readMusianFile(f.path, cacheRoot: cache), throwsFormatException);
      expect(cache.listSync(), isEmpty);
    });
  });

  test('captureDocument reads the providers', () async {
    final fake = FakeEngine();
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    await c.read(projectProvider.notifier).addFile('/k/kick 90bpm.wav');
    c.read(projectProvider.notifier).setBpm(100);
    c.read(mixerProvider.notifier).applyVolume(3, 1.0);
    c.read(channelRackProvider);
    final d = captureDocument(c);
    expect(d.bpm, 100);
    expect(d.tracks.single.clips.single.originalBpm, 90);
    expect(d.samples.values, ['/k/kick 90bpm.wav']);
    expect(d.mixer.length, kInsertCount);
    expect(d.mixer[3].volume, 1.0);
    expect(() => ProjectDocument.fromJson(jsonDecode(jsonEncode(d.toJson())) as Map),
        returnsNormally);
  });
}

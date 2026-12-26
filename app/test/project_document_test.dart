import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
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
        const InsertDoc(index: 0, name: 'Master', slotsOn: false, fx: [
          FxDoc(slot: 9, type: 5, params: [0.975, 0.6295]),
        ]),
        const InsertDoc(
            index: 1,
            name: 'Drums',
            volume: 1.1,
            pan: 0.2,
            stereoSep: 0.5,
            phase: true,
            swap: true,
            toMaster: false,
            sends: [SendDoc(to: 2, level: 0.5), SendDoc(to: 3, level: 0, sidechain: true)],
            eq: [(120, 3), (900, -6), (9000, 12)],
            fx: [
              FxDoc(slot: 0, type: 3, name: 'Sala', mix: 0.5, params: [0.6, 0.5, 0.05, 1]),
              FxDoc(slot: 3, type: 2, enabled: false, params: [0.5, 0.421, 1, 0.694]),
            ]),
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

    test('sends and toMaster survive the round trip; missing = none / on', () {
      final d = _doc({'a': 'x', 'b': 'y'});
      final back = ProjectDocument.fromJson(jsonDecode(jsonEncode(d.toJson())) as Map);
      final m = back.mixer[1];
      expect(m.toMaster, isFalse);
      expect([for (final s in m.sends) (s.to, s.level, s.sidechain)], [(2, 0.5, false), (3, 0.0, true)]);
      expect(back.mixer[0].toMaster, isTrue);
      expect(back.mixer[0].sends, isEmpty);
      final j = d.toJson();
      expect((j['mixer'] as List)[0].containsKey('sends'), isFalse);
      expect((j['mixer'] as List)[0].containsKey('toMaster'), isFalse);
      expect(j['version'], kProjectVersion);
    });

    test('fx survive the round trip; missing fx = no slots', () {
      final d = _doc({'a': 'x', 'b': 'y'});
      final back = ProjectDocument.fromJson(jsonDecode(jsonEncode(d.toJson())) as Map);
      expect(back.mixer[1].fx[0].name, 'Sala');
      expect(back.mixer[1].fx[0].mix, 0.5);
      expect(back.mixer[1].fx[1].enabled, isFalse);
      expect(back.mixer[1].fx[1].params, [0.5, 0.421, 1, 0.694]);
      expect(back.mixer[0].slotsOn, isFalse);
      expect(d.toJson()['version'], 4);
      final j = d.toJson();
      (j['mixer'] as List)[1].remove('fx');
      expect(ProjectDocument.fromJson(j).mixer[1].fx, isEmpty);
      (j['mixer'] as List)[1]['fx'] = [
        {'slot': 0, 'type': 3, 'params': 'nope'},
      ];
      expect(() => ProjectDocument.fromJson(j), throwsFormatException);
    });

    test('newer version', () {
      final j = _doc({'a': 'x', 'b': 'y'}).toJson()..['version'] = 5;
      expect(() => ProjectDocument.fromJson(j), throwsA(isA<UnsupportedProjectVersion>()));
    });

    for (final v in [1, 2, 3]) {
      test('version $v opens unchanged', () {
        final d = _doc({'a': 'x', 'b': 'y'});
        final back = ProjectDocument.fromJson(d.toJson()..['version'] = v);
        expect(back.toJson(), d.toJson()); // saved again as the current one
      });
    }

    test('bad shape', () {
      final j = _doc({'a': 'x', 'b': 'y'}).toJson()..remove('format');
      expect(() => ProjectDocument.fromJson(j), throwsFormatException);
      final k = _doc({'a': 'x', 'b': 'y'}).toJson()..['tracks'] = 'nope';
      expect(() => ProjectDocument.fromJson(k), throwsFormatException);
      final u = _doc({'a': 'x'}).toJson(); // channel uses sample 'b'
      expect(() => ProjectDocument.fromJson(u), throwsFormatException);
    });

    test('synth channel round trip: kind + params, no sample', () {
      final params = [for (var i = 0; i < 43; i++) i / 42];
      final d = _doc({'a': 'x', 'b': 'y'}).copyWith(channels: [
        ..._doc({}).channels,
        ChannelDoc(id: 3, name: 'Musian Synth', kind: 'synth', synthParams: params, insert: 2),
      ]);
      final j = jsonDecode(jsonEncode(d.toJson())) as Map;
      final cj = (j['channels'] as List)[2] as Map;
      expect(cj['kind'], 'synth');
      expect((cj['synth'] as Map)['params'], params);
      expect(cj.containsKey('sample'), isFalse);
      expect(j['version'], kProjectVersion);
      final back = ProjectDocument.fromJson(j);
      expect(back.toJson(), d.toJson());
      expect(back.channels[2].kind, 'synth');
      expect(back.channels[2].synthParams, params);
    });

    test('old channels without kind load as sampler', () {
      final j = jsonDecode(jsonEncode(_doc({'a': 'x', 'b': 'y'}).toJson())) as Map;
      for (final c in j['channels'] as List) {
        (c as Map).remove('kind');
      }
      final back = ProjectDocument.fromJson(j);
      expect(back.channels.map((c) => c.kind), ['sampler', 'sampler']);
      expect(back.channels.first.synthParams, isEmpty);
    });

    test('synth params must be numbers', () {
      final j = jsonDecode(jsonEncode(_doc({'a': 'x', 'b': 'y'}).toJson())) as Map;
      (j['channels'] as List).add({'id': 9, 'name': 's', 'kind': 'synth', 'synth': {'params': ['x']}});
      expect(() => ProjectDocument.fromJson(j), throwsFormatException);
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
      expect(tmp.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(file, cacheRoot: cache);
      expect(_noSamples(l.doc), _noSamples(_doc({})));
      expect(File(l.samplePaths['a']!).readAsBytesSync(), [1, 2, 3]);
      expect(File(l.samplePaths['b']!).readAsBytesSync(), [4, 5]);
      expect(l.samplePaths['a']!.startsWith(cache.path), isTrue);
    });

    test('synth channels survive write + read (no sample needed)', () async {
      final a = put('src/a.wav', [1, 2, 3]);
      final b = put('src/b.wav', [4, 5]);
      final file = '${tmp.path}/synth.musian';
      final d = _doc({'a': a.path, 'b': b.path});
      final withSynth = d.copyWith(channels: [
        ...d.channels,
        const ChannelDoc(id: 3, name: 'Lead', kind: 'synth', synthParams: [0.25, 0.5]),
      ]);
      await writeMusianFile(file, withSynth);
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(file, cacheRoot: cache);
      expect(l.doc.channels.map((c) => c.name), ['kick', 'hat', 'Lead']);
      expect(l.doc.channels.last.synthParams, [0.25, 0.5]);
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

    test('missing source keeps its channel and clips, with silence long enough for them', () async {
      final b = put('src/b.wav', [1]);
      final file = '${tmp.path}/s.musian';
      final r = await writeMusianFile(file, _doc({'a': '${tmp.path}/gone.mp3', 'b': b.path}));
      expect(r.missing, ['gone.mp3']);
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(file, cacheRoot: cache);
      expect(l.doc.channels.map((c) => c.name), ['kick', 'hat']);
      expect(l.doc.tracks.first.clips.length, 2);
      final silent = l.samplePaths['a']!;
      expect(l.placeholders, {silent: '${tmp.path}/gone.mp3'});
      expect(silent, endsWith('gone.mp3.wav'));
      final bytes = File(silent).readAsBytesSync();
      expect(String.fromCharCodes(bytes.take(4)), 'RIFF');
      // 16-bit mono at 8 kHz; clips reach frame 9000 at 44.1 kHz.
      expect((bytes.length - 44) / 2 / 8000, greaterThanOrEqualTo(9000 / 44100));
      expect(bytes.skip(44).every((x) => x == 0), isTrue);
    });

    test('files without missing samples have no new field', () {
      expect(_doc({'a': 'x', 'b': 'y'}).toJson().containsKey('missing'), isFalse);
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

  group('sample names', () {
    String nameOf(String path) => path.split(RegExp(r'[\\/]')).last;
    Directory cache() => Directory('${tmp.path}/cache');

    /// Opens [file] and saves it again from the extracted samples.
    Future<LoadedProject> round(String file) async {
      final l = await readMusianFile(file, cacheRoot: cache());
      final r = await writeMusianFile(file, l.doc.copyWith(samples: l.samplePaths));
      expect(r.missing, isEmpty);
      return l;
    }

    test('60 open and save rounds change nothing', () async {
      final a = put('src/a kick.wav', List.generate(3000, (i) => i % 251));
      final long = put('src/${'Violão gravação ' * 8}.wav', [4, 5, 6]);
      final hashLike = put('src/deadbeef_cafe0123_snare.wav', [7]);
      final file = '${tmp.path}/s.musian';
      final d = _doc({'a': a.path, 'b': long.path, 'c': hashLike.path});
      await writeMusianFile(file, d);
      final size = File(file).lengthSync();
      late LoadedProject l;
      Map<String, String>? names;
      for (var i = 0; i < 60; i++) {
        l = await round(file);
        names ??= l.doc.samples;
        expect(l.doc.samples, names);
        expect(File(file).lengthSync(), size, reason: 'round $i');
      }
      expect(File(l.samplePaths['a']!).readAsBytesSync(), a.readAsBytesSync());
      expect(File(l.samplePaths['b']!).readAsBytesSync(), [4, 5, 6]);
      expect(names!['a'], endsWith('_a kick.wav'));
      expect(names['b'], allOf(contains('_Viol_o grava__o'), endsWith('.wav')));
      expect(names['c'], endsWith('_deadbeef_cafe0123_snare.wav')); // the user's own name
    }, timeout: const Timeout(Duration(minutes: 3))); // hundreds of flushed files

    test('long names: short enough for Windows, extension kept, never mixed up', () async {
      final stem = 'x' * 180;
      final a = put('src/${stem}1.flac', [1]);
      final b = put('src/${stem}2.flac', [2]);
      final file = '${tmp.path}/s.musian';
      await writeMusianFile(file, _doc({'a': a.path, 'b': b.path, 'c': '${tmp.path}/${'y' * 240}.mp3'}));
      final l = await readMusianFile(file, cacheRoot: cache());
      expect(File(l.samplePaths['a']!).readAsBytesSync(), [1]);
      expect(File(l.samplePaths['b']!).readAsBytesSync(), [2]);
      for (final path in l.samplePaths.values) {
        expect(path.length - cache().path.length, lessThanOrEqualTo(125)); // 260 - 135 for the root
      }
      expect(l.samplePaths['a'], endsWith('.flac'));
    });

    /// What the first version wrote after [rounds] rounds.
    (File, Map<String, String>) grown(int rounds, Map<String, (String, List<int>)> samples) {
      final z = Archive();
      final names = <String, String>{};
      for (final MapEntry(:key, value: (name, bytes)) in samples.entries) {
        final h = '${sha1.convert(bytes).toString().substring(0, 8)}_';
        names[key] = 'samples/${h * rounds}$name';
        z.addFile(ArchiveFile.bytes(names[key]!, bytes));
      }
      z.addFile(ArchiveFile.bytes('project.json', utf8.encode(jsonEncode(_doc(names).toJson()))));
      return (put('old.musian', ZipEncoder().encodeBytes(z)), names);
    }

    test('a project whose names already grew too long opens and heals', () async {
      final (f, _) = grown(30, {'a': ('kick.wav', [1, 2]), 'b': ('snare.wav', [3])});
      final l = await round(f.path);
      expect(File(l.samplePaths['a']!).readAsBytesSync(), [1, 2]);
      expect(File(l.samplePaths['b']!).readAsBytesSync(), [3]);
      expect(nameOf(l.samplePaths['a']!).length, lessThan(30));
      final healed = await readMusianFile(f.path, cacheRoot: cache());
      expect(healed.doc.samples['a'], matches(RegExp(r'^samples/[0-9a-f]{8}_kick\.wav$')));
    });

    test('a sample taken from such a project keeps working when its source is gone', () async {
      final (f, _) = grown(30, {'a': ('kick.wav', [1, 2]), 'b': ('snare.wav', [3])});
      final sources = SampleSources();
      final l = await readMusianFile(f.path, cacheRoot: cache());
      sources.opened(f.path, l);
      cache().deleteSync(recursive: true);
      final to = '${tmp.path}/new.musian';
      final r = await writeMusianFile(to, l.doc.copyWith(samples: l.samplePaths), sources: sources);
      expect(r.missing, isEmpty);
      expect(r.entries.values, everyElement(hasLength(lessThan(40))));
      final n = await readMusianFile(to, cacheRoot: cache());
      expect(File(n.samplePaths['a']!).readAsBytesSync(), [1, 2]);
    });

    test('entries that shorten to the same name stay apart', () async {
      final z = Archive();
      final names = {'a': 'samples/${'z' * 300}1.wav', 'b': 'samples/${'z' * 300}2.wav'};
      z
        ..addFile(ArchiveFile.bytes(names['a']!, [1]))
        ..addFile(ArchiveFile.bytes(names['b']!, [2]))
        ..addFile(ArchiveFile.bytes('project.json', utf8.encode(jsonEncode(_doc(names).toJson()))));
      final f = put('odd.musian', ZipEncoder().encodeBytes(z));
      final l = await round(f.path);
      expect(File(l.samplePaths['a']!).readAsBytesSync(), [1]);
      expect(File(l.samplePaths['b']!).readAsBytesSync(), [2]);
    });
  });

  group('hostile input', () {
    File zipOf(String name, Map<String, String> samples, List<String> entries) {
      final a = Archive();
      for (final e in entries) {
        a.addFile(ArchiveFile.bytes(e, [9, 9]));
      }
      final d = _doc(samples).toJson();
      a.addFile(ArchiveFile.bytes('project.json', utf8.encode(jsonEncode(d))));
      return put(name, ZipEncoder().encodeBytes(a));
    }

    Future<void> expectRejected(File f) async {
      final cache = Directory('${tmp.path}/cache')..createSync();
      await expectLater(readMusianFile(f.path, cacheRoot: cache), throwsFormatException);
      expect(cache.listSync(), isEmpty);
      expect(File('${tmp.path}/evil.wav').existsSync(), isFalse);
    }

    for (final v in [
      r'samples\..\..\evil.wav',
      'samples/../evil.wav',
      '../evil.wav',
      '/evil.wav',
      r'C:\evil.wav',
      'samples/C:evil.wav',
      'samples/',
    ]) {
      test('sample value $v', () async {
        final f = zipOf('h.musian', {'a': v, 'b': v}, ['samples/x.wav']);
        await expectRejected(f);
      });
    }

    test('hostile entry names write nothing outside', () async {
      final f = zipOf('h2.musian', {'a': 'samples/x.wav', 'b': 'samples/x.wav'},
          ['../evil.wav', '/abs/evil.wav', r'samples\..\evil.wav', 'samples/x.wav']);
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(f.path, cacheRoot: cache);
      expect(File('${tmp.path}/evil.wav').existsSync(), isFalse);
      expect(File('${cache.path}/evil.wav').existsSync(), isFalse);
      expect(l.samplePaths['a']!.startsWith(cache.path), isTrue);
    });

    test('failed open keeps an existing extraction', () async {
      final a = put('src/a.wav', [1]);
      final b = put('src/b.wav', [2]);
      final file = '${tmp.path}/s.musian';
      await writeMusianFile(file, _doc({'a': a.path, 'b': b.path}));
      final cache = Directory('${tmp.path}/cache')..createSync();
      final l = await readMusianFile(file, cacheRoot: cache);
      // same path+mtime, but a zip missing a referenced sample
      final stamp = File(file).statSync().modified;
      final bad = zipOf('bad.musian', {'a': 'samples/x.wav', 'b': 'samples/y.wav'}, ['samples/x.wav']);
      bad.setLastModifiedSync(stamp);
      await expectLater(readMusianFile(bad.path, cacheRoot: cache), throwsFormatException);
      expect(File(l.samplePaths['a']!).existsSync(), isTrue);
    });

    test('newer version passes through readMusianFile', () async {
      final a = Archive()
        ..addFile(ArchiveFile.bytes('project.json',
            utf8.encode(jsonEncode(_doc({'a': 'samples/x', 'b': 'samples/x'}).toJson()..['version'] = 5))));
      final f = put('v4.musian', ZipEncoder().encodeBytes(a));
      final cache = Directory('${tmp.path}/cache')..createSync();
      await expectLater(readMusianFile(f.path, cacheRoot: cache),
          throwsA(isA<UnsupportedProjectVersion>()));
    });

    test('failed save leaves existing target intact', () async {
      final a = put('src/a.wav', [1]);
      final target = put('s.musian', [5, 5, 5]);
      final lock = target.openSync(mode: FileMode.append); // cannot be replaced
      try {
        await expectLater(
            writeMusianFile(target.path, _doc({'a': a.path, 'b': a.path})), throwsA(anything));
      } finally {
        lock.closeSync();
      }
      expect(tmp.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
      expect(target.readAsBytesSync(), [5, 5, 5]);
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

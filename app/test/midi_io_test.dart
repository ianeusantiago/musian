import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/project/midi_file.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/midi_io.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/step_props.dart';

import 'fake_engine.dart';

/// Refuses synth channels after the first [allowed].
class _FullEngine extends FakeEngine {
  int allowed = 1;
  @override
  int addSynthChannel() => allowed-- > 0 ? super.addSynthChannel() : -1;
}

class _Env {
  _Env(this.dir, [FakeEngine? engine]) : fake = engine ?? FakeEngine() {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      midiOpenPickerProvider.overrideWithValue(() async => openPath),
      midiSavePickerProvider.overrideWithValue((name) async {
        suggested.add(name);
        return pick?.future ?? savePath;
      }),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    c.read(projectFileProvider);
    c.read(channelRackProvider);
  }
  final Directory dir;
  final FakeEngine fake;
  final suggested = <String>[];
  String? openPath, savePath;
  Completer<String?>? pick;
  late final ProviderContainer c;

  MidiIo get io => c.read(midiIoProvider);
  History get history => c.read(historyProvider.notifier);
  ChannelRack get rack => c.read(channelRackProvider.notifier);
  Patterns get pats => c.read(patternsProvider.notifier);
  ProjectState get project => c.read(projectProvider.notifier);
  List<ChannelModel> get channels => c.read(channelRackProvider);
  PatternsModel get patterns => c.read(patternsProvider);
  ProjectModel get model => c.read(projectProvider);
  String? get hint => c.read(hintProvider);

  Future<bool> import(MidiSong s, [String name = 'tema']) async {
    openPath = '${dir.path}/$name.mid';
    File(openPath!).writeAsBytesSync(encodeMidi(s));
    return io.importFile();
  }

  Future<MidiSong> export({required bool song}) async {
    savePath = '${dir.path}/out.mid';
    expect(await io.export(song: song), isTrue, reason: hint);
    return decodeMidi(File(savePath!).readAsBytesSync());
  }
}

MidiNote _n(int start, int length, int pitch, [int velocity = 100]) =>
    MidiNote(start: start, length: length, pitch: pitch, velocity: velocity);

NoteModel _m(int start, int length, int pitch, {double velocity = 1, bool muted = false, bool slide = false}) =>
    NoteModel(
        id: newNoteId(), start: start, length: length, pitch: pitch, velocity: velocity, muted: muted, slide: slide);

List<(int, int, int)> _of(MidiTrack t) => [for (final n in t.notes) (n.start, n.length, n.pitch)];

MidiSong _twoParts() => MidiSong(
      tempos: [MidiTempo.bpm(0, 150)],
      tracks: [
        MidiTrack(name: 'Baixo', channel: 0, notes: [_n(0, 96, 40, 127), _n(400, 48, 43, 64)]),
        MidiTrack(name: 'Bateria', channel: 9, notes: [_n(0, 24, 36)]),
      ],
    );

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_midi'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  _Env env([FakeEngine? engine]) {
    final e = _Env(dir, engine);
    addTearDown(e.c.dispose);
    return e;
  }

  group('import', () {
    test('one pattern and one synth channel per track; undo and redo in one step', () async {
      final e = env();
      expect(await e.import(_twoParts()), isTrue);

      expect(e.patterns.patterns.map((p) => p.name), ['Pattern 1', 'tema']);
      final p = e.patterns.currentPattern;
      expect(p.name, 'tema');
      expect(p.length, 32); // two bars
      expect(e.channels.map((c) => (c.name, c.isSynth)), [('Baixo', true), ('Bateria', true)]);
      final bass = e.channels.first;
      expect(bass.notes.map((n) => (n.start, n.length, n.pitch)), [(0, 96, 40), (400, 48, 43)]);
      expect(bass.notes.last.velocity, closeTo(64 / 127, 1e-9));
      final ep = e.pats.engineId(p.id);
      expect(e.fake.notesIn[(ep, bass.id)], hasLength(2));
      expect(e.fake.patterns[ep], 32);
      expect(e.model.bpm, 150); // the project was empty
      expect(e.model.tracks, isEmpty);
      expect(e.c.read(projectFileProvider).dirty, isTrue);
      expect(e.history.depth, 1);

      await e.history.undo();
      expect(e.channels, isEmpty);
      expect(e.fake.channels, isEmpty);
      expect(e.patterns.patterns.map((p) => p.name), ['Pattern 1']);
      expect(e.fake.patterns, hasLength(1));
      expect(e.patterns.current, 1);
      expect(e.model.bpm, 120);

      e.history.redo();
      expect(e.channels.map((c) => c.name), ['Baixo', 'Bateria']);
      expect(e.channels.first.notes, hasLength(2));
      expect(e.fake.notesIn[(e.pats.engineId(p.id), e.channels.first.id)], hasLength(2));
      expect(e.model.bpm, 150);
      await e.history.undo();
      expect(e.fake.channels, isEmpty);
      expect(e.model.bpm, 120);
    });

    test('edits after the import undo and redo across it', () async {
      final e = env();
      await e.import(_twoParts());
      final id = e.channels.first.id;
      expect(e.rack.rename(id, 'Sub'), isTrue);
      await e.history.undo();
      await e.history.undo();
      e.history.redo();
      e.history.redo();
      expect(e.channels.map((c) => c.name), ['Sub', 'Bateria']);
    });

    test('a project with content keeps its tempo, channels and patterns', () async {
      final e = env();
      final id = e.rack.addSynthUndoable();
      e.rack.commitNotes(id, const [], [_m(0, 24, 60)]);
      expect(await e.import(_twoParts()), isTrue);
      expect(e.model.bpm, 120);
      expect(e.channels, hasLength(3));
      expect(e.channels.first.notes, isEmpty); // nothing in the new pattern
      await e.history.undo();
      expect(e.channels.single.notes, hasLength(1));
    });

    test('unnamed tracks and one track split by channel get distinct names', () async {
      final e = env();
      await e.import(MidiSong(tracks: [
        MidiTrack(channel: 2, notes: [_n(0, 24, 60)]),
        MidiTrack(channel: 9, notes: [_n(0, 24, 36)]),
        MidiTrack(name: 'Piano', channel: 0, notes: [_n(0, 24, 60)]),
        MidiTrack(name: 'Piano', channel: 1, notes: [_n(0, 24, 60)]),
      ]));
      expect(e.channels.map((c) => c.name), ['MIDI 1', 'Bateria', 'Piano (canal 1)', 'Piano (canal 2)']);
    });

    test('length rounds up to bars of the time signature', () async {
      final e = env();
      await e.import(MidiSong(
          signatures: const [MidiTimeSig(0, 3, 4)], tracks: [MidiTrack(notes: [_n(288, 24, 60)])]));
      expect(e.patterns.currentPattern.length, 24); // two 3/4 bars
      expect(e.c.read(markersProvider).single.label, startsWith('3/4'));
      await e.history.undo();
      expect(e.c.read(markersProvider), isEmpty);
    });

    test('a song longer than a pattern holds is split and laid out in the Playlist', () async {
      final e = env();
      final song = MidiSong(tempos: [
        MidiTempo.bpm(0, 90)
      ], tracks: [
        MidiTrack(name: 'A', notes: [for (var bar = 0; bar < 70; bar++) _n(bar * 384, 384, 60 + bar % 12)]),
      ]);
      expect(await e.import(song), isTrue);
      final made = e.patterns.patterns.skip(1).toList();
      expect(made.map((p) => (p.name, p.length)), [('tema (1)', 512), ('tema (2)', 512), ('tema (3)', 96)]);
      expect(e.channels, hasLength(1));
      final id = e.channels.single.id;
      expect(made.map((p) => p.dataFor(id).notes.length), [32, 32, 6]);
      expect(e.model.tracks.single.clips.map((c) => (c.pattern, c.ticks!.start, c.ticks!.length)), [
        (made[0].id, 0, 512 * 24),
        (made[1].id, 512 * 24, 512 * 24),
        (made[2].id, 1024 * 24, 96 * 24),
      ]);
      expect(e.hint, contains('3 patterns'));

      final back = await e.export(song: true);
      expect(_of(back.tracks.single), _of(song.tracks.single));

      await e.history.undo();
      expect(e.project.allClips, isEmpty);
      expect(e.fake.clips, isEmpty);
      expect(e.patterns.patterns, hasLength(1));
      e.history.redo();
      expect(e.project.allClips, hasLength(3));
    });

    test('splits fall on the bar line fewest notes cross', () async {
      final e = env();
      // One note per bar, except a pad held from bar 30 to 34 (over line 32).
      await e.import(MidiSong(tracks: [
        MidiTrack(notes: [
          for (var bar = 0; bar < 40; bar++) _n(bar * 384, 384, 60),
          _n(30 * 384, 4 * 384, 72),
        ]),
      ]));
      final made = e.patterns.patterns.skip(1).toList();
      expect(made.map((p) => p.length), [30 * 16, 10 * 16]);
      final id = e.channels.single.id;
      expect(made[1].dataFor(id).notes.map((n) => (n.start, n.length, n.pitch)), contains((0, 4 * 384, 72)));
      expect(e.hint, isNot(contains('dividida')));
    });

    test('a note that must be cut continues in the next pattern, and the message says so', () async {
      final e = env();
      await e.import(MidiSong(tracks: [
        MidiTrack(notes: [_n(0, 70 * 384, 48, 90), _n(0, 24, 60), _n(32 * 384 - 24, 24 + 6, 61)]),
      ]));
      final made = e.patterns.patterns.skip(1).toList();
      expect(made.map((p) => p.length), [512, 512, 96]);
      final id = e.channels.single.id;
      List<(int, int, int)> of(int i) =>
          [for (final n in made[i].dataFor(id).notes) (n.start, n.length, n.pitch)];
      // A release just past the line is trimmed, not struck again.
      expect(of(0), [(0, 24, 60), (0, 32 * 384, 48), (32 * 384 - 24, 24, 61)]);
      expect(of(1), [(0, 32 * 384, 48)]);
      expect(of(2), [(0, 6 * 384, 48)]);
      expect(made[2].dataFor(id).notes.single.velocity, closeTo(90 / 127, 1e-9));
      expect(e.hint, contains('1 nota dividida'));
    });

    test('tempo: the one in force at the first note; what is not used is said', () async {
      final e = env();
      await e.import(MidiSong(
          tempos: [MidiTempo.bpm(0, 100), MidiTempo.bpm(96, 140), MidiTempo.bpm(960, 90)],
          tracks: [MidiTrack(notes: [_n(192, 24, 60)])]));
      expect(e.model.bpm, closeTo(140, 1e-3));
      expect(e.hint, contains('andamento'));
      e.project.setBpm(99); // set by hand after the import
      await e.history.undo();
      expect(e.model.bpm, 99);
      e.rack.addSynthUndoable();
      await e.import(_twoParts());
      expect(e.model.bpm, 99);
      expect(e.hint, contains('andamento do projeto mantido'));
    });

    List<(double, double, int)> tempoOfEngine(_Env e) =>
        [for (final p in e.fake.tempoMap) (p.tick.toDouble(), double.parse(p.bpm.toStringAsFixed(2)), p.curve)];

    test('tempo changes become a tempo clip, one undo step with the rest', () async {
      final e = env();
      final song = MidiSong(tempos: [
        MidiTempo.bpm(0, 100), MidiTempo.bpm(384, 140), MidiTempo.bpm(480, 140), MidiTempo.bpm(576, 5),
        MidiTempo.bpm(9000, 90), // after the last bar
      ], signatures: const [
        MidiTimeSig(0, 3, 4), MidiTimeSig(576, 4, 4),
      ], tracks: [
        MidiTrack(notes: [_n(0, 96, 60), _n(700, 96, 62)]),
      ]);
      expect(await e.import(song), isTrue);
      const map = [(0.0, 100.0, 1), (384.0, 140.0, 1), (576.0, 10.0, 1), (960.0, 10.0, 1)];
      expect(tempoOfEngine(e), map);
      expect(e.model.bpm, closeTo(100, 1e-3));
      // Tempo only acts on the song: the pattern is laid out for it.
      expect(e.project.allClips.where((c) => c.isPattern).map((c) => c.ticks!.start), [0]);
      expect(e.c.read(markersProvider).map((m) => (m.tick, m.num, m.den)), [(0, 3, 4), (576, 4, 4)]);
      expect(e.hint, contains('andamento'));
      expect(e.history.depth, 1);
      await e.history.undo();
      expect(e.c.read(automationsProvider), isEmpty);
      expect(e.project.allClips, isEmpty);
      expect(e.fake.tempoMap, isEmpty);
      expect(e.model.bpm, 120);
      e.history.redo();
      expect(tempoOfEngine(e), map);
    });

    test('tempo changes stay out of a project with content', () async {
      final e = env();
      e.rack.addSynthUndoable();
      await e.import(MidiSong(tempos: [
        MidiTempo.bpm(0, 120), MidiTempo.bpm(96, 140),
      ], tracks: [
        MidiTrack(notes: [_n(0, 24, 60), _n(192, 24, 60)]),
      ]));
      expect(e.c.read(automationsProvider), isEmpty);
      expect(e.hint, contains('andamento do projeto mantido'));
    });

    test('a file with more tempo changes than the engine takes keeps the first', () async {
      final e = env();
      await e.import(MidiSong(tempos: [
        for (var i = 0; i < 66000; i++) MidiTempo.bpm(i, i.isEven ? 100 : 110),
      ], tracks: [
        MidiTrack(notes: [_n(0, 24, 60), _n(66000, 24, 60)]),
      ]));
      expect(e.c.read(automationsProvider), isEmpty);
      expect(e.model.bpm, closeTo(100, 1e-3));
      expect(e.hint, contains('mudanças de andamento não importadas'));
    });

    Future<void> expectRefused(_Env e, List<int> bytes, Pattern message) async {
      final calls = e.fake.calls.length;
      final revision = e.c.read(historyProvider).revision;
      e.openPath = '${dir.path}/bad.mid';
      File(e.openPath!).writeAsBytesSync(bytes);
      expect(await e.io.importFile(), isFalse);
      expect(e.hint, contains(message));
      expect(e.fake.calls, hasLength(calls));
      expect(e.c.read(historyProvider).revision, revision);
      expect(e.c.read(projectFileProvider).dirty, isFalse);
      expect(e.channels, isEmpty);
      expect(e.patterns.patterns, hasLength(1));
    }

    test('malformed, empty, missing or cancelled: a message and nothing changes', () async {
      final e = env();
      final good = encodeMidi(_twoParts());
      await expectRefused(e, good.sublist(0, good.length - 3), 'incompleto');
      await expectRefused(e, const [1, 2, 3], 'não é um arquivo MIDI');
      await expectRefused(e, encodeMidi(const MidiSong(name: 'x')), 'não tem notas');
      e.openPath = '${dir.path}/nope.mid';
      expect(await e.io.importFile(), isFalse);
      expect(e.hint, 'Não foi possível abrir este arquivo');
      e.openPath = null;
      expect(await e.io.importFile(), isFalse);
      expect(e.c.read(historyProvider).canUndo, isFalse);
    });

    test('more notes than the engine takes per pattern is refused whole', () async {
      final e = env();
      await expectRefused(
          e,
          encodeMidi(MidiSong(tracks: [
            MidiTrack(notes: [for (var i = 0; i < 4097; i++) _n(i, 1, i % 128)]),
          ])),
          'notas demais');
    });

    test('an engine failure half-way rolls everything back', () async {
      final e = env(_FullEngine());
      expect(await e.import(_twoParts()), isFalse);
      expect(e.channels, isEmpty);
      expect(e.fake.channels, isEmpty);
      expect(e.fake.patterns, hasLength(1));
      expect(e.model.bpm, 120);
      expect(e.c.read(historyProvider).canUndo, isFalse);
      expect(e.hint, 'Não foi possível importar este MIDI');
    });
  });

  group('export', () {
    test('current pattern: notes and steps with their properties, one track per channel', () async {
      final e = env();
      e.project.setBpm(140);
      final a = e.rack.addSynthUndoable(), b = e.rack.addSynthUndoable();
      e.rack.addSynthUndoable(); // empty: no track
      e.rack.rename(a, 'Lead');
      e.rack.rename(b, 'Kick');
      e.rack.commitNotes(a, const [], [
        _m(0, 48, 72),
        _m(48, 24, 74, velocity: 0.5),
        _m(96, 24, 76, muted: true),
        _m(96, 24, 77, slide: true),
      ]);
      e.rack.applyStepData(b, [for (var i = 0; i < 16; i++) i == 0 || i == 4 || i == 8],
          const {4: StepProps(pitch: 60, velocity: 1, shift: 0.5), 8: StepProps(rep: 2)});

      final s = await e.export(song: false);
      expect(e.suggested.single, 'Sem título - Pattern 1.mid');
      expect(s.tempos.single.bpm, closeTo(140, 1e-3));
      expect(s.tracks.map((t) => t.name), ['Lead', 'Kick']);
      expect(s.tracks.map((t) => t.channel).toSet(), hasLength(2));
      expect(_of(s.tracks[0]), [(0, 48, 72), (48, 24, 74)]);
      expect(s.tracks[0].notes.map((n) => n.velocity), [127, 64]);
      expect(_of(s.tracks[1]), [(0, 24, 72), (108, 24, 60), (192, 12, 72), (204, 12, 72)]);
      expect(s.tracks[1].notes.map((n) => n.velocity), [99, 127, 99, 99]);
      expect(e.hint, 'MIDI exportado: out.mid');
    });

    test('step swing is written; notes do not swing', () async {
      final e = env();
      final a = e.rack.addSynthUndoable();
      e.project.setSwing(0.5);
      e.rack.applySteps(a, [for (var i = 0; i < 16; i++) i < 2]);
      e.rack.applyNotes(a, [_m(24, 24, 60)]);
      expect(_of((await e.export(song: false)).tracks.single), [(0, 24, 72), (24, 24, 60), (30, 24, 72)]);
    });

    test('whole song: clips loop, start inside the pattern and cut notes; muted ones stay out', () async {
      final e = env();
      final a = e.rack.addSynthUndoable();
      e.rack.applyNotes(a, [_m(0, 48, 60), _m(192, 96, 64)]);
      final p = e.patterns.current, ep = e.pats.engineId(p);
      final t0 = e.project.ensureTrack(0), t1 = e.project.ensureTrack(1);
      e.project.addPatternClip(t0, p, ep, (start: 384, length: 384 + 240, offset: 0));
      e.project.addPatternClip(t0, p, ep, (start: 1536, length: 192, offset: 192));
      e.project.addPatternClip(t0, p, ep, (start: 3000, length: 384, offset: 0), muted: true);
      e.project.addPatternClip(t1, p, ep, (start: 5000, length: 384, offset: 0));
      e.project.toggleMute(t1);
      final s = await e.export(song: true);
      expect(_of(s.tracks.single), [
        (384, 48, 60), (576, 96, 64), // first pass
        (768, 48, 60), (960, 48, 64), // second pass, cut at the clip end
        (1536, 96, 64),
      ]);
      expect(e.suggested.single, 'Sem título.mid');
    });

    test('song signatures and tempo automation', () async {
      final e = env();
      final a = e.rack.addSynthUndoable();
      e.rack.applyNotes(a, [_m(0, 48, 60)]);
      e.pats.paintClip(0, 0);
      e.c.read(markersProvider.notifier).add(0, type: MarkerType.timeSig, num: 6, den: 8);
      final id = e.c.read(automationsProvider.notifier).createTempoClip();
      expect(id, isNotNull);
      e.project.setBpm(77); // the automation (120) drives the song
      final s = await e.export(song: true);
      expect(s.tempos.first.tick, 0);
      expect(s.tempos.first.bpm, closeTo(120, 0.1));
      expect((s.signatures.single.num, s.signatures.single.den), (6, 8));
    });

    test('the tempo map and the signatures survive export and import', () async {
      final e = env();
      final a = e.rack.addSynthUndoable();
      e.rack.applyNotes(a, [_m(0, 48, 60)]);
      e.project.setBpm(150);
      for (var i = 0; i < 4; i++) {
        e.pats.paintClip(0, e.project.tickFrames(i * 384));
      }
      final autos = e.c.read(automationsProvider.notifier);
      // Starts on the second bar: the project tempo holds before it.
      e.history.run(CreateAutomationClipCommand(autos, const AutoTarget(kAutoTempo), 'Tempo', tempoNorm(100),
          at: (start: 384, length: 768, offset: 0)));
      final id = e.c.read(automationsProvider).single.id;
      autos.setPoints(id, [
        AutoPoint(0, tempoNorm(100)),
        AutoPoint(192, tempoNorm(180), type: CurveType.hold),
        AutoPoint(768, tempoNorm(80)),
      ]);
      e.c.read(markersProvider.notifier)
        ..add(0, type: MarkerType.timeSig, num: 6, den: 8)
        ..add(576, type: MarkerType.timeSig, num: 5, den: 4);
      final s = await e.export(song: true);
      List<(int, double)> tempos(MidiSong s) =>
          [for (final t in s.tempos) (t.tick, double.parse(t.bpm.toStringAsFixed(1)))];
      final want = [
        (0, 150.0),
        for (var i = 0; i < 8; i++) (384 + 24 * i, 100.0 + 10 * i), // the ramp, in sixteenths
        (576, 180.0),
        (1152, 80.0),
      ];
      expect(tempos(s), want);
      expect(s.signatures.map((g) => (g.tick, g.num, g.den)), [(0, 6, 8), (576, 5, 4)]);

      final f = env()..openPath = e.savePath;
      expect(await f.io.importFile(), isTrue);
      expect(f.c.read(markersProvider).map((m) => (m.tick, m.num, m.den)), [(0, 6, 8), (576, 5, 4)]);
      expect(tempos(await f.export(song: true)), want);
    });

    test('nothing to export: a message and no dialog', () async {
      final e = env();
      e.rack.addSynthUndoable();
      expect(await e.io.export(song: false), isFalse);
      expect(await e.io.export(song: true), isFalse);
      expect(e.suggested, isEmpty);
      expect(e.hint, contains('notas para exportar'));
    });

    test('cancelled or failed export keeps the old file', () async {
      final e = env();
      final a = e.rack.addSynthUndoable();
      e.rack.applyNotes(a, [_m(0, 48, 60)]);
      expect(await e.io.export(song: false), isFalse); // cancelled
      final old = File('${dir.path}/old.mid')..writeAsBytesSync([5, 5, 5]);
      e.savePath = old.path;
      final lock = old.openSync(mode: FileMode.append);
      expect(await e.io.export(song: false), isFalse);
      lock.closeSync();
      expect(old.readAsBytesSync(), [5, 5, 5]);
      expect(e.hint, 'Não foi possível exportar o MIDI');
      expect(dir.listSync(), hasLength(1));
    }, testOn: 'windows');

    test('nothing is written when another project was opened meanwhile', () async {
      final e = env();
      e.rack.applyNotes(e.rack.addSynthUndoable(), [_m(0, 48, 60)]);
      final pick = Completer<String?>();
      e.pick = pick;
      final done = e.io.export(song: false);
      await e.c.read(projectFileProvider.notifier).newProject();
      pick.complete('${dir.path}/x.mid');
      expect(await done, isFalse);
      expect(dir.listSync(), isEmpty);
      expect(e.hint, contains('projeto mudou'));
    });

    test('export then import gives the same notes', () async {
      final e = env();
      final a = e.rack.addSynthUndoable();
      e.rack.applyNotes(a, [_m(0, 50, 60, velocity: 0.5), _m(24, 50, 60), _m(101, 7, 127), _m(200, 90, 0)]);
      final before = [for (final n in e.channels.single.notes) (n.start, n.length, n.pitch)];
      await e.export(song: false);
      final f = env()..openPath = e.savePath;
      expect(await f.io.importFile(), isTrue);
      expect([for (final n in f.channels.single.notes) (n.start, n.length, n.pitch)], before);
      expect(f.patterns.currentPattern.length, 16);
    });
  });

  testWidgets('Arquivo menu has the MIDI entries', (tester) async {
    final e = env();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: e.c, child: const MusianApp()));
    await tester.pump();
    await tester.tap(find.text('Arquivo'));
    await tester.pumpAndSettle();
    expect(find.text('Importar MIDI…'), findsOneWidget);
    expect(find.text('Exportar MIDI do pattern…'), findsOneWidget);
    await tester.tap(find.text('Exportar MIDI da música…'));
    await tester.pumpAndSettle();
    expect(e.hint, contains('notas para exportar'));
    await tester.pump(const Duration(seconds: 5));
  });
}

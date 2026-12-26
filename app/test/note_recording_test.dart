import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/note_recording.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';

import 'fake_engine.dart';

/// 48 kHz, 120 BPM: 250 frames per tick.
const kFpt = 250;

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late int ch;

  Recording rec() => c.read(recordingProvider.notifier);
  NoteRecording notes() => c.read(noteRecordingProvider.notifier);
  Patterns pats() => c.read(patternsProvider.notifier);
  ProjectState project() => c.read(projectProvider.notifier);
  void poll() => c.read(midiInputsProvider.notifier).poll();

  setUp(() {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);
    c.listen(recordingProvider, (_, _) {});
    ch = c.read(channelRackProvider.notifier).addSynth();
    c.read(selectedChannelProvider.notifier).select(ch);
  });
  tearDown(() => c.dispose());

  var nextNote = 0;

  /// A note from [on] to [off] ticks; the clock runs with the ticks from [at].
  List<MidiEvent> note(int pitch, double on, double off,
      {int? channel, int pass = 1, int pattern = 1, double vel = .5, double at = 0,
       MidiEventState state = MidiEventState.playing, MidiEventState? offState}) {
    final id = ++nextNote;
    MidiEvent e(MidiEventType t, double tick, MidiEventState s) => MidiEvent(
        type: t, tick: tick, frame: (tick * kFpt).round(), clock: ((at + tick) * kFpt).round(), data: pitch,
        value: vel, channel: channel ?? ch, state: s, pass: pass, pattern: pattern, note: id);
    return [e(MidiEventType.noteOn, on, state), e(MidiEventType.noteOff, off, offState ?? state)];
  }

  MidiEvent mark(double clock, double tick, {bool on = true, int pass = 1, int pattern = 1}) => MidiEvent(
      type: MidiEventType.transport, tick: tick, frame: (tick * kFpt).round(), clock: (clock * kFpt).round(),
      state: on ? MidiEventState.playing : MidiEventState.stopped, pass: pass, pattern: pattern);

  void play() {
    if (!c.read(recordingProvider).record) rec().toggleRecord();
    project().togglePlay();
    fake.recordStateValue = 2;
    rec().tick();
  }

  Future<void> stop(List<MidiEvent> events, {List<RecordTake> takes = const []}) async {
    fake.midiQueue.addAll(events);
    fake.takes = takes;
    fake.recordStateValue = 3;
    project().togglePlay();
    await rec().lastCollect;
    await c.read(historyProvider.notifier).settled();
  }

  List<(int, int, int)> got([int pattern = 1, int? channel]) => [
        for (final n in pats().model.byId(pattern)!.dataFor(channel ?? ch).notes) (n.start, n.length, n.pitch),
      ];
  Future<void> undo() async {
    c.read(historyProvider.notifier).undo();
    await c.read(historyProvider.notifier).settled();
  }

  Future<void> redo() async {
    c.read(historyProvider.notifier).redo();
    await c.read(historyProvider.notifier).settled();
  }

  test('what was played goes to the pattern as one undo step', () async {
    expect(fake.recordNotes, isTrue);
    play();
    await stop([mark(0, 0), ...note(60, 10.4, 34.2, vel: .3), ...note(64, 48, 49), mark(100, 100, on: false)]);
    expect(got(), [(10, 24, 60), (48, 1, 64)]);
    expect(pats().model.byId(1)!.dataFor(ch).notes.first.velocity, closeTo(.3, 1e-9));
    expect(c.read(historyProvider.notifier).lastLabel, 'Gravar');
    await undo();
    expect(got(), isEmpty);
    await redo();
    expect(got(), hasLength(2));
  });

  test('nothing played: no undo step; Record off: nothing recorded', () async {
    play();
    final depth = c.read(historyProvider.notifier).depth;
    await stop([mark(0, 0), mark(100, 100, on: false)]);
    expect(c.read(historyProvider.notifier).depth, depth);
    rec().toggleRecord();
    fake.recordStateValue = 0;
    project().togglePlay();
    fake.midiQueue.addAll(note(60, 1, 2));
    project().togglePlay();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(got(), isEmpty);
  });

  test('a note held across the loop keeps its length; passes add up', () async {
    play();
    final a = note(60, 370, 0), b = note(62, 20, 40, pass: 2, at: 384);
    final off = MidiEvent(type: MidiEventType.noteOff, data: 60, channel: ch, tick: 10, clock: 394 * kFpt,
        state: MidiEventState.playing, pass: 2, pattern: 1, note: a.first.note);
    await stop([mark(0, 0), a.first, mark(384, 0, pass: 2), off, ...b, mark(500, 116, pass: 2, on: false)]);
    expect(got(), [(20, 20, 62), (370, 24, 60)]);
  });

  test('loop recording off: the recording ends at the first wrap', () async {
    notes().setLoop(false);
    play();
    fake.midiQueue.addAll([mark(0, 0), ...note(60, 10, 20), mark(384, 0, pass: 2), ...note(62, 30, 40, pass: 2, at: 384)]);
    poll();
    expect(c.read(recordingProvider).record, isFalse);
    fake.recordStateValue = 3;
    rec().tick();
    await rec().lastCollect;
    expect(got(), [(10, 10, 60)]);
    expect(c.read(projectProvider).isPlaying, isTrue);
  });

  test('played just before the start, or held across it: at the start; earlier: not at all', () async {
    const lead = MidiEventState.beforeStart;
    play();
    await stop([
      ...note(50, -200, -100, at: 300, state: lead),
      ...note(55, -10, -4, at: 300, state: lead),
      ...note(57, -90, 12, at: 300, state: lead, offState: MidiEventState.playing),
      mark(300, 0),
      mark(400, 100, on: false),
    ]);
    expect([for (final n in got()) (n.$1, n.$3)], [(0, 57), (0, 55)]);
    expect(got().first.$2, 12);
    expect(got().last.$2, greaterThan(0));
  });

  test('quantise moves the start, also over the end of the pattern', () async {
    notes().setQuantize(24);
    play();
    await stop([mark(0, 0), ...note(60, 13, 30), ...note(62, 35, 41), ...note(64, 380, 383), mark(384, 384, on: false)]);
    expect(got(), [(0, 3, 64), (24, 6, 62), (24, 17, 60)]);
  });

  test('merge keeps what was there and replaces the same key at the same time', () async {
    final rack = c.read(channelRackProvider.notifier);
    rack.commitNotes(ch, const [], [
      NoteModel(id: newNoteId(), start: 10, length: 50, pitch: 60),
      NoteModel(id: newNoteId(), start: 10, length: 50, pitch: 61),
    ]);
    play();
    await stop([mark(0, 0), ...note(60, 10, 20), mark(100, 100, on: false)]);
    expect(got(), [(10, 50, 61), (10, 10, 60)]);
  });

  test('replace removes only what the recorded stretch covers, on the channel played', () async {
    final rack = c.read(channelRackProvider.notifier);
    final other = rack.addSynth();
    List<NoteModel> old() => [
          for (final s in [0, 50, 99, 100, 300]) NoteModel(id: newNoteId(), start: s, length: 10, pitch: 40),
        ];
    rack.commitNotes(ch, const [], old());
    rack.commitNotes(other, const [], old());
    notes().setReplace(true);
    play();
    await stop([mark(0, 50), ...note(60, 60, 70, at: -50), mark(50, 100, on: false)]);
    expect([for (final n in got()) n.$1], [0, 60, 100, 300]);
    expect(got(1, other), hasLength(5));
    await undo();
    expect(got(), hasLength(5));
  });

  test('replace with nothing played removes nothing', () async {
    c.read(channelRackProvider.notifier).commitNotes(
        ch, const [], [NoteModel(id: newNoteId(), start: 0, length: 10, pitch: 40)]);
    notes().setReplace(true);
    play();
    await stop([mark(0, 0), mark(384, 384, on: false)]);
    expect(got(), hasLength(1));
  });

  test('an edit made while recording stays, below the take', () async {
    play();
    c.read(channelRackProvider.notifier).commitNotes(
        ch, const [], [NoteModel(id: newNoteId(), start: 0, length: 10, pitch: 40)]);
    await stop([mark(0, 0), ...note(60, 10, 20), mark(100, 100, on: false)]);
    expect(got(), [(0, 10, 40), (10, 10, 60)]);
    await undo();
    expect(got(), [(0, 10, 40)]);
  });

  test('SONG: into the pattern under the note, from where its clip starts', () async {
    project().toggleSongMode();
    final p2 = pats().create()!;
    pats().paintClip(0, 384 * kFpt); // bar 2 on
    play();
    await stop([mark(0, 384, pattern: 0), ...note(60, 394, 404, pattern: 0, at: -384), mark(100, 484, on: false, pattern: 0)]);
    expect(got(p2), [(10, 10, 60)]);
    expect(got(), isEmpty);
    expect(pats().model.patterns, hasLength(2));
  });

  test('SONG with no pattern there: a new one, on the bar, in one undo step', () async {
    project().toggleSongMode();
    play();
    await stop([mark(0, 0, pattern: 0), ...note(60, 400, 410, pattern: 0), ...note(62, 1000, 1010, pattern: 0),
        mark(1100, 1100, on: false, pattern: 0)]);
    final p = pats().model.patterns.last;
    expect(pats().model.patterns, hasLength(2));
    expect(p.length, 32); // bars 2 and 3
    expect(got(p.id), [(16, 10, 60), (616, 10, 62)]);
    final clip = project().patternClips(p.id).single;
    expect(clip.ticks, (start: 384, length: 768, offset: 0));
    await undo();
    expect(pats().model.patterns, hasLength(1));
    expect(project().patternClips(p.id), isEmpty);
    await redo();
    expect(got(p.id), hasLength(2));
    expect(project().patternClips(p.id), hasLength(1));
  });

  test('notes and audio of one recording are one undo step', () async {
    play();
    await stop([mark(0, 0), ...note(60, 10, 20), mark(100, 100, on: false)],
        takes: [(insert: 1, path: 'C:/r/take.wav', startFrame: 0, offsetFrames: 0, channels: 1)]);
    int clips() => [for (final t in c.read(projectProvider).tracks) ...t.clips].length;
    expect(clips(), 1);
    expect(got(), hasLength(1));
    await undo();
    expect((clips(), got().length), (0, 0));
  });

  test('what an abandoned recording heard never lands', () async {
    play();
    fake.midiQueue.addAll([mark(0, 0), ...note(60, 10, 20)]);
    poll();
    rec().abandonPass();
    fake.midiQueue.addAll([...note(61, 30, 40)]);
    poll();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(got(), isEmpty);
  });

  test('a channel deleted while recording: its notes go with it', () async {
    final rack = c.read(channelRackProvider.notifier);
    final b = rack.addSynth();
    play();
    fake.midiQueue.addAll([mark(0, 0), ...note(60, 10, 20), ...note(61, 10, 20, channel: b)]);
    poll();
    rack.remove(ch);
    await stop([mark(100, 100, on: false)]);
    expect(got(1, b), [(10, 10, 61)]);
  });

  test('a pattern deleted while recording: the notes get a new one', () async {
    final p2 = pats().create()!;
    final e2 = pats().engineId(p2);
    play();
    fake.midiQueue.addAll([mark(0, 0, pattern: e2), ...note(60, 10, 20, pattern: e2)]);
    poll();
    pats().delete(p2);
    await stop([mark(100, 100, on: false)]);
    expect(pats().model.patterns, hasLength(2));
    expect(got(pats().model.patterns.last.id), [(10, 10, 60)]);
  });

  test('lost events close what is open', () async {
    play();
    await stop([mark(0, 0), note(60, 10, 20).first,
        const MidiEvent(type: MidiEventType.lost, clock: 40 * kFpt), ...note(61, 50, 60), mark(100, 100, on: false)]);
    expect(got(), [(10, 30, 60), (50, 10, 61)]);
  });

  test('wait for the first note: Play waits, and it lands at the start', () async {
    notes().setWait(true);
    rec().toggleRecord();
    project().togglePlay();
    expect(c.read(projectProvider).isPlaying, isFalse);
    expect(c.read(noteRecordingProvider).waiting, isTrue);
    expect(c.read(hintProvider), contains('Toque'));
    final n = note(60, 0, 24, at: 1000);
    const stopped = MidiEventState.stopped;
    fake.midiQueue.add(MidiEvent(type: MidiEventType.noteOn, tick: 0, clock: 1000 * kFpt, data: 60, value: .5,
        channel: ch, state: stopped, note: n.first.note));
    poll();
    expect(c.read(projectProvider).isPlaying, isTrue);
    expect(c.read(noteRecordingProvider).waiting, isFalse);
    fake.recordStateValue = 2;
    rec().tick();
    await stop([mark(1001, 0), n.last, mark(1100, 99, on: false)]);
    expect(got(), [(0, 24, 60)]);
  });

  test('Play again while waiting gives up', () {
    notes().setWait(true);
    rec().toggleRecord();
    project().togglePlay();
    project().togglePlay();
    expect(c.read(noteRecordingProvider).waiting, isFalse);
    expect(c.read(projectProvider).isPlaying, isFalse);
  });

  test('the options are kept and reach the engine', () {
    notes()
      ..setKinds(notes: false, automation: false, audio: false)
      ..setReplace(true)
      ..setQuantize(32);
    expect((fake.recordNotes, fake.recordAudio), (false, false));
    notes().setKinds(audio: true);
    expect(fake.recordAudio, isTrue);
    final s = c.read(appSettingsProvider);
    expect((s.get('record', 'replace', false), s.get('record', 'quantize', 0)), (true, 32));
  });

  test('played without recording: can be recovered, quickly played ones keep their times', () async {
    fake.midiQueue.addAll([...note(60, 1000, 1010, state: MidiEventState.stopped, pattern: 0),
      ...note(62, 1024, 1048, state: MidiEventState.stopped, pattern: 0)]);
    poll();
    expect(notes().canRecover, isTrue);
    expect(notes().recover(), isTrue);
    expect(got(), [(0, 10, 60), (24, 24, 62)]);
    await undo();
    expect(got(), isEmpty);

    // Played along with the pattern: where it was heard.
    fake.midiQueue.addAll(note(65, 1000 % 384, 1010 % 384, pass: 3, at: 400000));
    poll();
    notes().recover();
    expect(got(), [(1000 % 384, 10, 65)]);
  });
}

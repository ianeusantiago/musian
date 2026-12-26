import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/audio_editor.dart' show documentsRootProvider;
import 'package:musian/state/automation.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/controller_links.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/note_recording.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/ui/controls/knob.dart';

import 'fake_engine.dart';

/// 48 kHz, 120 BPM: 250 frames per tick.
const kFpt = 250;

/// Whole passes: what one recording leaves in the history and in the project.
void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late int ch;

  Recording rec() => c.read(recordingProvider.notifier);
  NoteRecording notes() => c.read(noteRecordingProvider.notifier);
  Patterns pats() => c.read(patternsProvider.notifier);
  ProjectState project() => c.read(projectProvider.notifier);
  Mixer mixer() => c.read(mixerProvider.notifier);
  History history() => c.read(historyProvider.notifier);
  ControllerLinks links() => c.read(controllerLinksProvider.notifier);
  void poll() => c.read(midiInputsProvider.notifier).poll();
  InsertModel ins(int i) => c.read(mixerProvider)[i];

  setUp(() {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);
    c.listen(recordingProvider, (_, _) {});
    ch = c.read(channelRackProvider.notifier).addSynth();
    c.read(selectedChannelProvider.notifier).select(ch);
  });
  tearDown(() => c.dispose());

  var nextNote = 0;
  List<MidiEvent> note(int pitch, double on, double off,
      {int pass = 1, int pattern = 1, double at = 0, MidiEventState state = MidiEventState.playing}) {
    final id = ++nextNote;
    MidiEvent e(MidiEventType t, double tick) => MidiEvent(
        type: t, tick: tick, frame: (tick * kFpt).round(), clock: ((at + tick) * kFpt).round(), data: pitch,
        value: .5, channel: ch, state: state, pass: pass, pattern: pattern, note: id);
    return [e(MidiEventType.noteOn, on), e(MidiEventType.noteOff, off)];
  }

  MidiEvent mark(double clock, double tick, {bool on = true, int pass = 1, int pattern = 1}) => MidiEvent(
      type: MidiEventType.transport, tick: tick, frame: (tick * kFpt).round(), clock: (clock * kFpt).round(),
      state: on ? MidiEventState.playing : MidiEventState.stopped, pass: pass, pattern: pattern);

  void cc(int n, double v, {double tick = 0, double? clock, bool playing = true}) => fake.midiQueue.add(MidiEvent(
      type: MidiEventType.controller, device: 1, data: n, value: v, tick: tick, frame: (tick * kFpt).round(),
      clock: ((clock ?? tick) * kFpt).round(), state: playing ? MidiEventState.playing : MidiEventState.stopped));

  void play({bool song = false, double start = 0}) {
    if (song != c.read(projectProvider).songMode) project().toggleSongMode();
    if (!c.read(recordingProvider).record) rec().toggleRecord();
    fake.recordStateValue = 0;
    project().togglePlay();
    fake.recordStateValue = 2;
    rec().tick();
    fake.midiQueue.add(mark(start, start, pattern: song ? 0 : 1));
    poll();
  }

  Future<void> stop({List<MidiEvent> events = const [], List<RecordTake> takes = const []}) async {
    fake.midiQueue.addAll(events);
    fake.takes = takes;
    fake.recordStateValue = 3;
    project().togglePlay();
    await rec().lastCollect;
    await history().settled();
  }

  void link(AutoTarget t, int n) {
    links().learn(t, 'x');
    cc(n, 0, playing: false);
    poll();
  }

  List<(int, int, int)> got([int pattern = 1]) => [
        for (final n in pats().model.byId(pattern)!.dataFor(ch).notes) (n.start, n.length, n.pitch),
      ];
  void old(List<int> starts, {int pattern = 1}) => c.read(channelRackProvider.notifier).commitNotes(ch, const [], [
        for (final s in starts) NoteModel(id: newNoteId(), start: s, length: 10, pitch: 40),
      ]);

  const vol1 = AutoTarget(kAutoInsertVolume, 1), pan1 = AutoTarget(kAutoInsertPan, 1);

  group('one pass, one step', () {
    test('turns, a drag, a knob without automation, notes and audio together', () async {
      mixer().applyVolume(1, .25);
      links().setPickup(false);
      link(vol1, 10);
      final depth = history().depth;
      play(song: true);
      cc(10, .4, tick: 10);
      poll();
      links().endGesture();
      cc(10, .6, tick: 60);
      poll();
      links().endGesture();
      final d = mixer().beginDrag(mixer().panParam(1));
      d.set(.5);
      d.end();
      mixer().nudge(mixer().sepParam(2), .3);
      project().turnMasterVolume(.4);
      project().turnSwing(.7);
      expect(history().depth, depth); // nothing yet
      await stop(events: [...note(60, 10, 20, pattern: 0), mark(100, 100, on: false, pattern: 0)],
          takes: [(insert: 1, path: 'C:/r/take.wav', startFrame: 0, offsetFrames: 0, channels: 1)]);
      expect(history().depth, depth + 1);
      expect(history().lastLabel, 'Gravar');
      List<Object> values() => [
            ins(1).volume, ins(1).pan, ins(2).stereoSep, c.read(projectProvider).masterVolume,
            c.read(projectProvider).swing, c.read(automationsProvider).length, pats().model.patterns.length,
            [for (final t in c.read(projectProvider).tracks) ...t.clips].length,
          ];
      // Volume was recorded as automation: the control itself is as before.
      expect(values(), [.25, .5, .3, .4, .7, 1, 2, 3]);
      await history().undo();
      await history().settled();
      expect(values(), [.25, 0, 0, .8, 0, 0, 1, 0]);
      await history().redo();
      await history().settled();
      expect(values(), [.25, .5, .3, .4, .7, 1, 2, 3]);
    });

    test('an edit made by hand in the middle keeps its step and its order', () async {
      final depth = history().depth;
      play();
      mixer().nudge(mixer().panParam(1), .5);
      mixer().rename(3, 'Baixo');
      mixer().nudge(mixer().panParam(1), .8);
      await stop(events: [mark(100, 100, on: false)]);
      expect(history().depth, depth + 2);
      await history().undo();
      expect((ins(1).pan, ins(3).name), (0, 'Baixo'));
      await history().undo();
      expect(ins(3).name, isNot('Baixo'));
      await history().redo();
      await history().redo();
      expect((ins(1).pan, ins(3).name), (.8, 'Baixo'));
    });

    test('an edit that sets a control moved before it: every value comes back', () async {
      mixer().applyPan(1, .2);
      play();
      mixer().nudge(mixer().panParam(1), .5);
      mixer().setPan(1, .9);
      mixer().nudge(mixer().panParam(1), .7);
      await stop(events: [mark(100, 100, on: false)]);
      for (final want in [.9, .5, .2]) {
        await history().undo();
        expect(ins(1).pan, want);
      }
      for (final want in [.5, .9, .7]) {
        await history().redo();
        expect(ins(1).pan, want);
      }
    });

    test('undo while recording takes back the last turn and its points', () async {
      mixer().setVolume(2, .3);
      links().setPickup(false);
      link(pan1, 10);
      final depth = history().depth;
      play(song: true);
      cc(10, .6, tick: 10);
      poll();
      links().endGesture();
      cc(10, .9, tick: 50);
      poll();
      links().endGesture();
      await history().undo();
      expect(ins(1).pan, closeTo(.2, 1e-9));
      expect(ins(2).volume, .3);
      expect(history().depth, depth);
      await stop(events: [mark(100, 100, on: false, pattern: 0)]);
      final a = c.read(automationsProvider).single;
      expect(evalPoints(a.points, 80), closeTo(.6, .006));
      expect(ins(1).pan, 0);
    });

    test('a pass that is not placed leaves the moves as a normal step', () async {
      final depth = history().depth;
      play();
      fake.recordStateValue = 1;
      mixer().nudge(mixer().panParam(1), .5);
      final rev = c.read(historyProvider).revision;
      expect(rev, greaterThan(0));
      fake.recordStateValue = 0;
      project().togglePlay();
      await rec().lastCollect;
      expect(history().depth, depth + 1);
      expect(history().lastLabel, isNot('Gravar'));
      await history().undo();
      expect(ins(1).pan, 0);
    });

    test('nothing moved for good: no step', () async {
      final depth = history().depth;
      play();
      mixer().nudge(mixer().panParam(1), .5);
      mixer().nudge(mixer().panParam(1), 0.0);
      await stop(events: [mark(100, 100, on: false)]);
      expect(history().depth, depth);
    });

    test('a drag still held at Stop is in the step; New/Open forgets the moves', () async {
      final depth = history().depth;
      play();
      final d = mixer().beginDrag(mixer().panParam(1))..set(.5);
      await stop(events: [mark(100, 100, on: false)]);
      d.end();
      expect(history().depth, depth + 1);
      await history().undo();
      expect(ins(1).pan, 0);
      play();
      mixer().nudge(mixer().panParam(1), .5);
      rec().abandonPass();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(history().depth, depth);
      mixer().nudge(mixer().panParam(1), .1); // steps are steps again
      expect(history().depth, depth + 1);
    });

    test('channel deleted while recording and brought back', () async {
      final rack = c.read(channelRackProvider.notifier);
      final from = rack.byId(ch)!.pan;
      play();
      rack.nudgeKnob(ch, ChannelParam.pan, .6);
      rack.remove(ch);
      await stop(events: [mark(100, 100, on: false)]);
      await history().undo();
      await history().settled();
      expect(rack.byId(rack.resolve(ch))!.pan, .6);
      await history().undo();
      expect(rack.byId(rack.resolve(ch))!.pan, from);
    });
  });

  group('between Stop and the placing of the take', () {
    /// Records insert 1 from .25 to .75, then Stop with the writer at work.
    Future<int> recorded() async {
      mixer().applyVolume(1, .25);
      links().setPickup(false);
      link(vol1, 10);
      final depth = history().depth;
      play(song: true);
      cc(10, .3, tick: 10);
      cc(10, .6, tick: 60);
      poll();
      links().endGesture();
      mixer().nudge(mixer().panParam(2), .5);
      fake.midiQueue.addAll([...note(60, 10, 20, pattern: 0), mark(100, 100, on: false, pattern: 0)]);
      project().togglePlay(); // the engine still says: recording
      expect(history().capture, isNull);
      return depth;
    }

    Future<void> placed() async {
      fake.recordStateValue = 3;
      await rec().lastCollect;
      await history().settled();
    }

    test('a fader moved by hand wins, and has its own step', () async {
      final depth = await recorded();
      mixer().beginDrag(mixer().volumeParam(1))
        ..set(.9)
        ..set(1.1)
        ..end();
      mixer().rename(3, 'Baixo');
      await placed();
      expect((ins(1).volume, ins(2).pan), (1.1, .5));
      expect(history().lastLabel, 'Gravar');
      expect(c.read(automationsProvider), hasLength(1));
      final all = history().depth;
      while (history().depth > depth) {
        await history().undo();
      }
      expect((ins(1).volume, ins(2).pan, c.read(automationsProvider).length), (.25, 0, 0));
      while (history().depth < all) {
        await history().redo();
      }
      expect((ins(1).volume, ins(2).pan, c.read(automationsProvider).length), (1.1, .5, 1));
    });

    test('a fader still held then stays in the hand', () async {
      final depth = await recorded();
      final d = mixer().beginDrag(mixer().volumeParam(1))..set(.9);
      await placed();
      expect(ins(1).volume, .9);
      d
        ..set(1)
        ..end();
      expect(ins(1).volume, 1);
      final all = history().depth;
      while (history().depth > depth) {
        await history().undo();
      }
      expect((ins(1).volume, ins(2).pan), (.25, 0));
      while (history().depth < all) {
        await history().redo();
      }
      expect((ins(1).volume, ins(2).pan), (1, .5));
    });

    test('undo is a normal undo; an effect moved then takes its automation along', () async {
      mixer().setFx(1, 0, 1);
      link(const AutoTarget(kAutoFxParam, 1, 0, 0), 11);
      mixer().rename(3, 'Baixo');
      links().setPickup(false);
      play(song: true);
      cc(11, .3, tick: 10);
      cc(11, .6, tick: 60);
      poll();
      fake.midiQueue.add(mark(100, 100, on: false, pattern: 0));
      project().togglePlay();
      await history().undo();
      expect(ins(3).name, isNot('Baixo'));
      expect(ins(1).slots[0].params[0], .6);
      mixer().moveFx(1, 0, 2);
      await placed();
      expect(c.read(automationsProvider).single.target, const AutoTarget(kAutoFxParam, 1, 2, 0));
      expect(ins(1).slots[2].params[0], 0);
    });

    test('played again before the take is there: undoing all gives the start back', () async {
      final depth = await recorded();
      project().togglePlay();
      rec().tick();
      fake.midiQueue.add(mark(200, 0, pass: 2, pattern: 0));
      poll();
      cc(10, .8, tick: 20, clock: 220);
      poll();
      links().endGesture();
      mixer().nudge(mixer().panParam(2), .7);
      fake.midiQueue.add(mark(300, 100, pass: 2, on: false, pattern: 0));
      project().togglePlay();
      await placed();
      while (history().depth > depth) {
        await history().undo();
      }
      expect((ins(1).volume, ins(2).pan, c.read(automationsProvider).length), (.25, 0, 0));
    });
  });

  test('Stop and Play at once: each take has its step, the first one at once', () async {
    mixer().applyVolume(1, .25);
    links().setPickup(false);
    link(vol1, 10);
    final depth = history().depth;
    play(song: true);
    cc(10, .3, tick: 10);
    cc(10, .6, tick: 60);
    fake.midiQueue.addAll(note(60, 10, 20, pattern: 0));
    poll();
    fake.midiQueue.add(mark(100, 100, on: false, pattern: 0));
    project().togglePlay(); // the writer works: still 2
    final first = rec().lastCollect!;
    // The engine's Play waits for that writer and begins another pass.
    fake.recordStateValue = 0;
    project().togglePlay();
    fake.recordStateValue = 2;
    rec().tick();
    fake.midiQueue.add(mark(200, 0, pass: 2, pattern: 0));
    poll();
    cc(10, .8, tick: 30, clock: 230);
    poll();
    await first;
    expect(c.read(recordingProvider).recording, isTrue);
    expect((history().depth, history().lastLabel), (depth + 1, 'Gravar'));
    expect(pats().model.patterns.length, 2);
    expect(ins(1).volume, 1); // where the second pass has it
    await stop(events: [mark(300, 100, pass: 2, on: false, pattern: 0)]);
    expect((history().depth, ins(1).volume), (depth + 2, .25));
    await history().undo();
    await history().undo();
    expect((ins(1).volume, c.read(automationsProvider).length, pats().model.patterns.length), (.25, 0, 1));
  });

  test('a controller takes the fader the mouse holds: undo goes back to before both', () async {
    mixer().applyVolume(1, .25);
    links().setPickup(false);
    link(vol1, 10);
    final d = mixer().beginDrag(mixer().volumeParam(1))..set(.7);
    cc(10, .8, playing: false);
    poll();
    d.set(.1); // the controller has it
    expect(ins(1).volume, 1);
    links().endGesture();
    d.end();
    await history().undo();
    await history().undo();
    expect(ins(1).volume, .25);
  });

  test('the mouse takes the fader a controller turns: undo and redo of each', () async {
    mixer().applyVolume(1, .25);
    links().setPickup(false);
    link(vol1, 10);
    cc(10, .8, playing: false);
    poll();
    mixer().beginDrag(mixer().volumeParam(1))
      ..set(.3)
      ..end();
    await history().undo();
    expect(ins(1).volume, 1);
    await history().undo();
    expect(ins(1).volume, .25);
    await history().redo();
    expect(ins(1).volume, 1);
  });

  test('notes played before Notas was switched off stay in the take', () async {
    play();
    fake.midiQueue.addAll(note(60, 10, 20));
    poll();
    notes().setKinds(notes: false);
    fake.midiQueue.addAll(note(61, 30, 40));
    await stop(events: [mark(100, 100, on: false)]);
    expect(got(), [(10, 10, 60)]);
    expect(notes().canRecover, isTrue);
  });

  test('played just before Record was switched off, and read after: in the take', () async {
    play();
    fake.midiQueue.addAll(note(60, 10, 20));
    fake.pos = 30 * kFpt;
    rec().toggleRecord();
    poll();
    fake.recordStateValue = 3;
    rec().tick();
    await rec().lastCollect;
    expect(got(), [(10, 10, 60)]);
  });

  test('random passes: undoing all gives the start back, redoing all the end', () async {
    String look() {
      final p = c.read(projectProvider);
      String n(double v) => v.toStringAsFixed(6);
      return [
        n(p.masterVolume), n(p.swing),
        for (final m in c.read(mixerProvider).take(4))
          [n(m.volume), n(m.pan), n(m.stereoSep), m.name, for (final s in m.slots.take(4)) '${s.type}:${n(s.mix)}:${s.params.map(n)}'],
        for (final x in c.read(channelRackProvider)) [n(x.volume), n(x.pan), n(x.synthParams[2])],
        for (final a in c.read(automationsProvider)) [a.target.kind, a.target.b, a.target.c, a.points.length],
        for (final q in pats().model.patterns) [q.name, for (final d in q.channels.values) if (d.notes.isNotEmpty) d.notes.length],
      ].join('\n');
    }

    final rack = c.read(channelRackProvider.notifier);
    links().setPickup(false);
    link(vol1, 10);
    mixer().setFx(1, 0, 1);
    link(const AutoTarget(kAutoFxParam, 1, 0, 0), 11);
    link(AutoTarget(kAutoChannelVolume, ch), 12);
    var at = 10.0;
    /// One thing the user does; [last]: a fader stays in the hand.
    Future<void> act(math.Random r, int first, {required bool recorded, bool last = false}) async {
      at += 1 + r.nextInt(20);
      final i = 1 + r.nextInt(3), k = r.nextInt(3), v = r.nextInt(100) / 100;
      final chs = c.read(channelRackProvider);
      switch (r.nextInt(15)) {
        case 0 || 1 || 2:
          cc(10 + r.nextInt(3), v, tick: at, playing: recorded);
          poll();
          if (r.nextBool()) links().endGesture();
        case 3:
          mixer().nudge(mixer().panParam(i), v);
        case 4:
          final d = mixer().beginDrag(mixer().volumeParam(i))..set(v);
          if (!last) d.end(); // the last one is still held at Stop
        case 5:
          project().turnMasterVolume(v);
        case 6 when !ins(1).slots[k].isEmpty:
          mixer().nudgeFxParam(1, k, r.nextBool() ? -1 : 0, v);
        case 7:
          mixer().moveFx(1, k, r.nextInt(3));
        case 8:
          mixer().setFx(1, k, r.nextInt(3));
        case 9:
          mixer().toggleMute(i);
        case 10 when chs.isNotEmpty:
          rack.remove(chs[r.nextInt(chs.length)].id);
        case 11 when chs.isNotEmpty:
          rack.nudgeKnob(chs.first.id, r.nextBool() ? ChannelParam.volume : const ChannelParam.synth(2), v);
        case 12:
          mixer().endDrags(); // only tests call setVolume: no widget guards it
          if (ins(i).volume != v) mixer().setVolume(i, v);
        case 13 when history().depth > first || c.read(historyProvider).canUndo && recorded:
          if (history().depth > first) await history().undo();
        case 14:
          await history().redo();
        default:
      }
      await history().settled();
    }

    Future<void> placed() async {
      fake.recordStateValue = 3;
      await rec().lastCollect;
      await history().settled();
    }

    for (var seed = 0; seed < 120; seed++) {
      final r = math.Random(seed);
      history().reset(); // it keeps 200 steps
      if (c.read(channelRackProvider).isEmpty) ch = rack.addSynth();
      final first = history().depth, start = look();
      for (var pass = 0; pass < 3; pass++) {
        final song = r.nextBool();
        final recorded = r.nextInt(4) > 0;
        at = 10;
        recorded ? play(song: song) : await placed();
        for (var step = 0; step < 14; step++) {
          await act(r, first, recorded: recorded, last: step == 13);
        }
        if (!recorded) continue;
        final p = song ? 0 : 1;
        final events = [...note(60, at, at + 5, pattern: p), mark(at + 50, at + 50, on: false, pattern: p)];
        if (seed.isEven) {
          await stop(events: events);
          continue;
        }
        // The writer is slow: the user goes on, and may even record again.
        fake.midiQueue.addAll(events);
        project().togglePlay();
        for (var step = 0; step < 4; step++) {
          await act(r, first, recorded: false, last: step == 3);
        }
        if (r.nextBool()) await placed();
      }
      await placed();
      links().endGesture();
      mixer().endDrags();
      expect(history().capture, isNull);
      // Outside a recording the master volume has no steps: not compared then.
      String cut(String s) => s.split('\n').skip(1).join('\n');
      final end = look(), depth = history().depth;
      expect(depth, greaterThanOrEqualTo(first), reason: 'seed $seed');
      while (history().depth > first) {
        await history().undo();
        await history().settled();
      }
      expect(cut(look()), cut(start), reason: 'seed $seed: undo');
      while (history().depth < depth) {
        await history().redo();
        await history().settled();
      }
      expect(cut(look()), cut(end), reason: 'seed $seed: redo');
    }
  });

  test('an insert moved in the middle of a turn: every volume comes back', () async {
    mixer()
      ..applyVolume(1, .25)
      ..applyVolume(2, 1.1);
    links().setPickup(false);
    link(vol1, 10);
    cc(10, .4, playing: false);
    poll();
    mixer().moveInsert(1, 1);
    expect((ins(1).volume, ins(2).volume), (1.1, .5));
    links().endGesture();
    await history().undo();
    await history().undo();
    expect((ins(1).volume, ins(2).volume), (.25, 1.1));
  });

  test('an effect moved in the middle of a turn', () async {
    mixer().setFx(1, 0, 1);
    final from = ins(1).slots[0].params[0];
    links().setPickup(false);
    link(const AutoTarget(kAutoFxParam, 1, 0, 0), 10);
    cc(10, .123, playing: false);
    poll();
    mixer().nudgeSlot(1, 0, 1);
    mixer().nudgeSlot(1, 0, 1, join: true);
    links().endGesture();
    await history().undo();
    await history().undo();
    expect(ins(1).slots[0].params[0], from);
  });

  test('replace with loop off: nothing after the wrap is touched', () async {
    old([0, 20, 210, 300]);
    notes()
      ..setLoop(false)
      ..setReplace(true);
    play(start: 200);
    fake.midiQueue.addAll([
      ...note(60, 250, 260),
      mark(384, 0, pass: 2),
      ...note(61, 5, 15, pass: 2, at: 384),
      ...note(62, 60, 70, pass: 2, at: 384),
    ]);
    poll();
    fake.recordStateValue = 3;
    rec().tick();
    await rec().lastCollect;
    expect([for (final n in got()) n.$1], [0, 20, 250]);
    expect(notes().canRecover, isTrue); // what came after the wrap
  });

  test('replace when Record is turned off while playing: up to there', () async {
    old([0, 50, 200]);
    notes().setReplace(true);
    play();
    fake.midiQueue.addAll(note(60, 10, 20));
    poll();
    fake.pos = 100 * kFpt;
    rec().toggleRecord();
    fake.midiQueue.addAll(note(61, 250, 260));
    poll();
    fake.recordStateValue = 3;
    rec().tick();
    await rec().lastCollect;
    expect([for (final n in got()) n.$1], [10, 200]);
  });

  test('replace after a tempo change covers what played', () async {
    old([90, 200]);
    notes().setReplace(true);
    play();
    fake.midiQueue.addAll(note(60, 10, 20));
    poll();
    fake.pos = 100 * kFpt;
    project().setBpm(240);
    // Ten ticks more, now 125 frames each.
    await stop(events: [
      MidiEvent(type: MidiEventType.transport, clock: 100 * kFpt + 1250, pattern: 1),
    ]);
    expect([for (final n in got()) n.$1], [10, 200]);
  });

  test('stopped in the count-in: the take is over and the next notes are kept', () async {
    rec().toggleRecord();
    project().togglePlay();
    fake.recordStateValue = 1;
    rec().tick();
    fake.recordStateValue = 0;
    project().togglePlay();
    await rec().lastCollect;
    rec().toggleRecord();
    project().togglePlay();
    fake.midiQueue.addAll(note(60, 10, 20));
    poll();
    expect(notes().canRecover, isTrue);
  });

  group('recover', () {
    test('at the tempo it was played at', () async {
      fake.midiQueue.addAll([
        for (final t in [0.0, 96.0, 192.0]) ...note(60, t, t + 10, state: MidiEventState.stopped, pattern: 0),
      ]);
      poll();
      project().setBpm(180);
      notes().recover();
      expect([for (final n in got()) n.$1], [0, 96, 192]);
      expect(got().first.$2, 10);
    });

    test('a stray note before does not move the phrase; it can be recovered too', () async {
      fake.midiQueue.addAll(note(50, 0, 5, state: MidiEventState.stopped, pattern: 0));
      fake.midiQueue.addAll([...note(60, 0, 10, at: 1033), ...note(62, 96, 106, at: 1033)]);
      poll();
      expect(notes().phrases, hasLength(2));
      expect(notes().recover(), isTrue);
      expect(got(), [(0, 10, 60), (96, 10, 62)]);
      expect(notes().phrases, hasLength(1));
      expect(notes().recover(), isTrue);
      expect(got().map((n) => n.$3), contains(50));
      expect(notes().canRecover, isFalse);
    });

    test('a song phrase keeps its place in the bar', () async {
      fake.midiQueue.addAll([...note(60, 400, 410, pattern: 0), ...note(62, 500, 510, pattern: 0)]);
      poll();
      notes().recover();
      expect(got(), [(16, 10, 60), (116, 10, 62)]);
    });

    test('longer than a pattern can be: the rest goes to a new one', () async {
      fake.midiQueue.addAll([
        for (var i = 0; i < 40; i++) ...note(60, i * 384.0, i * 384.0 + 380, state: MidiEventState.stopped, pattern: 0),
      ]);
      poll();
      notes().recover();
      expect(pats().model.patterns, hasLength(2));
      expect(got(), hasLength(32));
      expect(got(pats().model.patterns.last.id), hasLength(8));
      expect(got(pats().model.patterns.last.id).first.$1, 0);
      expect(c.read(hintProvider), contains(pats().model.patterns.last.name));
      await history().undo();
      expect(pats().model.patterns, hasLength(1));
      expect(got(), isEmpty);
    });
  });

  test('an effect moved while its knob is recorded: the automation goes along', () async {
    mixer().setFx(1, 0, 1);
    mixer().setFx(1, 3, 2);
    links().setPickup(false);
    link(const AutoTarget(kAutoFxParam, 1, 0, 0), 10);
    link(const AutoTarget(kAutoFxParam, 1, 3, 0), 11);
    play(song: true);
    cc(10, .2, tick: 10);
    cc(11, .2, tick: 10);
    poll();
    links().endGesture();
    mixer().moveFx(1, 0, 2);
    mixer().setFx(1, 3, 1); // another effect: its recording ends
    cc(10, .9, tick: 50);
    poll();
    await stop(events: [mark(100, 100, on: false, pattern: 0)]);
    final a = c.read(automationsProvider).single;
    expect(a.target, const AutoTarget(kAutoFxParam, 1, 2, 0));
    expect(evalPoints(a.points, 30), closeTo(.2, .006));
  });

  test('automation from the middle of the song: before it all sounds as before', () async {
    mixer().applyVolume(1, .25);
    links().setPickup(false);
    link(vol1, 10);
    play(song: true, start: 1536);
    cc(10, .4, tick: 1600);
    cc(10, .7, tick: 1700);
    poll();
    await stop(events: [mark(1800, 1800, on: false, pattern: 0)]);
    expect(ins(1).volume, .25);
    // It begins at the first move: before it the engine plays the fader.
    final a = c.read(automationsProvider).single;
    final clip = project().automationClips(a.id).single.ticks!;
    expect((clip.start, clip.length), (1600, 100));
    expect(evalPoints(a.points, 0), closeTo(.4, .006));
    expect(evalPoints(a.points, 100), closeTo(.7, .006));
  });

  test('SONG: a take goes past the last clip', () async {
    project().toggleSongMode();
    pats().paintClip(0, 0);
    project().toggleSongMode();
    play(song: true);
    fake.pos = 384 * kFpt + 10;
    rec().tick();
    expect(c.read(projectProvider).isPlaying, isTrue);
    await stop();
  });

  group('SONG notes', () {
    Future<void> take(List<(double, double)> ns) async {
      play(song: true);
      await stop(events: [
        for (final (i, n) in ns.indexed) ...note(60 + i % 2, n.$1, n.$2, pattern: 0),
        mark(5000, 5000, on: false, pattern: 0),
      ]);
    }

    int clip(int pattern, PatternTicks t) => project()
        .addPatternClip(project().ensureTrack(0), pattern, pats().engineId(pattern), t);
    PatternModel last() => pats().model.patterns.last;

    test('inside one pass of a clip of the selected pattern: into it', () async {
      clip(1, (start: 384, length: 1536, offset: 0));
      await take([(800, 810), (900, 910)]);
      expect(got(), [(32, 10, 60), (132, 10, 61)]);
      expect(pats().model.patterns, hasLength(1));
    });

    test('over several passes: a new pattern, nothing folded', () async {
      clip(1, (start: 384, length: 1536, offset: 0));
      old([5]);
      notes().setReplace(true);
      await take([(400, 410), (1170, 1180)]);
      expect(got(), [(5, 10, 40)]);
      expect((last().name, last().length), ('Gravação 1', 48));
      expect(got(last().id), [(16, 10, 60), (786, 10, 61)]);
      expect(project().patternClips(last().id).single.ticks, (start: 384, length: 1152, offset: 0));
      pats().select(1);
      await take([(400, 410), (1170, 1180)]);
      expect(last().name, 'Gravação 2');
    });

    test('muted clip, or a clip of another pattern: a new pattern', () async {
      final id = clip(1, (start: 0, length: 384, offset: 0));
      project().setClipMute(id, true);
      await take([(10, 20)]);
      expect(got(), isEmpty);
      expect(last().name, 'Gravação 1');
      final p2 = pats().create()!;
      project().toggleSongMode();
      await take([(10, 20)]);
      expect(got(p2), isEmpty);
      expect(last().name, 'Gravação 2');
    });
  });

  test('a pattern shortened while recording: the notes get a pattern of their own', () async {
    play();
    fake.midiQueue.addAll([...note(60, 10, 20), ...note(61, 300, 310)]);
    poll();
    project().setPatternLength(8);
    await stop(events: [mark(384, 384, on: false)]);
    expect(got(), isEmpty);
    expect(got(pats().model.patterns.last.id), hasLength(2));
  });

  test('Stop gives up waiting for the first note', () {
    notes().setWait(true);
    rec().toggleRecord();
    project().togglePlay();
    expect(c.read(noteRecordingProvider).waiting, isTrue);
    project().stopToStart();
    expect(c.read(noteRecordingProvider).waiting, isFalse);
  });

  test('lost events: said, and the take is kept without its start', () async {
    play();
    await stop(events: [const MidiEvent(type: MidiEventType.lost), ...note(60, 10, 20), mark(100, 100, on: false)]);
    expect(got(), hasLength(1));
    expect(c.read(hintProvider), contains('perd'));
  });

  test('a trembling controller ends its turn', () async {
    links().setPickup(false);
    link(pan1, 10);
    final depth = history().depth;
    cc(10, .7, clock: 0, playing: false);
    poll();
    for (var i = 1; i < 200; i++) {
      cc(10, i.isEven ? .7 : .707, clock: i * 10, playing: false); // 10 ticks: 52 ms
      poll();
    }
    expect(history().depth, depth + 1);
    cc(10, .9, clock: 2100, playing: false);
    poll();
    expect(ins(1).pan, closeTo(.8, 1e-9));
  });

  test('links are called as their controls are now', () {
    links().learn(AutoTarget(kAutoChannelVolume, ch), 'Volume (Antigo)');
    cc(10, 0, playing: false);
    poll();
    c.read(channelRackProvider.notifier).rename(ch, 'Baixo');
    expect(links().nameOf(c.read(controllerLinksProvider).links.single), 'Volume (Baixo)');
    links().learn(vol1, 'Volume (Insert 1)');
    cc(11, 0, playing: false);
    poll();
    mixer().rename(1, 'Bateria');
    expect(links().nameOf(c.read(controllerLinksProvider).links.last), 'Volume (Bateria)');
  });

  testWidgets('waiting for a controller ends by itself, with Esc and with its control', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    bool learning() => c.read(controllerLinksProvider).learning != null;
    links().learn(pan1, 'Pan');
    await t.pump(const Duration(seconds: 14));
    expect(learning(), isTrue);
    await t.pump(const Duration(seconds: 2));
    expect(learning(), isFalse);
    links().learn(pan1, 'Pan');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(learning(), isFalse);
    links().learn(AutoTarget(kAutoChannelVolume, ch), 'Volume');
    c.read(channelRackProvider.notifier).remove(ch);
    expect(learning(), isFalse);

    // Drags of the toolbar are in the step too.
    final depth = history().depth;
    play(song: true);
    await t.pump();
    final knob = find.byWidgetPredicate((w) => w is Knob && w.color == KnobColor.yellow).first;
    await t.drag(knob, const Offset(0, 60));
    await t.pump();
    fake.midiQueue.add(mark(100, 100, on: false, pattern: 0));
    fake.recordStateValue = 3;
    project().togglePlay();
    await t.runAsync(() => rec().lastCollect!);
    expect(history().depth, depth + 1);
    expect(c.read(projectProvider).masterVolume, .8);
    expect(c.read(automationsProvider).single.points.last.v, lessThan(.8));

    // A change from elsewhere after a release is not the user's.
    await t.drag(knob, const Offset(0, 0));
    play(song: true);
    await t.pump();
    await t.tap(knob);
    await t.pump();
    await t.pump();
    project().setMasterVolume(.1);
    await t.pump();
    fake.midiQueue.add(mark(200, 100, on: false, pattern: 0));
    fake.recordStateValue = 3;
    project().togglePlay();
    await t.runAsync(() => rec().lastCollect!);
    expect(history().depth, depth + 1);
    await t.pump(const Duration(seconds: 1)); // a double click may still come
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
}

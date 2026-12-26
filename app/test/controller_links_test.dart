import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/audio_editor.dart' show documentsRootProvider;
import 'package:musian/state/automation.dart';
import 'package:musian/state/automation_recording.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/controller_links.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/note_recording.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/ui/controls/knob.dart';

import 'fake_engine.dart';

const kFpt = 250;

void main() {
  late FakeEngine fake;
  late ProviderContainer c;

  setUp(() {
    fake = FakeEngine()..midiDevices = [(id: 'knobs', name: 'Botões')];
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    c.listen(recordingProvider, (_, _) {});
  });
  tearDown(() => c.dispose());

  ControllerLinks links() => c.read(controllerLinksProvider.notifier);
  History history() => c.read(historyProvider.notifier);
  Mixer mixer() => c.read(mixerProvider.notifier);
  ChannelRack rack() => c.read(channelRackProvider.notifier);
  void cc(int n, double v, {int device = 1, int ch = 0, double tick = 0, MidiEventState state = MidiEventState.stopped}) =>
      fake.midiQueue.add(MidiEvent(type: MidiEventType.controller, device: device, midiChannel: ch, data: n, value: v,
          tick: tick, frame: (tick * kFpt).round(), clock: (tick * kFpt).round(), state: state));
  void poll() => c.read(midiInputsProvider.notifier).poll();
  Set<AutoTarget> linked() => {for (final l in c.read(controllerLinksProvider).links) l.target};
  void link(AutoTarget t, int n) {
    links().learn(t, 'x');
    cc(n, 0);
    poll();
  }

  const pan1 = AutoTarget(kAutoInsertPan, 1);
  const vol1 = AutoTarget(kAutoInsertVolume, 1);

  test('the next controller moved is linked; one undo step; unlink too', () async {
    links().learn(vol1, 'Volume (Insert 1)');
    expect(c.read(hintProvider), contains('Volume (Insert 1)'));
    final depth = history().depth;
    cc(20, .5);
    poll();
    final l = c.read(controllerLinksProvider).links.single;
    expect((l.cc, l.channel, l.target), (20, 0, vol1));
    expect(c.read(controllerLinksProvider).learning, isNull);
    expect(history().depth, depth + 1);
    await history().undo();
    expect(linked(), isEmpty);
    await history().redo();
    expect(linked(), {vol1});
    links().unlink(vol1);
    expect(linked(), isEmpty);
    await history().undo();
    expect(linked(), {vol1});
  });

  test('with no audio device the hint says it is needed', () {
    fake.deviceFails = true;
    c.read(projectProvider.notifier).retryAudio();
    links().learn(vol1, 'Volume');
    expect(c.read(hintProvider), contains('áudio'));
  });

  test('several in a row: each control touched waits for its controller', () {
    links().toggleSeveral();
    links().touched(vol1, 'Volume');
    cc(20, .5);
    poll();
    links().touched(pan1, 'Pan');
    cc(20, .6); // the first one still turning
    cc(21, .5);
    poll();
    expect(linked(), {vol1, pan1});
    expect(c.read(controllerLinksProvider).of(pan1)!.cc, 21);
    links().toggleSeveral();
    links().touched(const AutoTarget(kAutoInsertPan, 2), 'Pan');
    cc(22, .5);
    poll();
    expect(linked(), {vol1, pan1});
  });

  test('pickup: nothing moves until the controller passes the value; then it follows', () async {
    mixer().applyPan(1, 0); // 0.5
    link(pan1, 10);
    double pan() => c.read(mixerProvider)[1].pan;
    cc(10, .1);
    poll();
    expect(pan(), 0);
    cc(10, .3);
    poll();
    expect(pan(), 0);
    cc(10, .7); // passed .5
    poll();
    expect(pan(), closeTo(.4, 1e-9));
    cc(10, .9);
    poll();
    expect(pan(), closeTo(.8, 1e-9));
    links().endGesture();
    mixer().applyPan(1, -1); // moved by hand: caught again only on passing
    cc(10, .85);
    poll();
    expect(pan(), -1);
    links().setPickup(false);
    cc(10, .8);
    poll();
    expect(pan(), closeTo(.6, 1e-9));
  });

  testWidgets('a turn is one undo step however many messages it had', (t) async {
    links().setPickup(false);
    link(pan1, 10);
    final depth = history().depth;
    var sent = 0;
    c.listen(mixerProvider, (_, _) => sent++);
    for (var i = 0; i < 3000; i++) {
      cc(10, i / 3000);
    }
    poll();
    for (var i = 0; i < 1000; i++) {
      cc(10, 1 - i / 1000);
    }
    poll();
    await c.pump();
    expect(sent, lessThan(3)); // only the last value of each poll is set
    expect(history().depth, depth);
    await t.pump(const Duration(milliseconds: 600));
    expect(history().depth, depth + 1);
    await history().undo();
    expect(c.read(mixerProvider)[1].pan, 0);
    await history().redo();
    expect(c.read(mixerProvider)[1].pan, closeTo(-.998, 1e-3));
    c.dispose();
  });

  test('undo in the middle of a turn takes the turn back, and nothing else', () async {
    links().setPickup(false);
    mixer().setVolume(1, .3);
    link(pan1, 10);
    cc(10, .9);
    poll();
    await history().undo();
    expect(c.read(mixerProvider)[1].pan, 0);
    expect(c.read(mixerProvider)[1].volume, closeTo(.3, 1e-9));
    expect(linked(), {pan1});
  });

  test('every kind of target is read and set', () {
    final synth = rack().addSynth();
    mixer().setFx(1, 0, 1);
    mixer().toggleSend(1, 2);
    links().setPickup(false);
    for (final (i, t) in [
      AutoTarget(kAutoChannelVolume, synth),
      AutoTarget(kAutoChannelPan, synth),
      AutoTarget(kAutoSynthParam, synth, 3),
      AutoTarget(kAutoLevelVol, synth),
      vol1,
      pan1,
      const AutoTarget(kAutoFxParam, 1, 0, 0),
      const AutoTarget(kAutoSendLevel, 1, 2),
      const AutoTarget(kAutoMasterVolume),
    ].indexed) {
      link(t, 30 + i);
      cc(30 + i, .25);
      poll();
      expect(links().valueOf(t), closeTo(.25, .02), reason: '$t');
      links().endGesture();
    }
    expect(links().valueOf(const AutoTarget(kAutoFxParam, 5, 3, 0)), isNull);
  });

  test('a control that is not there gets no link', () {
    links().setPickup(false);
    final depth = history().depth;
    link(const AutoTarget(kAutoFxParam, 1, 0, 0), 10); // an empty slot
    expect(c.read(controllerLinksProvider).links, isEmpty);
    expect(history().depth, depth);
  });

  testWidgets('a second device does not move what the first is linked to', (t) async {
    fake.midiDevices = [(id: 'a', name: 'A'), (id: 'b', name: 'B')];
    c.read(midiInputsProvider.notifier).start();
    await t.pump(const Duration(milliseconds: 1600));
    links()
      ..setPickup(false)
      ..learn(pan1, 'Pan');
    cc(10, 0, device: 1);
    poll();
    cc(10, .9, device: 2);
    poll();
    expect(c.read(mixerProvider)[1].pan, 0);
    // The one it was made with is away: any other will do.
    fake.midiDevices = [(id: 'b', name: 'B')];
    await t.pump(const Duration(milliseconds: 1600));
    cc(10, .9, device: 2);
    poll();
    expect(c.read(mixerProvider)[1].pan, closeTo(.8, 1e-9));
    links().endGesture();
    c.dispose();
  });

  test('links are saved with the project, and old or damaged files load', () {
    final ch = rack().addSynth();
    link(AutoTarget(kAutoChannelVolume, ch), 10);
    final json = captureDocument(c).toJson();
    expect(json['controllerLinks'], hasLength(1));
    final back = ProjectDocument.fromJson(json);
    links().loadFrom(back, {ch: 77});
    expect(linked(), {const AutoTarget(kAutoChannelVolume, 77)});
    links().loadFrom(back, const {}); // its channel did not load
    expect(linked(), isEmpty);
    expect(captureDocument(c).toJson().containsKey('controllerLinks'), isFalse);
    final damaged = ProjectDocument.fromJson({...json, 'controllerLinks': [3, {'cc': 'x'}, {'cc': 500, 'kind': 1}]});
    expect(damaged.controllerLinks, isEmpty);
    expect(ProjectDocument.fromJson({...json, 'controllerLinks': 'x'}).controllerLinks, isEmpty);
  });

  test('random edits and undos: links stay on the targets of the automations', () async {
    var n = 0;
    for (var seed = 0; seed < 12; seed++) {
      final r = math.Random(seed);
      final autos = c.read(automationsProvider.notifier);
      Set<AutoTarget> targets() => {for (final x in autos.model) x.target};
      void both(AutoTarget t) {
        if (autos.isAutomated(t) || linked().contains(t)) return;
        if (autos.createClip(t, 'a', .5) != null) link(t, n = (n + 1) % 100);
      }

      for (var step = 0; step < 60; step++) {
        final chs = c.read(channelRackProvider);
        final i = 1 + r.nextInt(4), k = r.nextInt(3);
        switch (r.nextInt(12)) {
          case 0:
            rack().addSynth();
          case 1 when chs.isNotEmpty:
            both(AutoTarget(kAutoChannelVolume, chs[r.nextInt(chs.length)].id));
          case 2 when chs.isNotEmpty:
            rack().remove(chs[r.nextInt(chs.length)].id);
          case 3:
            mixer().setFx(i, k, 1 + r.nextInt(3));
          case 4 when !c.read(mixerProvider)[i].slots[k].isEmpty:
            both(AutoTarget(kAutoFxParam, i, k, 0));
          case 5:
            mixer().moveFx(i, k, r.nextInt(3));
          case 6 when !c.read(mixerProvider)[i].slots[k].isEmpty:
            mixer().removeFx(i, k);
          case 7:
            mixer().moveInsert(i, 1);
          case 8:
            both(AutoTarget(kAutoInsertPan, i));
          // Making the pair is two steps: both or none.
          case 9 || 10:
            await history().undo();
            if (linked().length < targets().length) await history().undo();
          case 11:
            await history().redo();
            if (linked().length < targets().length) await history().redo();
          default:
        }
        await history().settled();
        expect(linked(), targets(), reason: 'seed $seed step $step');
      }
    }
  });

  // ---- recording automation ----

  void play() {
    c.read(projectProvider.notifier).toggleSongMode();
    c.read(recordingProvider.notifier).toggleRecord();
    c.read(projectProvider.notifier).togglePlay();
    fake.recordStateValue = 2;
    c.read(recordingProvider.notifier).tick();
    fake.midiQueue.add(const MidiEvent(type: MidiEventType.transport, state: MidiEventState.playing, pass: 1));
    poll();
  }

  Future<void> stop() async {
    fake.recordStateValue = 3;
    c.read(projectProvider.notifier).togglePlay();
    await c.read(recordingProvider.notifier).lastCollect;
    await history().settled();
  }

  test('a linked controller moved while recording leaves an automation clip', () async {
    links().setPickup(false);
    link(pan1, 10);
    play();
    for (var i = 0; i <= 100; i++) {
      cc(10, i / 100, tick: 96.0 + i, state: MidiEventState.playing);
    }
    poll();
    await stop();
    final a = c.read(automationsProvider).single;
    expect(a.target, pan1);
    final clip = c.read(projectProvider.notifier).automationClips(a.id).single;
    expect((clip.ticks!.start, clip.ticks!.start + clip.ticks!.length), (0, 196));
    expect(a.points.length, lessThan(8)); // a straight line
    for (var i = 0; i <= 100; i += 7) {
      expect(evalPoints(a.points, 96.0 + i), closeTo(i / 100, .0051));
    }
    expect(evalPoints(a.points, 50), closeTo(.5, .0051)); // as before it was moved
    await history().undo();
    expect(c.read(automationsProvider), isEmpty);
  });

  test('automation off, or PAT mode: nothing is written', () async {
    c.read(noteRecordingProvider.notifier).setKinds(automation: false);
    play();
    c.read(automationRecorderProvider).moved(pan1, 'Pan', .5, .7, open: false);
    await stop();
    expect(c.read(automationsProvider), isEmpty);
    c.read(noteRecordingProvider.notifier).setKinds(automation: true);
    fake.recordStateValue = 0;
    c.read(recordingProvider.notifier).toggleRecord();
    play(); // toggles back to PAT
    expect(c.read(projectProvider).songMode, isFalse);
    c.read(automationRecorderProvider).moved(pan1, 'Pan', .5, .7, open: false);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(hintProvider), contains('SONG'));
    await stop();
    expect(c.read(automationsProvider), isEmpty);
  });

  test('over an automation that is there: only the stretch moved changes', () async {
    c.read(automationsProvider.notifier).createClip(pan1, 'Pan', .2);
    links().setPickup(false);
    link(pan1, 10);
    play();
    for (var i = 0; i <= 50; i++) {
      cc(10, .8, tick: 100.0 + i, state: MidiEventState.playing);
    }
    poll();
    await stop();
    final a = c.read(automationsProvider).single;
    expect(evalPoints(a.points, 90), closeTo(.2, .006));
    expect(evalPoints(a.points, 130), closeTo(.8, .006));
    expect(evalPoints(a.points, 160), closeTo(.2, .006));
    await history().undo();
    expect(evalPoints(c.read(automationsProvider).single.points, 130), closeTo(.2, .006));
  });

  test('loop passes: the later one wins where it moved', () async {
    play();
    final r = c.read(automationRecorderProvider);
    for (var i = 0; i <= 100; i++) {
      r.moved(pan1, 'Pan', .5, .3, tick: 100.0 + i, open: true);
    }
    for (var i = 0; i <= 20; i++) {
      r.moved(pan1, 'Pan', .3, .9, tick: 120.0 + i, open: true);
    }
    await stop();
    final p = c.read(automationsProvider).single.points;
    expect(evalPoints(p, 110), closeTo(.3, .006));
    expect(evalPoints(p, 130), closeTo(.9, .006));
    expect(evalPoints(p, 160), closeTo(.3, .006));
  });

  test('thinning keeps within half a percent of a wild curve', () {
    final r = math.Random(5);
    var v = .5;
    final ps = [
      for (var i = 0; i < 4000; i++) (i.toDouble(), v = (v + (r.nextDouble() - .5) * (i % 700 < 300 ? .05 : .001)).clamp(0.0, 1.0)),
    ];
    final thin = thinned(ps, .005);
    expect(thin.length, lessThan(ps.length ~/ 2));
    final auto = [for (final p in thin) AutoPoint(p.$1, p.$2)];
    for (final p in ps) {
      expect(evalPoints(auto, p.$1), closeTo(p.$2, .0050001));
    }
  });

  testWidgets('a knob moved with the mouse is recorded; its menu links it', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await t.pump();
    final knob = find.byWidgetPredicate((w) => w is Knob && w.color == KnobColor.yellow && w.defaultValue == .8).first;
    play();
    await t.pump();
    fake.pos = 96 * kFpt;
    await t.drag(knob, const Offset(0, 40));
    await t.pump();
    await t.runAsync(stop);
    await t.pump();
    expect(c.read(automationsProvider).single.target, const AutoTarget(kAutoMasterVolume));
    await t.tap(knob, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Vincular a controlador…'));
    await t.pumpAndSettle();
    cc(7, .5);
    poll();
    await t.pump();
    expect(linked(), {const AutoTarget(kAutoMasterVolume)});
    await t.tap(knob, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Desvincular'));
    await t.pumpAndSettle();
    expect(linked(), isEmpty);
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
}

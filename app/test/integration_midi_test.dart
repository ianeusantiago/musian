import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart' show captureDocument;
import 'package:musian/state/audio_output.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/controller_links.dart';
import 'package:musian/state/effects.dart' show kVisView;
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/last_touched.dart';
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_info.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/templates.dart';
import 'package:musian/state/typing_piano.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/fx/fx_knob.dart';
import 'package:musian/ui/settings/settings_window.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

/// Plan 30 (playing, recording, controllers) together with plan 29 (output,
/// settings, undo levels, project tab) and plan 31 (views, Cenas).

typedef _L = LogicalKeyboardKey;
typedef _P = PhysicalKeyboardKey;

/// 48 kHz, 120 BPM: 250 frames per tick.
const _fpt = 250;

Finder _k(String s) => find.byKey(Key(s));

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late Directory dir;
  late int ch;

  setUp(() => dir = Directory.systemTemp.createTempSync('musian_midi'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  ProviderContainer app(FakeEngine e, {String? save}) {
    final c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(e),
      appDataRootProvider.overrideWithValue(() async => Directory('${dir.path}/data')),
      projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      projectSavePickerProvider.overrideWithValue((_) async => save),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    addTearDown(c.dispose);
    c.listen(recordingProvider, (_, _) {});
    c.read(projectFileProvider);
    return c;
  }

  void start({String? save}) {
    fake = FakeEngine()..midiDevices = [(id: 'knobs', name: 'Botões')];
    c = app(fake, save: save);
    ch = c.read(channelRackProvider.notifier).addSynth();
    c.read(selectedChannelProvider.notifier).select(ch);
  }

  WindowManager wm() => c.read(windowManagerProvider.notifier);
  Recording rec() => c.read(recordingProvider.notifier);
  History history() => c.read(historyProvider.notifier);
  ProjectState project() => c.read(projectProvider.notifier);
  Mixer mixer() => c.read(mixerProvider.notifier);
  ControllerLinks links() => c.read(controllerLinksProvider.notifier);
  void poll() => c.read(midiInputsProvider.notifier).poll();
  void cc(int n, double v, {double tick = 0, bool playing = false}) => fake.midiQueue.add(MidiEvent(
      type: MidiEventType.controller, device: 1, data: n, value: v, tick: tick, frame: (tick * _fpt).round(), //
      clock: (tick * _fpt).round(), state: playing ? MidiEventState.playing : MidiEventState.stopped));
  void link(AutoTarget t, int n) {
    links().learn(t, 'x');
    cc(n, 0);
    poll();
  }

  MidiEvent mark(double tick, {bool on = true, bool song = true}) => MidiEvent(
      type: MidiEventType.transport, tick: tick, frame: (tick * _fpt).round(), clock: (tick * _fpt).round(), //
      state: on ? MidiEventState.playing : MidiEventState.stopped, pass: 1, pattern: song ? 0 : 1);
  MidiEvent note(double tick, int id, {required bool on, bool forced = false}) => MidiEvent(
      type: on ? MidiEventType.noteOn : MidiEventType.noteOff, tick: tick, frame: (tick * _fpt).round(), //
      clock: (tick * _fpt).round(), data: 60, value: .5, channel: ch, state: MidiEventState.playing, pass: 1,
      note: id, forced: forced);

  /// Record and Play in SONG mode; the engine says it records.
  void play() {
    if (!c.read(projectProvider).songMode) project().toggleSongMode();
    if (!c.read(recordingProvider).record) rec().toggleRecord();
    fake.recordStateValue = 0;
    project().togglePlay();
    fake.recordStateValue = 2;
    rec().tick();
    fake.midiQueue.add(mark(0));
    poll();
  }

  Future<void> stop({int state = 3}) async {
    fake.recordStateValue = state;
    project().togglePlay();
    await rec().lastCollect;
    await history().settled();
  }

  Iterable<int> pitches() => [
        for (final p in c.read(patternsProvider).patterns) ...p.dataFor(ch).notes.map((n) => n.pitch),
      ];

  Future<void> pump(WidgetTester t) async {
    start();
    t.view.physicalSize = const Size(1600, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await t.pump(const Duration(milliseconds: 500));
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    c.dispose();
    await t.pump(const Duration(seconds: 20));
  }

  Future<void> combo(WidgetTester t, _L mod, _L k) async {
    await t.sendKeyDownEvent(mod);
    await t.sendKeyEvent(k);
    await t.sendKeyUpEvent(mod);
    await t.pump(const Duration(milliseconds: 400));
  }

  testWidgets('the PC keyboard over Cenas, windows, menus and text fields: no note is left on', (t) async {
    await pump(t);
    await combo(t, _L.controlLeft, _L.keyT);
    expect(c.read(typingPianoProvider).on, isTrue);
    Future<void> down(_L k, _P p) => t.sendKeyDownEvent(k, physicalKey: p);
    Future<void> up(_L k, _P p) => t.sendKeyUpEvent(k, physicalKey: p);

    // Held while Cenas open and close: it ends with its key.
    await down(_L.keyZ, _P.keyZ);
    expect(fake.liveNotes, {(ch, 60)});
    await combo(t, _L.altLeft, _L.f7);
    expect(c.read(scenesProvider), isNotNull);
    await up(_L.keyZ, _P.keyZ);
    expect(fake.liveNotes, isEmpty);
    // Letters play there too, R records nothing, the other keys are of Cenas.
    final scene = c.read(scenesProvider);
    await down(_L.keyR, _P.keyR);
    expect(fake.liveNotes, hasLength(1));
    expect(c.read(recordingProvider).record, isFalse);
    await t.sendKeyEvent(_L.arrowRight);
    expect(c.read(scenesProvider), isNot(scene));
    await t.sendKeyEvent(_L.escape);
    await t.pump(const Duration(milliseconds: 100));
    expect(c.read(scenesProvider), isNull);
    await up(_L.keyR, _P.keyR);
    expect(fake.liveNotes, isEmpty);

    // A text field of Configurações gets its letters; a key held before ends.
    await down(_L.keyX, _P.keyX);
    await combo(t, _L.keyX, _L.f11); // F11 with the key still down
    await up(_L.keyX, _P.keyX);
    expect(fake.liveNotes, isEmpty);
    await t.tap(find.descendant(of: find.byType(SettingsWindowBody), matching: find.byType(EditableText)).first);
    await t.pump();
    await down(_L.keyC, _P.keyC);
    expect(fake.liveNotes, isEmpty);
    await up(_L.keyC, _P.keyC);
    await t.sendKeyEvent(_L.escape);
    await t.pump(const Duration(milliseconds: 400));

    // An open menu, and turning it off with a key down.
    await t.tap(find.text('Ferramentas').first);
    await t.pump(const Duration(milliseconds: 400));
    await down(_L.keyV, _P.keyV);
    await t.sendKeyEvent(_L.escape);
    await t.pump(const Duration(milliseconds: 400));
    await up(_L.keyV, _P.keyV);
    expect(fake.liveNotes, isEmpty);
    await down(_L.keyB, _P.keyB);
    expect(fake.liveNotes, hasLength(1));
    await t.sendKeyDownEvent(_L.controlLeft);
    await t.sendKeyEvent(_L.keyT);
    await t.sendKeyUpEvent(_L.controlLeft);
    expect(fake.liveNotes, isEmpty);
    await up(_L.keyB, _P.keyB);
    // The window goes to the back, as for a file dialog.
    await combo(t, _L.controlLeft, _L.keyT);
    await down(_L.keyN, _P.keyN);
    expect(fake.liveNotes, hasLength(1));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(fake.liveNotes, isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await up(_L.keyN, _P.keyN);
    await end(t);
  });

  testWidgets('right click on the PC keyboard button opens the MIDI tab of Configurações', (t) async {
    await pump(t);
    await t.tap(_k('typingPiano'), buttons: kSecondaryButton);
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(_k('midiSettings'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    expect(c.read(settingsTabProvider), 'midi');
    expect(find.descendant(of: find.byType(SettingsWindowBody), matching: _k('midiPickup')), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    // In the font of the other tabs.
    String? family(String key) => t
        .renderObject<RenderParagraph>(find.descendant(of: _k(key), matching: find.byType(RichText)).last)
        .text
        .style
        ?.fontFamily;
    expect(family('midiPickup'), allOf(isNotNull, family('set-tab-midi')));
    await end(t);
  });

  testWidgets('a knob of the Visualizador is linked with the right click and follows the controller', (t) async {
    await pump(t);
    mixer().setFx(2, 3, 17);
    mixer().applyFxParam(2, 3, kVisView, 0);
    wm().openEffect(2, 3, size: const Size(640, 400));
    await t.pump(const Duration(milliseconds: 600));
    final knob = find.byType(FxParamKnob).first;
    final param = t.widget<FxParamKnob>(knob).param;
    await t.tap(knob, buttons: kSecondaryButton);
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(_k('linkController'));
    await t.pump(const Duration(milliseconds: 400));
    cc(30, 0);
    poll();
    final target = AutoTarget(kAutoFxParam, 2, 3, param);
    expect(c.read(controllerLinksProvider).links.single.target, target);
    links().setPickup(false);
    cc(30, .7);
    poll();
    await t.pump(const Duration(milliseconds: 600));
    expect(c.read(mixerProvider)[2].slots[3].params[param], closeTo(.7, .01));
    expect(history().lastLabel, 'Controlador');
    // Its press is the last control for "Automação do último controle" as well.
    await t.tap(knob);
    await t.pump(const Duration(milliseconds: 400));
    expect(c.read(lastTouchedProvider)?.target, target);
    await end(t);
  });

  test('trouble with the folder or the file loses no notes and no automation', () async {
    for (final (trouble, state) in [(1, 3), (2, 4)]) {
      start();
      rec().toggleArm(1);
      links().setPickup(false);
      link(const AutoTarget(kAutoInsertVolume, 1), 10);
      final depth = history().depth;
      play();
      fake.recordTroubleValue = trouble;
      rec().tick();
      fake.midiQueue.addAll([note(10, 1, on: true), note(20, 1, on: false)]);
      cc(10, .3, tick: 30, playing: true);
      cc(10, .6, tick: 60, playing: true);
      poll();
      fake.midiQueue.add(mark(100, on: false));
      await stop(state: state);
      expect(c.read(hintProvider), trouble == 1 ? kOtherFolderHint : kRecordErrorHint);
      expect(pitches(), [60]);
      expect(c.read(automationsProvider), hasLength(1));
      expect(history().depth, depth + 1);
      c.dispose();
    }
  });

  testWidgets('the output goes away in a pass with a key held: the take is placed, nothing sticks', (t) async {
    await pump(t);
    await t.runAsync(() async {
      play();
      fake.midiQueue.add(note(10, 1, on: true));
      poll();
      final o = fake.outputStatus;
      fake.nextOutputStatus = (
        state: OutputState.lost, error: OutputError.missing, mode: o.mode, deviceId: '', deviceName: '', //
        sampleRate: o.sampleRate, bufferFrames: 0, latencyFrames: 0,
      );
      c.read(audioOutputProvider.notifier).poll();
      expect(c.read(projectProvider).audioOk, isFalse);
      expect(c.read(projectProvider).isPlaying, isTrue); // it goes on when an output is back
      // Stop with none: the engine ends the pass and lets go of the key.
      fake.midiQueue.addAll([note(40, 1, on: false, forced: true), mark(40, on: false)]);
      await stop();
    });
    expect(c.read(recordingProvider).recording, isFalse);
    expect(pitches(), [60]);
    final n = c.read(patternsProvider).patterns.expand((p) => p.dataFor(ch).notes).single;
    expect((n.start % 384, n.length), (10, 30));
    expect(rec().unplaced, isFalse);
    await end(t);
  });

  test('a recording with the fewest undo levels: undone and redone as a whole', () async {
    start();
    c.read(settingsProvider.notifier).setUndoLevels(kMinUndoLevels);
    links().setPickup(false);
    const vol = AutoTarget(kAutoInsertVolume, 1);
    mixer().applyVolume(1, .25);
    link(vol, 10);
    for (var i = 0; i < kMinUndoLevels + 5; i++) {
      mixer().rename(3, 'n$i');
    }
    expect(history().depth, kMinUndoLevels);
    play();
    cc(10, .3, tick: 10, playing: true);
    cc(10, .6, tick: 60, playing: true);
    poll();
    links().endGesture();
    // More steps than are kept, in the middle of the pass.
    for (var i = 0; i < kMinUndoLevels + 5; i++) {
      mixer().rename(4, 'm$i');
    }
    // Fewer levels meanwhile do not forget the moves of the pass.
    c.read(settingsProvider.notifier)
      ..setUndoLevels(kMinUndoLevels + 10)
      ..setUndoLevels(kMinUndoLevels);
    expect(c.read(historyProvider).canUndo, isTrue);
    fake.midiQueue.addAll([note(70, 1, on: true), note(80, 1, on: false), mark(100, on: false)]);
    await stop();
    expect((history().depth, history().lastLabel), (kMinUndoLevels, 'Gravar'));
    List<Object> now() => [c.read(mixerProvider)[1].volume, c.read(automationsProvider).length, ...pitches()];
    expect(now(), [.25, 1, 60]);
    await history().undo();
    await history().settled();
    expect(now(), [.25, 0]);
    expect(c.read(mixerProvider)[4].name, 'm${kMinUndoLevels + 4}');
    await history().redo();
    await history().settled();
    expect(now(), [.25, 1, 60]);
  });

  test('links, project tab, pan law and Visualizador: saved, copied and kept in a template', () async {
    final path = '${dir.path}/x.musian';
    start(save: path);
    mixer().setFx(2, 3, 17);
    mixer().applyFxParam(2, 3, kVisView, .5);
    link(const AutoTarget(kAutoFxParam, 2, 3, 1), 21);
    link(AutoTarget(kAutoChannelVolume, ch), 22);
    c.read(projectInfoProvider.notifier)
      ..edit(InfoField.title, 'Noite')
      ..edit(InfoField.comments, 'a\nb')
      ..setPanLaw(PanLaw.triangular);
    Object? seen(ProviderContainer x) {
      final j = captureDocument(x).toJson();
      return [
        j['version'], j['info'], j['panLaw'],
        for (final l in j['controllerLinks'] as List) // a channel has another id in each session
          if ((l as Map)['target'] case final Map t) [l['cc'], l['name'], t['kind'], if (t['kind'] == kAutoFxParam) t['a'], t['b'], t['c']],
        for (final i in j['mixer'] as List) (i as Map)['fx'],
      ].toString();
    }

    final want = seen(c);
    expect(want, allOf(contains('Noite'), contains('21'), contains('22')));
    final auto = c.read(autosaveProvider.notifier), t = c.read(templatesProvider.notifier);
    await auto.start();
    expect(await auto.now(), isTrue);
    expect(await t.save('Base'), TemplateSave.saved);
    expect(await c.read(projectFileProvider.notifier).save(), isTrue);
    c.read(projectInfoProvider.notifier).edit(InfoField.genre, 'x'); // work to recover
    c.read(projectInfoProvider.notifier).edit(InfoField.genre, '');
    expect(await auto.now(), isTrue);
    c.dispose(); // a crash

    final e = FakeEngine(), d = app(e);
    expect(await d.read(projectFileProvider.notifier).open(path), isTrue);
    expect((seen(d), e.panLaw), (want, 1));
    // The link of the channel is on the channel as it is now.
    final now = d.read(channelRackProvider).single.id;
    expect(d.read(controllerLinksProvider).links.map((l) => l.target), contains(AutoTarget(kAutoChannelVolume, now)));
    await d.read(projectFileProvider.notifier).newProject();
    expect(d.read(controllerLinksProvider).links, isEmpty);
    expect((d.read(projectInfoProvider), e.panLaw), (const ProjectInfo(), 0));
    await d.read(templatesProvider.notifier).refresh();
    expect(await d.read(templatesProvider.notifier).open(d.read(templatesProvider).single), isTrue);
    expect((seen(d), e.panLaw), (want, 1));
    await d.read(projectFileProvider.notifier).newProject();
    await d.read(autosaveProvider.notifier).start();
    expect(await d.read(autosaveProvider.notifier).recover(d.read(autosaveProvider).offers.single), isTrue);
    expect((seen(d), e.panLaw), (want, 1));
  });
}

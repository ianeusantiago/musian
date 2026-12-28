import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/mixer_view.dart';
import 'package:musian/state/preset_store.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

/// State of the Mixer extras (plan 23); the widgets are in mixer_extras_ui_test.dart.
class _Env {
  _Env() {
    c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    c.read(projectFileProvider);
  }
  final fake = FakeEngine();
  late final ProviderContainer c;
  Mixer get mx => c.read(mixerProvider.notifier);
  InsertModel ins(int i) => c.read(mixerProvider)[i];
  Automations get autos => c.read(automationsProvider.notifier);
  History get h => c.read(historyProvider.notifier);
  String get json => jsonEncode(captureDocument(c).toJson());
  bool get dirty => c.read(projectFileProvider).dirty;
  Future<void> reload() async {
    final doc = ProjectDocument.fromJson(jsonDecode(json) as Map);
    await c.read(projectFileProvider.notifier).replayForTest(doc, const {});
  }
}

void main() {
  test('track delay: engine, undo, clamp, save and load', () async {
    final e = _Env();
    expect(e.mx.setDelay(3, 12.5), isTrue);
    expect(e.mx.setDelay(3, 12.5), isFalse);
    expect(e.fake.insertDelay[3], 12.5);
    expect(e.dirty, isTrue);
    e.mx.setDelay(4, 9999);
    expect(e.fake.insertDelay[4], 500);
    await e.h.undo();
    expect(e.fake.insertDelay[4], 0);
    await e.reload();
    expect((e.ins(3).delayMs, e.fake.insertDelay[3]), (12.5, 12.5));
    e.mx.reset();
    expect(e.fake.insertDelay[3], 0);
  });

  test('EQ width: engine Q, defaults, kept by frequency and gain edits', () async {
    final e = _Env();
    e.mx.applyEq(2, 0, const EqBand(200, 6));
    expect(e.fake.insertEqQ[(2, 0)], kEqDefaultQ[0]);
    expect(e.mx.nudge(e.mx.eqParam(2, 0), const EqBand(200, 6, 99)), isTrue);
    expect(e.fake.insertEqQ[(2, 0)], 8);
    await e.reload();
    expect(e.ins(2).eq[0], const EqBand(200, 6, 8));
    expect(e.fake.insertEqQ[(2, 0)], 8);
    expect(e.fake.insertEqQ[(2, 1)], kEqDefaultQ[1]);
    await e.h.undo(); // history was cleared by the load
    expect(e.ins(2).eq[0].q, 8);
  });

  test('the EQ curve uses the engine formula for any Q', () {
    // RBJ peak, computed here independently at half the centre frequency.
    double db(double q) {
      final a = math.pow(10, 12 / 40), w0 = 2 * math.pi * 1000 / 48000, w = w0 / 2, al = math.sin(w0) / (2 * q);
      double mag(double b0, double b1, double b2) {
        final re = b0 + b1 * math.cos(w) + b2 * math.cos(2 * w), im = b1 * math.sin(w) + b2 * math.sin(2 * w);
        return re * re + im * im;
      }

      return 10 *
          math.log(mag(1 + al * a, -2 * math.cos(w0), 1 - al * a) / mag(1 + al / a, -2 * math.cos(w0), 1 - al / a)) /
          math.ln10;
    }

    for (final q in [0.3, 0.7, 8.0]) {
      expect(eqResponseDb([kEqDefaults[0], EqBand(1000, 12, q), kEqDefaults[2]], 500, 48000), closeTo(db(q), 1e-6));
    }
    for (final b in [0, 2]) {
      List<EqBand> bands(double? q) => [...kEqDefaults]..[b] = EqBand(1000, 9, q);
      for (final f in [100.0, 1000.0, 9000.0]) {
        expect(eqResponseDb(bands(kEqDefaultQ[b]), f, 48000), closeTo(eqResponseDb(bands(null), f, 48000), 1e-6));
      }
    }
  });

  test('the EQ curve clamps the corners like the engine (10 Hz .. 0.45 x rate)', () {
    // Low shelf: the corner is 2.5 x the frequency, far past 0.45 x 44100 here.
    double at(double f, double? q) => eqResponseDb([EqBand(f, 9, q), kEqDefaults[1], kEqDefaults[2]], 12000, 44100);
    for (final q in [null, 0.3, 8.0]) {
      expect(at(20000, q), closeTo(at(0.45 * 44100 / 2.5, q), 1e-9));
    }
  });

  group('sends', () {
    test('the pre flag is sent again after undo, redo, load, level and kind changes', () async {
      final e = _Env();
      const at = (1, 2);
      e.mx.toggleSend(1, 2);
      expect(e.fake.preSends, isEmpty);
      expect(e.mx.toggleSendPre(1, 2), isTrue);
      expect(e.fake.preSends, {at});
      e.mx.applySendLevel(1, 2, 0.4);
      e.mx.commitSendLevel(1, 2, 1);
      expect(e.ins(1).sends[2], const SendLink(0.4, pre: true));
      e.mx.toggleSendKind(1, 2);
      expect(e.ins(1).sends[2], const SendLink(0, sidechain: true, pre: true));
      expect(e.fake.preSends, {at});
      e.mx.removeSend(1, 2);
      expect(e.fake.preSends, isEmpty);
      await e.h.undo();
      expect(e.fake.preSends, {at});
      await e.h.undo();
      expect(e.ins(1).sends[2], const SendLink(0.4, pre: true));
      await e.h.undo();
      expect(e.fake.sends[at], (1.0, false));
      expect(e.fake.preSends, {at});
      await e.h.undo();
      expect(e.fake.preSends, isEmpty);
      await e.h.redo();
      expect(e.fake.preSends, {at});
      await e.reload();
      expect(e.fake.preSends, {at});
      expect(e.mx.toggleSendPre(1, 5), isFalse);
    });

    test('removing a send takes its automation along; undo brings both back', () async {
      final e = _Env();
      e.mx.toggleSend(1, 2);
      e.mx.toggleSend(1, 3);
      const t = AutoTarget(kAutoSendLevel, 1, 2);
      e.autos.createClip(t, 'Envio', 0.8);
      e.autos.createClip(const AutoTarget(kAutoSendLevel, 1, 3), 'Envio', 0.8);
      e.mx.removeSend(1, 2);
      expect([for (final a in e.c.read(automationsProvider)) a.target.b], [3]);
      await e.h.undo();
      expect(e.autos.isAutomated(t), isTrue);
      expect(e.ins(1).sends[2], const SendLink(1));
      await e.reload();
      expect(e.autos.isAutomated(t), isTrue);
    });
  });

  group('mute lock and solo', () {
    test('a locked insert is kept audible through its engine solo', () async {
      final e = _Env();
      e.mx.toggleLock(3);
      expect(e.fake.insertSolo[3] ?? false, isFalse);
      e.mx.toggleSolo(1);
      expect((e.fake.insertSolo[1], e.fake.insertSolo[3]), (true, true));
      expect(e.ins(3).solo, isFalse);
      expect(soloHeard(e.c.read(mixerProvider)), {0, 1, 3});
      await e.reload();
      expect((e.fake.insertSolo[1], e.fake.insertSolo[3]), (true, true));
      e.mx.toggleSolo(1);
      expect((e.fake.insertSolo[1], e.fake.insertSolo[3]), (false, false));
      expect(soloHeard(e.c.read(mixerProvider)), isNull);
    });

    test('Alt+click solos one insert with what it feeds and what feeds it, in one step', () async {
      final e = _Env();
      e.mx.toggleSend(2, 5); // 2 -> 5 -> 7, 1 -> 2, 4 -> 5
      e.mx.toggleSend(5, 7);
      e.mx.toggleSend(1, 2);
      e.mx.toggleSend(4, 5);
      e.mx.toggleSidechain(9, 2);
      e.mx.toggleSolo(8);
      expect(e.mx.toggleSoloRouting(2), isTrue);
      expect([for (final m in e.c.read(mixerProvider)) if (m.solo) m.index], [2]);
      expect((e.fake.insertSolo[2], e.fake.insertSolo[8]), (true, false));
      expect(soloHeard(e.c.read(mixerProvider)), {0, 1, 2, 5, 7});
      e.mx.toggleSoloRouting(2);
      expect(soloHeard(e.c.read(mixerProvider)), isNull);
      await e.h.undo();
      await e.h.undo();
      expect([for (final m in e.c.read(mixerProvider)) if (m.solo) m.index], [8]);
    });
  });

  group('slots', () {
    test('A/B: first compare copies, then each keeps its own values', () async {
      final e = _Env();
      e.mx.setFx(1, 0, 3);
      e.mx.nudgeFxParam(1, 0, 0, 0.9);
      expect(e.mx.compareFx(1, 0), isTrue);
      expect((e.ins(1).slots[0].onB, e.fake.fxParams[(1, 0)]![0]), (true, 0.9));
      e.mx.nudgeFxParam(1, 0, 0, 0.1);
      e.mx.compareFx(1, 0);
      expect((e.ins(1).slots[0].onB, e.fake.fxParams[(1, 0)]![0]), (false, 0.9));
      await e.reload();
      e.mx.compareFx(1, 0);
      expect((e.ins(1).slots[0].onB, e.fake.fxParams[(1, 0)]![0]), (true, 0.1));
      e.mx.copyFxState(1, 0); // B over A
      e.mx.compareFx(1, 0);
      expect(e.fake.fxParams[(1, 0)]![0], 0.1);
      await e.h.undo();
      await e.h.undo();
      e.mx.compareFx(1, 0);
      expect(e.fake.fxParams[(1, 0)]![0], 0.9);
      expect(e.fake.fxCalls.where((x) => x == 'set:1:0:3'), hasLength(2)); // never reloaded: add and load only
    });

    // Review focus 4.
    test('A/B while a parameter is dragged or automated; a moved slot keeps B and its automation', () async {
      final e = _Env();
      e.mx.setFx(1, 0, 3);
      final d = e.mx.beginFxDrag(1, 0)..set(0, 0.8);
      e.mx.compareFx(1, 0); // records the drag first
      expect(d.active, isFalse);
      d.set(0, 0.2);
      expect(e.ins(1).slots[0].params[0], 0.8);
      e.mx.nudgeFxParam(1, 0, 0, 0.3);
      e.autos.createClip(const AutoTarget(kAutoFxParam, 1, 0, 0), 'x', 0.5);
      expect(e.mx.compareFx(1, 0), isTrue);
      expect(e.autos.isAutomated(const AutoTarget(kAutoFxParam, 1, 0, 0)), isTrue);
      final before = e.json;
      e.mx.moveFx(1, 0, 4);
      expect(e.ins(1).slots[4].other!.params[0], 0.3);
      expect(e.autos.isAutomated(const AutoTarget(kAutoFxParam, 1, 4, 0)), isTrue);
      await e.h.undo();
      expect(e.json, before);
      for (var k = 0; k < 4; k++) {
        await e.h.undo(); // compare, automation, nudge, compare
      }
      expect(e.ins(1).slots[0].params[0], 0.8);
      await e.h.undo();
      expect(e.ins(1).slots[0].params, fxType(3)!.defaults);
    });

    test('defaults, preset, paste and colour are one step each', () async {
      final e = _Env();
      e.mx.setFx(1, 0, 3);
      e.c.read(windowManagerProvider.notifier).openEffect(1, 0);
      final wm = e.c.read(windowManagerProvider.notifier);
      expect(e.mx.loadFxState(1, 0, 3, const FxState([.1, .2, .3, .4], .6)), isTrue);
      expect([e.fake.fxParams[(1, 0)], e.fake.fxMix[(1, 0)]], [[.1, .2, .3, .4], .6]);
      expect(e.mx.loadFxState(1, 0, 2, const FxState([], 1)), isFalse);
      expect(wm.effectTarget, (1, 0)); // still open
      e.mx.resetFx(1, 0);
      expect(e.ins(1).slots[0].params, fxType(3)!.defaults);
      await e.h.undo();
      e.mx.setFxColor(1, 0, 2);
      e.mx.renameFx(1, 0, 'Sala');
      final copy = e.ins(1).slots[0];
      e.mx.putFx(2, 3, copy, 'Paste effect');
      expect(e.ins(2).slots[3], copy);
      expect(e.fake.fxType[(2, 3)], 3);
      await e.reload();
      expect(e.ins(2).slots[3], copy);
      e.mx.setFxColor(2, 3, null);
      expect(e.ins(2).slots[3].colorIndex, isNull);
      // Over another effect: its automation goes, undo brings all back.
      e.mx.setFx(1, 1, 2);
      e.autos.createClip(const AutoTarget(kAutoFxParam, 1, 1, 0), 'x', 0.5);
      final before = e.json;
      e.mx.putFx(1, 1, copy, 'Paste effect');
      expect(e.c.read(automationsProvider), isEmpty);
      await e.h.undo();
      expect(e.json, before);
    });
  });

  test('a track preset sets the sound, not name, mute or routing; one step', () async {
    final e = _Env();
    e.mx.setFx(1, 0, 3);
    e.mx.setVolume(1, 0.3);
    e.mx.setPan(1, -0.5);
    e.mx.commitEq(1, 1, kEqDefaults[1], const EqBand(500, 4, 3));
    final data = jsonDecode(jsonEncode(insertPresetData(e.ins(1)))) as Map<String, Object?>;
    final sound = insertSoundOf(Preset(path: 'x', kind: PresetKind.mixer, type: kInsertPresetType, data: data))!;
    e.mx.rename(2, 'Voz');
    e.mx.toggleSend(2, 5);
    e.mx.setFx(2, 0, 2);
    e.autos.createClip(const AutoTarget(kAutoFxParam, 2, 0, 0), 'x', 0.5);
    final before = e.json;
    expect(e.mx.setSound(2, sound), isTrue);
    final m = e.ins(2);
    expect((m.name, m.volume, m.pan, m.slots[0].type, m.eq[1]), ('Voz', 0.3, -0.5, 3, const EqBand(500, 4, 3)));
    expect(m.sends.keys, [5]);
    expect(e.c.read(automationsProvider), isEmpty);
    await e.h.undo();
    expect(e.json, before);
    // Refused by the engine: nothing changes.
    e.fake.refuseFx = true;
    expect(e.mx.setSound(2, sound), isFalse);
    e.fake.refuseFx = false;
    expect(e.json, before);
  });

  group('moving an insert', () {
    // Review focus 5.
    test('everything that points at it follows; undo restores exactly', () async {
      final e = _Env();
      final rack = e.c.read(channelRackProvider.notifier);
      final p = e.c.read(projectProvider.notifier);
      rack.addSynthUndoable();
      rack.addSynthUndoable();
      final [a, b] = [for (final c in e.c.read(channelRackProvider)) c.id];
      rack.setInsert(a, 3);
      rack.setInsert(b, 4);
      final track = p.ensureTrack(0);
      p.setTrackInsert(track, 3);
      e.fake.devices = [(id: 'mic', name: 'Mic', channels: 2, isDefault: true)];
      final rec = e.c.read(recordingProvider.notifier)..refreshDevices();
      rec.setInput(3, 'mic', 2);
      rec.toggleArm(3);
      rec.toggleMonitor(4);
      e.mx
        ..setLook(3, (name: 'Voz', colorIndex: 1, icon: 'mic'))
        ..setDelay(3, 20)
        ..toggleLock(3)
        ..toggleMute(4)
        ..setFx(3, 2, 3)
        ..nudgeFxParam(3, 2, 0, 0.7)
        ..compareFx(3, 2)
        ..setFx(4, 0, 4)
        ..toggleSlotsOn(4)
        ..toggleToMaster(3)
        ..toggleSend(3, 4) // between the two
        ..toggleSendPre(3, 4)
        ..toggleSend(1, 8)
        ..toggleSend(1, 3)
        ..toggleSend(1, 9)
        ..toggleSidechain(4, 6);
      for (final t in const [
        AutoTarget(kAutoInsertVolume, 3), AutoTarget(kAutoInsertPan, 4), AutoTarget(kAutoFxParam, 3, 2, 0), //
        AutoTarget(kAutoSendLevel, 3, 4), AutoTarget(kAutoInsertVolume, 9), AutoTarget(kAutoSendLevel, 1, 3),
      ]) {
        e.autos.createClip(t, 't', 0.5);
      }
      e.c.read(selectedInsertProvider.notifier).select(3);
      e.c.read(windowManagerProvider.notifier).openEffect(3, 2);
      final before = e.json;
      final sends = {...e.fake.sends}, fx = {...e.fake.fxType}..removeWhere((_, t) => t == 0);

      expect(e.mx.moveInsert(3, 1), isTrue);
      expect(e.ins(4).look, (name: 'Voz', colorIndex: 1, icon: 'mic'));
      expect(e.ins(3).name, 'Insert 3'); // a default name stays with the place
      expect((e.fake.insertDelay[4], e.fake.insertDelay[3], e.ins(4).locked), (20, 0, true));
      expect((e.fake.insertMute[3], e.fake.insertMute[4]), (true, false));
      expect((e.fake.fxType[(4, 2)], e.fake.fxParams[(4, 2)]![0], e.ins(4).slots[2].onB), (3, 0.7, true));
      expect((e.fake.fxType[(3, 0)], e.fake.fxSlotsOn[3], e.fake.fxSlotsOn[4]), (4, false, true));
      expect((e.fake.toMaster[4], e.fake.toMaster[3]), (false, true));
      expect(e.fake.sends, {(4, 3): (1.0, false), (1, 8): (1.0, false), (1, 4): (1.0, false), (1, 9): (1.0, false), (3, 6): (0.0, true)});
      expect(e.fake.preSends, {(4, 3)});
      expect((e.fake.channelRoute[a], e.fake.channelRoute[b], e.fake.trackRoute[track]), (4, 3, 4));
      final r = e.c.read(recordingProvider);
      expect([r.inputs.keys.toList(), r.armed, r.monitorOff], [[4], {4}, {3}]);
      expect([for (final x in e.c.read(automationsProvider)) x.target], const [
        AutoTarget(kAutoInsertVolume, 4), AutoTarget(kAutoInsertPan, 3), AutoTarget(kAutoFxParam, 4, 2, 0), //
        AutoTarget(kAutoSendLevel, 4, 3), AutoTarget(kAutoInsertVolume, 9), AutoTarget(kAutoSendLevel, 1, 4),
      ]);
      expect(e.c.read(selectedInsertProvider), 4);
      expect(e.c.read(windowManagerProvider.notifier).effectTarget, (4, 2));

      await e.h.undo();
      expect(e.json, before);
      expect(e.fake.sends, sends);
      expect({...e.fake.fxType}..removeWhere((_, t) => t == 0), fx);
      expect(e.fake.preSends, {(3, 4)});
      expect([e.c.read(selectedInsertProvider), e.c.read(recordingProvider).armed], [3, {3}]);
      await e.h.redo();
      expect(e.ins(4).name, 'Voz');
    });

    test('the pads routed to it come along, and undo steps with pads still fit', () async {
      final e = _Env();
      final rack = e.c.read(channelRackProvider.notifier);
      final id = instrumentOfType(kDrumPadsType)!.add(rack);
      rack.applyInsert(id, 3);
      rack.setPadInsert(id, 1, 3);
      rack.setPadInsert(id, 2, 4);
      rack.setPadInsert(id, 5, 9);
      List<int> pads() => [for (final i in [0, 1, 2, 5]) rack.byId(rack.resolve(id))!.pads[i].insert];
      List<int?> engine() => [for (final i in [1, 2, 5]) e.fake.padInserts[(rack.resolve(id), i)]];
      expect(e.mx.moveInsert(3, 1), isTrue);
      expect(rack.byId(id)!.insert, 4);
      expect([...pads(), ...engine()], [...[-1, 4, 3, 9], ...[4, 3, 9]]);
      rack.setPadInsert(id, 1, 7);
      rack.remove(id);
      await e.h.undo();
      expect(pads(), [-1, 7, 3, 9]);
      await e.h.undo();
      await e.h.undo();
      expect([...pads(), ...engine()], [...[-1, 3, 4, 9], ...[3, 4, 9]]);
      await e.h.undo(); // the route given before the move
      expect(pads(), [-1, 3, 4, -1]);
      await e.h.goTo(e.h.depth + 4);
      expect(e.c.read(channelRackProvider), isEmpty);
      await e.h.undo();
      expect([...pads(), ...engine()], [...[-1, 7, 3, 9], ...[7, 3, 9]]);
    });

    test('stops at the ends, skips other docks, refuses while recording or when the engine refuses', () async {
      final e = _Env();
      expect(e.mx.moveInsert(0, 1), isFalse);
      expect(e.mx.moveInsert(1, -1), isFalse);
      expect(e.mx.moveInsert(kInsertCount - 1, 1), isFalse);
      e.mx.setDock(3, InsertDock.right);
      e.mx.rename(2, 'B');
      e.mx.moveInsert(2, 1);
      expect((e.ins(4).name, e.ins(3).dock), ('B', InsertDock.right));
      expect(e.mx.moveInsert(3, 1), isFalse); // alone in its dock
      e.mx.setFx(4, 1, 3);
      final before = e.json;
      e.fake.refuseFx = true;
      expect(e.mx.moveInsert(4, 1), isFalse);
      e.fake.refuseFx = false;
      expect(e.json, before);
      e.c.read(recordingProvider.notifier).toggleRecord();
      e.c.read(projectProvider.notifier).togglePlay();
      e.fake.recordStateValue = 2;
      expect(e.mx.moveInsert(4, 1), isFalse);
    });
  });

  group('moving an insert while recording', () {
    test('undo and redo are refused with the hint and lose no step', () async {
      final e = _Env();
      e.fake.devices = [(id: 'mic', name: 'Mic', channels: 2, isDefault: true)];
      final rec = e.c.read(recordingProvider.notifier)..refreshDevices();
      rec.setInput(1, 'mic', 1);
      rec.toggleArm(1);
      rec.toggleRecord();
      e.mx.moveInsert(1, 1);
      HistoryState h() => e.c.read(historyProvider);
      void record(bool on) {
        e.fake.recordStateValue = on ? 2 : 0;
        final p = e.c.read(projectProvider.notifier);
        on ? p.togglePlay() : p.pause();
      }

      record(true);
      expect(rec.live, isTrue);
      final before = e.json;
      final rev = h().revision;
      await e.h.undo();
      expect(e.json, before);
      expect([e.fake.armed[2], e.h.depth, h().canRedo, h().revision], [true, 1, false, rev]);
      expect(e.c.read(hintProvider), kMoveRecordingHint);
      // Other steps undo as always.
      e.mx.setDelay(5, 3);
      await e.h.undo();
      expect((e.ins(5).delayMs, e.h.depth), (0, 1));
      record(false);
      await e.h.undo();
      expect([e.c.read(recordingProvider).armed, e.h.depth], [{1}, 0]);
      e.c.read(hintProvider.notifier).clear();
      record(true);
      await e.h.redo();
      expect([e.c.read(recordingProvider).armed, e.h.depth, h().canRedo], [{1}, 0, true]);
      expect(e.c.read(hintProvider), kMoveRecordingHint);
      record(false);
      await e.h.redo();
      expect([e.c.read(recordingProvider).armed, e.h.depth], [{2}, 1]);
    });

    test('a refused input leaves no old route behind, says so, and undo brings it back', () async {
      final e = _Env();
      e.fake.devices = [
        (id: 'mic', name: 'Mic', channels: 2, isDefault: true), (id: 'usb', name: 'USB', channels: 2, isDefault: false)];
      final rec = e.c.read(recordingProvider.notifier)..refreshDevices();
      rec.setInput(1, 'mic', 0);
      rec.setInput(2, 'usb', 0);
      e.fake.inputResults['mic'] = -2;
      e.mx.moveInsert(1, 1);
      expect(e.fake.inputs[2]?.id, isNull); // not still the USB one
      expect(e.fake.inputs[1]?.id, 'usb');
      expect(e.c.read(hintProvider), kMissingInputHint);
      e.fake.inputResults.remove('mic');
      await e.h.undo();
      expect([e.fake.inputs[1]?.id, e.fake.inputs[2]?.id], ['mic', 'usb']);
    });
  });

  test('automation names follow a moved insert with a default name; typed names stay', () async {
    final e = _Env();
    e.mx.rename(4, 'Voz');
    e.mx.toggleSend(3, 8);
    for (final (t, n) in const [
      (AutoTarget(kAutoInsertVolume, 3), 'Volume (Insert 3)'),
      (AutoTarget(kAutoInsertPan, 4), 'Pan (Voz)'),
      (AutoTarget(kAutoSendLevel, 3, 8), 'Envio (Insert 3 → Insert 8)'),
      (AutoTarget(kAutoInsertVolume, 8), 'Volume (Insert 3)'), // another insert's
      (AutoTarget(kAutoInsertPan, 3), 'Meu pan do Insert 3'),
    ]) {
      e.autos.createClip(t, n, .5);
    }
    List<String> names() => [for (final a in e.c.read(automationsProvider)) a.name];
    final before = names();
    e.mx.moveInsert(3, 1);
    expect(names(), [
      'Volume (Insert 4)', 'Pan (Voz)', 'Envio (Insert 4 → Insert 8)', 'Volume (Insert 3)', 'Meu pan do Insert 3']);
    await e.h.undo();
    expect(names(), before);
  });

  test('wrong types in the optional fields read as their defaults', () async {
    final e = _Env();
    e.mx.setFx(1, 0, 3);
    e.mx.toggleSend(1, 2);
    e.mx.setVolume(1, 0.5);
    final m = jsonDecode(e.json) as Map<String, Object?>;
    final ins = (m['mixer']! as List)[1] as Map;
    ins.addAll(<String, Object?>{'delayMs': 'x', 'locked': 1, 'color': 'red', 'icon': 3, 'dock': 'left'});
    ((ins['eq'] as List)[1] as Map)['q'] = 'wide';
    ((ins['sends'] as List)[0] as Map)['pre'] = 'yes';
    final fx = (ins['fx'] as List)[0] as Map;
    fx.addAll(<String, Object?>{'color': [], 'onB': 'no', 'other': <String, Object?>{'params': ['x'], 'mix': 1}});
    m['view'] = [1];
    final doc = ProjectDocument.fromJson(m);
    await e.c.read(projectFileProvider.notifier).replayForTest(doc, const {});
    final i = e.ins(1);
    expect((i.volume, i.delayMs, i.locked, i.colorIndex, i.icon, i.dock), (0.5, 0, false, null, null, InsertDock.centre));
    expect((i.eq[1].q, i.sends[2]), (null, const SendLink(1)));
    expect(i.slots[0], FxSlot.fresh(3));
    // Whole numbers are numbers.
    ins['delayMs'] = 7;
    ((ins['eq'] as List)[1] as Map)['q'] = 2;
    fx['other'] = <String, Object?>{'params': [1, 0, 0, 0], 'mix': 0};
    final whole = ProjectDocument.fromJson(m).mixer[1];
    expect([whole.delayMs, whole.eqQ[1], whole.fx[0].other!.$1, whole.fx[0].other!.$2], [7, 2, [1, 0, 0, 0], 0]);
    // The older fields still refuse a damaged file.
    ins['volume'] = 'x';
    expect(() => ProjectDocument.fromJson(m), throwsFormatException);
  });

  group('live drags', () {
    test('a notch never joins a step that is no longer the newest, whatever the control', () async {
      final e = _Env();
      e.mx.setFx(1, 0, 3);
      e.mx.nudgeFxParam(1, 0, 0, .5);
      e.mx.nudge(e.mx.volumeParam(1), .5);
      final d = e.h.depth;
      e.mx.nudgeFxParam(1, 0, 0, .9, join: true);
      expect(e.h.depth, d + 1);
      e.mx.nudge(e.mx.volumeParam(1), .3, join: true);
      expect(e.h.depth, d + 2);
      await e.h.undo();
      await e.h.undo();
      expect((e.ins(1).volume, e.ins(1).slots[0].params[0]), (.5, .5));
    });

    test('one step; undo in the middle takes it back; a removed send ends it', () async {
      final e = _Env();
      final d = e.mx.beginDrag(e.mx.delayParam(1))
        ..set(5)
        ..set(9);
      d.end();
      d.set(50);
      expect((e.h.depth, e.ins(1).delayMs), (1, 9));
      final d2 = e.mx.beginDrag(e.mx.volumeParam(1))..set(0.1);
      await e.h.undo(); // drops the drag, then undoes the delay
      expect((e.ins(1).volume, e.ins(1).delayMs, d2.active), (0.8, 0, false));
      e.mx.toggleSend(1, 2);
      final d3 = e.mx.beginDrag(e.mx.sendParam(1, 2))..set(0.2);
      e.mx.removeSend(1, 2);
      final depth = e.h.depth;
      d3.end();
      expect(e.h.depth, depth);
      // Another drag records the first.
      final d4 = e.mx.beginDrag(e.mx.panParam(1))..set(0.5);
      e.mx.beginFxDrag(1, 0);
      expect((d4.active, e.h.depth), (false, depth + 1));
    });

    test('wheel notches join into one step per control', () async {
      final e = _Env();
      e.mx.nudge(e.mx.delayParam(1), 1.0);
      e.mx.nudge(e.mx.delayParam(1), 2.0, join: true);
      expect(e.h.depth, 1);
      e.mx.nudge(e.mx.delayParam(2), 3.0, join: true);
      expect(e.h.depth, 2);
      await e.h.undo();
      await e.h.undo();
      expect((e.ins(1).delayMs, e.ins(2).delayMs), (0, 0));
      await e.h.redo();
      expect(e.ins(1).delayMs, 2);
    });
  });

  test('look, lock, dock and view survive a load; an untouched project keeps its JSON', () async {
    final e = _Env();
    final clean = e.json;
    for (final k in ['delayMs', 'locked', 'color"', 'icon', 'dock', '"q"', 'pre', 'view', 'other', 'onB']) {
      expect(clean.contains('"${k.replaceAll('"', '')}"'), isFalse, reason: k);
    }
    e.mx.setLook(1, (name: 'Voz', colorIndex: 2, icon: 'mic'));
    e.mx.setLook(1, (name: ' ', colorIndex: 2, icon: 'mic'));
    expect(e.ins(1).name, 'Voz');
    e.mx.toggleLock(1);
    e.mx.setDock(1, InsertDock.left);
    expect(e.mx.setDock(0, InsertDock.left), isFalse);
    e.c.read(mixerViewProvider.notifier)
      ..setLayout(MixerLayout.compact)
      ..toggleWave();
    final saved = e.json;
    await e.reload();
    expect(e.json, saved);
    expect((e.ins(1).look, e.ins(1).locked, e.ins(1).dock), ((name: 'Voz', colorIndex: 2, icon: 'mic'), true, InsertDock.left));
    expect(e.c.read(mixerViewProvider), const MixerViewState(layout: MixerLayout.compact, wave: true));
    await e.c.read(projectFileProvider.notifier).newProject();
    expect(e.json, clean);
    expect(e.dirty, isFalse);
    e.c.read(mixerViewProvider.notifier).toggleWave();
    expect(e.dirty, isTrue);
    expect(MixerViewState.fromJson({'layout': 'x', 'wave': 3}), const MixerViewState());
  });

  test('waveform history keeps the latest peaks per insert', () {
    final m = MixerMeters();
    for (var k = 1; k <= kWaveLength + 3; k++) {
      m.update(Float32List(kInsertCount * 2)..[5 * 2 + 1] = k / 1000, const Duration(milliseconds: 33));
    }
    expect(m.wave(5, 0), closeTo((kWaveLength + 3) / 1000, 1e-6));
    expect(m.wave(5, kWaveLength - 1), closeTo(4 / 1000, 1e-6));
    expect(m.wave(4, 0), 0);
    m.reset();
    expect(m.wave(5, 0), 0);
  });
}

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/controller_links.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/automation/automation_window.dart';
import 'package:musian/ui/automation/curve_painter.dart';
import 'package:musian/ui/controls/knob.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => '/k/Kick.wav'),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);

Automations _autos(ProviderContainer c) => c.read(automationsProvider.notifier);
History _h(ProviderContainer c) => c.read(historyProvider.notifier);
ProjectState _proj(ProviderContainer c) => c.read(projectProvider.notifier);
List<ClipModel> _clips(ProviderContainer c) =>
    [for (final t in c.read(projectProvider).tracks) ...t.clips];
List<ClipModel> _autoClips(ProviderContainer c) => [for (final x in _clips(c)) if (x.isAutomation) x];

/// One bar at 120 BPM, 48 kHz.
const _bar = 96000;

Future<(ProviderContainer, FakeEngine, int)> _withKick() async {
  final fake = FakeEngine();
  final c = _container(fake);
  final id = await c.read(channelRackProvider.notifier).add('/k/Kick.wav');
  return (c, fake, id);
}

void main() {
  group('curve formula (engine golden vectors)', () {
    // engine/tests/automation_test.cpp AutomationCurve.VectorsForEveryType
    const rows = <(int, double, List<double>)>[
      (0, -1, [0.200000, 0.704538, 0.750202, 0.778807, 0.800000, 0.716168, 0.762886]),
      (0, 0, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.380000, 0.560000]),
      (0, 1, [0.200000, 0.200009, 0.202344, 0.260068, 0.800000, 0.200039, 0.210078]),
      (1, -1, [0.200000, 0.475101, 0.500000, 0.524899, 0.800000, 0.481443, 0.508252]),
      (1, 0, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.380000, 0.560000]),
      (1, 1, [0.200000, 0.201172, 0.500000, 0.798828, 0.800000, 0.205039, 0.749668]),
      (2, -1, [0.2, 0.2, 0.2, 0.2, 0.2, 0.2, 0.2]),
      (2, 0, [0.2, 0.2, 0.2, 0.2, 0.2, 0.2, 0.2]),
      (2, 1, [0.2, 0.2, 0.2, 0.2, 0.2, 0.2, 0.2]),
      (3, -1, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.373077, 0.557692]),
      (3, 0, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.350000, 0.500000]),
      (3, 1, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.373077, 0.557692]),
      (4, -1, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.380554, 0.558892]),
      (4, 0, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.365600, 0.552800]),
      (4, 1, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.380554, 0.558892]),
      (5, -1, [0.200000, 0.200000, 0.200000, 0.200000, 0.800000, 0.800000, 0.800000]),
      (5, 0, [0.200000, 0.200000, 0.800000, 0.800000, 0.800000, 0.200000, 0.800000]),
      (5, 1, [0.200000, 0.200000, 0.200000, 0.200000, 0.800000, 0.800000, 0.800000]),
      (6, -1, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.522658, 0.648168]),
      (6, 0, [0.200000, 0.500000, 0.500000, 0.500000, 0.800000, 0.522658, 0.471832]),
      (6, 1, [0.200000, 0.350000, 0.500000, 0.650000, 0.800000, 0.237342, 0.471832]),
      (7, -1, [0.200000, 0.287868, 0.500000, 0.712132, 0.800000, 0.323664, 0.592705]),
      (7, 0, [0.200000, 0.287868, 0.500000, 0.712132, 0.800000, 0.323664, 0.592705]),
      (7, 1, [0.200000, 0.287868, 0.500000, 0.712132, 0.800000, 0.323664, 0.592705]),
    ];
    const xs = [0.0, .25, .5, .75, 1.0, .3, .6];
    test('every type and tension', () {
      for (final (type, tension, v) in rows) {
        for (var i = 0; i < xs.length; i++) {
          expect(evalCurve(CurveType.values[type], tension, .2, .8, xs[i]), closeTo(v[i], 1e-4),
              reason: 'type $type tension $tension x ${xs[i]}');
        }
      }
    });

    test('points: outside holds the ends, coincident later wins', () {
      const ps = [AutoPoint(0, .1), AutoPoint(10, .3), AutoPoint(10, .9), AutoPoint(20, .9)];
      expect(evalPoints(ps, 5), closeTo(.2, 1e-9));
      expect(evalPoints(ps, 10), .9);
      expect(evalPoints(ps, -1), .1);
      expect(evalPoints(ps, 99), .9);
      expect(evalPoints(const [], 0), -1);
    });

    test('the painter samples the same formula', () {
      const ps = [AutoPoint(0, .2, tension: 1), AutoPoint(100, .8)];
      final ys = curveSamples(ps, from: 0, to: 100, count: 5);
      expect(ys, [
        for (final x in [0, 25, 50, 75, 100]) closeTo(evalPoints(ps, x.toDouble()), 1e-12),
      ]);
      expect(ys[2], closeTo(0.202344, 1e-4));
    });
  });

  group('creating a clip', () {
    test('channel volume → "Volume (Kick)" on the first free track at the playhead bar', () async {
      final (c, fake, ch) = await _withKick();
      addTearDown(c.dispose);
      // A clip on lane 0 covering bars 1..4 and the playhead in bar 2.
      _proj(c).ensureTrack(0);
      await _proj(c).addFile('/a/loop.wav'); // lane 1 (new track), frame 0, 2 s = 1 bar
      _proj(c).seek(_bar + 1000);
      final vol = c.read(channelRackProvider).first.volume;
      final id = _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', vol / 1.25);
      expect(id, isNotNull);
      final a = c.read(automationsProvider).single;
      expect(a.name, 'Volume (Kick)');
      expect(a.points, [AutoPoint(0, vol / 1.25), AutoPoint(1536, vol / 1.25)]);
      final clip = _autoClips(c).single;
      expect(clip.ticks, (start: 384, length: 1536, offset: 0));
      expect(clip.info.startFrame, _bar);
      expect(clip.info.lengthFrames, 4 * _bar);
      // Lane 0 is empty, lane 1 holds the audio clip at bar 1 only: lane 0.
      expect(clip.info.trackId, c.read(projectProvider).tracks[0].id);
      final e = _autos(c).engineIdOrNull(a.id)!;
      expect(fake.automations[e], (kAutoChannelVolume, ch, 0, 0));
      expect(fake.autoPoints[e]!.length, 2);
      expect(fake.calls, contains('autoClip:${clip.info.trackId}:$e:$_bar:${4 * _bar}:0'));
      expect(_autos(c).isAutomated(AutoTarget(kAutoChannelVolume, ch)), isTrue);
      await _h(c).undo();
      expect(c.read(automationsProvider), isEmpty);
      expect(_autoClips(c), isEmpty);
      expect(fake.automations, isEmpty);
      _h(c).redo();
      expect(_autoClips(c).single.info.startFrame, _bar);
      expect(fake.automations.length, 1);
    });

    test('skips a busy lane', () async {
      final (c, _, ch) = await _withKick();
      addTearDown(c.dispose);
      await _proj(c).addFile('/a/loop.wav'); // lane 0, bar 1
      _autos(c).createClip(AutoTarget(kAutoChannelPan, ch), 'Pan (Kick)', .5);
      expect(_autoClips(c).single.info.trackId, c.read(projectProvider).tracks[1].id);
    });
  });

  group('point edits', () {
    test('pure edits: snap, Alt bypass, clamp, tension, type, value, delete blocked at 2', () {
      const ps = [AutoPoint(0, .5), AutoPoint(384, .5)];
      final added = addPoint(ps, 100, .9, length: 384, snapTicks: 96);
      expect(added[1], const AutoPoint(96, .9));
      expect(addPoint(ps, 100, .9, length: 384, snapTicks: 96, bypass: true)[1].t, 100);
      expect(addPoint(ps, 999, 2, length: 384)[2], const AutoPoint(384, 1));
      // Move: snapped, clamped between neighbours and to 0..1.
      expect(movePoint(added, 1, 200, -1, length: 384, snapTicks: 96)[1], const AutoPoint(192, 0));
      expect(movePoint(added, 1, 999, .3, length: 384, snapTicks: 1)[1].t, 384);
      expect(movePoint(added, 0, 50, .3, length: 384, snapTicks: 1)[0].t, 50);
      expect(movePoint(added, 2, 9999, .3, length: 384)[2].t, 384);
      expect(setTension(added, 0, 3)[0].tension, 1);
      expect(setType(added, 1, CurveType.pulse)[1].type, CurveType.pulse);
      expect(setValue(added, 1, .25)[1].v, .25);
      expect(deletePoint(added, 1)!.length, 2);
      expect(deletePoint(ps, 0), isNull);
    });

    test('setPoints is undoable and sent to the engine', () async {
      final (c, fake, ch) = await _withKick();
      addTearDown(c.dispose);
      _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
      final a = c.read(automationsProvider).single;
      final e = _autos(c).engineIdOrNull(a.id)!;
      final next = setTension(addPoint(a.points, 768, 1, length: a.length), 0, .5);
      expect(_autos(c).setPoints(a.id, next), isTrue);
      expect(c.read(automationsProvider).single.points.length, 3);
      expect(fake.autoPoints[e]!.length, 3);
      expect(fake.autoPoints[e]!.first.tension, .5);
      expect(fake.autoPoints[e]![1].ticks, 768);
      await _h(c).undo();
      expect(c.read(automationsProvider).single.points, a.points);
      expect(fake.autoPoints[e]!.length, 2);
      _h(c).redo();
      expect(fake.autoPoints[e]!.length, 3);
      // Fewer than 2 points is refused.
      expect(_autos(c).setPoints(a.id, [const AutoPoint(0, 1)]), isFalse);
    });
  });

  group('clips', () {
    test('move, resize, slice, mute, duplicate, delete are undoable; BPM change keeps ticks', () async {
      final (c, fake, ch) = await _withKick();
      addTearDown(c.dispose);
      _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
      var clip = _autoClips(c).single;
      final tid = clip.info.trackId;
      _h(c).run(MoveClipCommand(clip.info.id, tid, 0, tid, _bar));
      expect(_autoClips(c).single.ticks!.start, 384);
      await _h(c).undo();
      expect(_autoClips(c).single.ticks!.start, 0);
      // Resize.
      _h(c).run(TrimClipCommand(clip.info.id, (start: 0, offset: 0, length: 4 * _bar),
          (start: 0, offset: 0, length: 2 * _bar)));
      expect(_autoClips(c).single.ticks!.length, 768);
      await _h(c).undo();
      expect(_autoClips(c).single.ticks!.length, 1536);
      // Slice at bar 2: two clips of the same automation, offset 384.
      _h(c).run(SliceClipCommand(clip.info.id, _bar));
      final parts = _autoClips(c)..sort((x, y) => x.ticks!.start.compareTo(y.ticks!.start));
      expect([for (final p in parts) p.ticks], [
        (start: 0, length: 384, offset: 0),
        (start: 384, length: 1152, offset: 384),
      ]);
      expect(parts.every((p) => p.automation == clip.automation), isTrue);
      final e = _autos(c).engineIdOrNull(clip.automation)!;
      expect(fake.autoClipOf[parts[1].info.id], e);
      await _h(c).undo();
      expect(_autoClips(c).length, 1);
      // Mute.
      _h(c).run(MuteClipCommand(clip.info.id, true));
      expect(_autoClips(c).single.muted, isTrue);
      await _h(c).undo();
      expect(_autoClips(c).single.muted, isFalse);
      // Duplicate.
      _h(c).run(DuplicateClipsCommand([clip.info.id], 4 * _bar));
      expect(_autoClips(c).map((x) => x.ticks!.start).toSet(), {0, 1536});
      await _h(c).undo();
      expect(_autoClips(c).length, 1);
      // Delete and undo: re-created on the same automation.
      _h(c).run(DeleteClipsCommand([clip.info.id]));
      expect(_autoClips(c), isEmpty);
      await _h(c).undo();
      clip = _autoClips(c).single;
      expect(clip.automation, c.read(automationsProvider).single.id);
      expect(fake.autoClipOf[clip.info.id], e);
      // BPM 60: ticks kept, frames doubled.
      _proj(c).setBpm(60);
      clip = _autoClips(c).single;
      expect(clip.ticks, (start: 0, length: 1536, offset: 0));
      expect(clip.info.lengthFrames, 8 * _bar);
      expect(fake.regions[clip.info.id]!.length, 8 * _bar);
    });

    test('paint a clip of an automation', () async {
      final (c, fake, ch) = await _withKick();
      addTearDown(c.dispose);
      _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
      final a = c.read(automationsProvider).single;
      expect(_autos(c).paintClip(2, a.id, 2 * _bar), isTrue);
      expect(_autoClips(c).length, 2);
      await _h(c).undo();
      expect(_autoClips(c).length, 1);
    });
  });

  group('target removal', () {
    test('deleting a channel removes its automation clips; undo restores both (alias-resolved)', () async {
      final (c, fake, ch) = await _withKick();
      addTearDown(c.dispose);
      final rack = c.read(channelRackProvider.notifier);
      _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
      final a = c.read(automationsProvider).single;
      _autos(c).setPoints(a.id, addPoint(a.points, 384, 1, length: a.length));
      expect(rack.remove(ch), isTrue);
      expect(c.read(automationsProvider), isEmpty);
      expect(_autoClips(c), isEmpty);
      expect(fake.automations, isEmpty);
      await _h(c).undo();
      final now = c.read(channelRackProvider).single.id;
      expect(now, isNot(ch));
      final back = c.read(automationsProvider).single;
      expect(back.target, AutoTarget(kAutoChannelVolume, now));
      expect(back.points.length, 3);
      final e = _autos(c).engineIdOrNull(back.id)!;
      expect(fake.automations[e], (kAutoChannelVolume, now, 0, 0));
      expect(fake.autoPoints[e]!.length, 3);
      final clip = _autoClips(c).single;
      expect(fake.autoClipOf[clip.info.id], e);
      // Redo deletes again (old id resolves to the new channel).
      _h(c).redo();
      expect(c.read(automationsProvider), isEmpty);
      expect(c.read(channelRackProvider), isEmpty);
    });

    test('a synth channel delete takes its synth-param automation', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final rack = c.read(channelRackProvider.notifier);
      final s = rack.addSynth();
      _autos(c).createClip(AutoTarget(kAutoSynthParam, s, 3), 'Cutoff (Musian Synth)', .5);
      expect(rack.remove(s), isTrue);
      expect(c.read(automationsProvider), isEmpty);
      await _h(c).undo();
      final now = c.read(channelRackProvider).single.id;
      expect(c.read(automationsProvider).single.target, AutoTarget(kAutoSynthParam, now, 3));
      expect(_autoClips(c).length, 1);
    });

    test('automations removed together come back in their order, links too', () async {
      final fake = FakeEngine();
      final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
      addTearDown(c.dispose);
      final m = c.read(mixerProvider.notifier), links = c.read(controllerLinksProvider.notifier);
      m
        ..setFx(1, 0, 3)
        ..setFx(1, 1, 3);
      final targets = [
        const AutoTarget(kAutoInsertPan, 2), const AutoTarget(kAutoFxParam, 1, 0, 0), //
        const AutoTarget(kAutoInsertVolume, 2), const AutoTarget(kAutoFxParam, 1, 0, 1),
        const AutoTarget(kAutoFxParam, 1, 0, 2),
      ];
      for (final t in targets) {
        _autos(c).createClip(t, '$t', .5);
      }
      ControllerLink link(int p) =>
          ControllerLink(device: 'x', channel: 0, cc: p, target: AutoTarget(kAutoFxParam, 1, 0, p), name: '$p');
      links.applyLinks([link(0), link(1), link(2)]);
      List<Object> order() => [
            for (final a in c.read(automationsProvider)) a.target,
            for (final l in c.read(controllerLinksProvider).links) l.cc,
          ];
      final want = [...targets, 0, 1, 2];
      expect(order(), want);
      expect(m.removeFx(1, 0), isTrue);
      expect(order(), [targets[0], targets[2]]);
      await c.read(historyProvider.notifier).undo();
      expect(order(), want);
      expect(m.moveInsert(1, 1), isTrue);
      await c.read(historyProvider.notifier).undo();
      expect(order(), want);
    });

    test('removing an effect slot removes its automations; undo restores both', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final mixer = c.read(mixerProvider.notifier);
      mixer.setFx(1, 2, 1);
      _autos(c).createClip(const AutoTarget(kAutoFxParam, 1, 2, 0), 'Cutoff (Filter)', .3);
      _autos(c).createClip(const AutoTarget(kAutoInsertVolume, 1), 'Volume (Insert 1)', .3);
      expect(mixer.removeFx(1, 2), isTrue);
      expect([for (final a in c.read(automationsProvider)) a.target.kind], [kAutoInsertVolume]);
      expect(_autoClips(c).length, 1);
      await _h(c).undo();
      expect(c.read(automationsProvider).length, 2);
      expect(_autoClips(c).length, 2);
      expect(fake.automations.values, contains((kAutoFxParam, 1, 2, 0)));
    });
  });

  test('moving an effect slot retargets its automations; undo restores; round trip', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final mixer = c.read(mixerProvider.notifier);
    mixer.setFx(1, 0, 1);
    mixer.setFx(1, 1, 2);
    _autos(c).createClip(const AutoTarget(kAutoFxParam, 1, 0, 0), 'Cutoff (Filter)', .3);
    final clip = _autoClips(c).single;
    expect(mixer.moveFx(1, 0, 2), isTrue);
    final a = c.read(automationsProvider).single;
    expect(a.target, const AutoTarget(kAutoFxParam, 1, 2, 0));
    expect(_autos(c).isAutomated(const AutoTarget(kAutoFxParam, 1, 0, 0)), isFalse);
    final e = _autos(c).engineIdOrNull(a.id)!;
    expect(fake.automations[e], (kAutoFxParam, 1, 2, 0));
    final moved = _autoClips(c).single;
    expect(moved.ticks, clip.ticks);
    expect(fake.autoClipOf[moved.info.id], e);
    expect(c.read(projectProvider.notifier).resolve(clip.info.id), moved.info.id);
    final doc = ProjectDocument.fromJson(captureDocument(c).toJson());
    expect(doc.automations.single.b, 2);
    await _h(c).undo();
    expect(c.read(automationsProvider).single.target, const AutoTarget(kAutoFxParam, 1, 0, 0));
    expect(fake.automations.values.single, (kAutoFxParam, 1, 0, 0));
    expect(_autoClips(c).length, 1);
  });

  test('editor range grows with a clip resized past the automation length', () async {
    final (c, _, ch) = await _withKick();
    addTearDown(c.dispose);
    _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
    final a = c.read(automationsProvider).single;
    final clip = _autoClips(c).single;
    expect(_autos(c).rangeOf(a.id), 1536);
    _h(c).run(TrimClipCommand(clip.info.id, (start: 0, offset: 0, length: 4 * _bar),
        (start: 0, offset: 0, length: 8 * _bar)));
    expect(_autos(c).rangeOf(a.id), 3072);
    expect(addPoint(a.points, 3000, .2, length: _autos(c).rangeOf(a.id)).last.t, 3000);
    await _h(c).undo();
    expect(_autos(c).rangeOf(a.id), 1536);
  });

  testWidgets('tapping a pattern clip after an automation clip paints patterns again', (tester) async {
    final (c, _, ch) = await _withKick();
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
    c.read(patternsProvider.notifier).paintClip(1, 0);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    final auto = _autoClips(c).single;
    final pat = _clips(c).firstWhere((x) => x.isPattern);
    await tester.tap(find.byKey(ValueKey('clip${auto.info.id}')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_autos(c).paintSource, auto.automation);
    await tester.tap(find.byKey(ValueKey('clip${pat.info.id}')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_autos(c).paintSource, isNull);
    final area = find.byKey(const Key('paintArea'));
    await tester.tapAt(tester.getTopLeft(area) + const Offset(900, 2 * 40 + 10));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_clips(c).where((x) => x.isPattern).length, 2);
    expect(_autoClips(c).length, 1);
  });

  group('document', () {
    test('round trip keeps automations and their clips', () async {
      final (c, fake, ch) = await _withKick();
      addTearDown(c.dispose);
      _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
      final a = c.read(automationsProvider).single;
      _autos(c).setPoints(a.id, setType(addPoint(a.points, 384, 1, length: a.length), 1, CurveType.stairs));
      final clip = _autoClips(c).single;
      _h(c).run(MuteClipCommand(clip.info.id, true));
      final doc = ProjectDocument.fromJson(captureDocument(c).toJson());
      expect(doc.automations.single.points.length, 3);
      expect(doc.tracks.expand((t) => t.clips).single.isAutomation, isTrue);

      final fake2 = FakeEngine();
      final c2 = _container(fake2);
      addTearDown(c2.dispose);
      final samples = {for (final e in doc.samples.entries) e.key: e.value};
      await c2.read(projectFileProvider.notifier).replayForTest(doc, samples);
      final b = c2.read(automationsProvider).single;
      final newCh = c2.read(channelRackProvider).single.id;
      expect(b.name, 'Volume (Kick)');
      expect(b.target, AutoTarget(kAutoChannelVolume, newCh));
      expect(b.points[1].type, CurveType.stairs);
      final c2clip = _autoClips(c2).single;
      expect(c2clip.ticks, clip.ticks);
      expect(c2clip.muted, isTrue);
      expect(fake2.autoClipOf[c2clip.info.id], _autos(c2).engineIdOrNull(b.id));
    });

    test('an old document (no automation) loads without any', () {
      final doc = ProjectDocument.fromJson({
        'format': 'musian',
        'version': 1,
        'tracks': [],
        'channels': [],
      });
      expect(doc.automations, isEmpty);
    });
  });

  testWidgets('knob menu creates the clip; the knob shows the automated marker', (tester) async {
    final (c, _, ch) = await _withKick();
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    final knob = find.byKey(const Key('chVol0'));
    expect(knob, findsOneWidget);
    expect(find.byType(AutomatedMark), findsNothing);
    await tester.tap(knob, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Criar clipe de automação'));
    await tester.pumpAndSettle();
    final a = c.read(automationsProvider).single;
    expect(a.name, 'Volume (Kick)');
    expect(a.target, AutoTarget(kAutoChannelVolume, ch));
    expect(find.descendant(of: knob, matching: find.byType(AutomatedMark)), findsOneWidget);
    expect(tester.widget<Knob>(knob).automated, isTrue);
  });

  testWidgets('playlist draws the clip with its name and curve; double-click opens the editor; '
      'editor right-click adds a point; channel rack lists it', (tester) async {
    final (c, _, ch) = await _withKick();
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    _autos(c).createClip(AutoTarget(kAutoChannelVolume, ch), 'Volume (Kick)', .5);
    c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    final clip = _autoClips(c).single;
    final view = find.byKey(ValueKey('clip${clip.info.id}'));
    expect(view, findsOneWidget);
    expect(find.descendant(of: view, matching: find.text('Volume (Kick)')), findsOneWidget);
    expect(
        find.descendant(
            of: view, matching: find.byWidgetPredicate((w) => w is CustomPaint && w.painter is CurvePainter)),
        findsOneWidget);
    expect(find.byKey(const Key('autoRow0')), findsOneWidget);
    c.read(windowManagerProvider.notifier).close(WindowKind.channelRack);
    await tester.pump();
    await tester.tap(view);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(view);
    await tester.pumpAndSettle();
    expect(c.read(windowManagerProvider.notifier).automationTarget, c.read(automationsProvider).single.id);
    final body = find.byType(AutomationWindowBody);
    expect(body, findsOneWidget);
    await tester.tapAt(tester.getCenter(body).translate(0, -20), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(c.read(automationsProvider).single.points.length, 3);
  });
}

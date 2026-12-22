import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/project/document.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/state/audio_editor.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/time_edit.dart';
import 'package:musian/state/track_commands.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) {
  final c = ProviderContainer(overrides: [
    engineProvider.overrideWithValue(fake),
    audioPickerProvider.overrideWithValue(() async => '/a.wav'),
    windowTitleProvider.overrideWithValue((_) {}),
  ]);
  addTearDown(c.dispose);
  return c;
}

History _h(ProviderContainer c) => c.read(historyProvider.notifier);
ProjectState _p(ProviderContainer c) => c.read(projectProvider.notifier);
List<ClipModel> _audio(ProviderContainer c) => [
      for (final x in _p(c).allClips)
        if (!x.isPattern && !x.isAutomation) x,
    ];
ClipModel _pat(ProviderContainer c) => _p(c).allClips.firstWhere((x) => x.isPattern);

/// Tempo clip over 8 bars: [a] BPM until tick 1152, then [b].
int _steps(ProviderContainer c, double a, double b) {
  final autos = c.read(automationsProvider.notifier)..createTempoClip();
  final id = c.read(automationsProvider).last.id;
  autos.setPoints(id, [
    AutoPoint(0, tempoNorm(a), type: CurveType.hold),
    AutoPoint(1152, tempoNorm(b), type: CurveType.hold),
    AutoPoint(1536, tempoNorm(b)),
  ]);
  return id;
}

/// (start in the engine, end in the engine), real frames.
(int, int) _real(FakeEngine f, int id) {
  final s = f.clips[id]!.startFrame;
  return (s, s + f.clipRegion(id)!.length);
}

void _agrees(FakeEngine f, ProviderContainer c) {
  for (final x in _audio(c)) {
    final r = f.clipRegion(x.info.id)!;
    expect((x.offsetFrames, x.info.lengthFrames, x.bufferFrames), (r.offset, r.length, r.bufferFrames));
  }
}

void main() {
  group('I1 stretched buffers swapped by a cache hit', () {
    test('move into another tempo, undo, duplicate, slice, time edit, save', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      await _p(c).addFile('/loop 120bpm.wav'); // 96000 frames at 120
      _steps(c, 120, 60);
      final a = _audio(c).single.info;
      expect(_h(c).run(MoveClipCommand(a.id, a.trackId, 0, a.trackId, 288000)), isTrue);
      expect(_audio(c).single.info.lengthFrames, 192000);
      _agrees(fake, c);
      final doc = captureDocument(c);
      expect(doc.tracks.first.clips.single.length, 96000); // at the project BPM
      await _h(c).undo();
      expect(_audio(c).single.info.lengthFrames, 96000);
      _agrees(fake, c);
      expect(_h(c).run(DuplicateClipsCommand([a.id], 288000)), isTrue);
      expect([for (final x in _audio(c)) x.info.lengthFrames], [96000, 192000]);
      _agrees(fake, c);
      // The copy's right half cut, then trimmed: undo restores both.
      final copy = _audio(c).last.info;
      _h(c).run(SliceClipCommand(copy.id, 288000 + 24000));
      _agrees(fake, c);
      await _h(c).undo();
      expect([for (final x in _audio(c)) (x.offsetFrames, x.info.lengthFrames)], [(0, 96000), (0, 192000)]);
      _agrees(fake, c);
      _h(c).run(RemoveTimeCommand(c.read(markersProvider.notifier), 384, 768));
      _agrees(fake, c);
      await _h(c).undo();
      expect([for (final x in _audio(c)) (x.info.startFrame, x.info.lengthFrames)], [(0, 96000), (288000, 192000)]);
      _agrees(fake, c);
    });
  });

  test('a clip starting exactly on a tempo step reads the new tempo', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    final ps = _p(c);
    await ps.addFile('/loop 120bpm.wav');
    _steps(c, 139, 60); // the step at tick 1152 is frame 248633.09: rounds down
    final a = _audio(c).single.info;
    _h(c).run(MoveClipCommand(a.id, a.trackId, 0, a.trackId, 288000)); // tick 1152
    expect(fake.clips[a.id]!.startFrame, 248633);
    expect(_audio(c).single.info.lengthFrames, 192000);
    expect(ps.projectBpmScale(_audio(c).single), closeTo(.5, 1e-9));
    // A piece cut there starts on the whole frame, a hair before the step.
    _h(c).run(MoveClipCommand(a.id, a.trackId, 288000, a.trackId, 240000));
    _h(c).run(SliceClipCommand(a.id, 288000));
    final right = _audio(c).last;
    expect(ps.startTick(right), lessThan(1152));
    expect(fake.clipRegion(right.info.id)!.bufferFrames, 192000);
    expect(ps.projectBpmScale(right), closeTo(.5, 1e-9));
  });

  group('I2 one correct publish per edit under a map', () {
    test('move, right trim, slip and audio move', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      await _p(c).addFile('/a.wav');
      _steps(c, 60, 60);
      c.read(patternsProvider.notifier).paintClip(2, 96000);
      final p = _pat(c).info;
      expect(fake.published[p.id]!.toSet(), {192000}); // never at the grid frame 96000
      List<int> during(int id, void Function() edit) {
        final n = fake.published[id]!.length;
        edit();
        return fake.published[id]!.sublist(n);
      }

      expect(during(p.id, () => _h(c).run(MoveClipCommand(p.id, p.trackId, 96000, p.trackId, 192000))), [384000]);
      expect(
          during(p.id, () => _h(c).run(TrimClipCommand(p.id, (start: 192000, offset: 0, length: 96000),
              (start: 192000, offset: 0, length: 48000)))),
          [384000]);
      expect(fake.placed[p.id]!.length, closeTo(192, 1e-6));
      expect(
          during(p.id, () => _h(c).run(TrimClipCommand(p.id, (start: 192000, offset: 0, length: 48000),
              (start: 192000, offset: 24000, length: 48000)))),
          [384000]);
      expect(fake.regions[p.id], (offset: 24000, length: 96000)); // offset nominal, length real
      // A left trim: at the new start from the first publish on.
      expect(
          during(p.id, () => _h(c).run(TrimClipCommand(p.id, (start: 192000, offset: 24000, length: 48000),
              (start: 216000, offset: 48000, length: 24000)))).toSet(),
          {432000});
      final a = _audio(c).single.info;
      expect(during(a.id, () => _h(c).run(MoveClipCommand(a.id, a.trackId, 0, a.trackId, 24000))), [48000]);
      _h(c).run(DuplicateClipsCommand([a.id, p.id], 96000));
      for (final x in _p(c).allClips.where((x) => !x.isAutomation)) {
        if (x.info.id == a.id || x.info.id == p.id) continue;
        expect(fake.published[x.info.id]!.toSet(), {_p(c).realFrame(x.info.startFrame)});
      }
    });
  });

  group('I3 project BPM under a map', () {
    test('audio keeps its song position and drags back exactly; undo of an older move too', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      await _p(c).addFile('/a.wav');
      _steps(c, 100, 60);
      final a = _audio(c).single.info;
      _h(c).run(MoveClipCommand(a.id, a.trackId, 0, a.trackId, 96123)); // tick 384.492
      _h(c).run(MoveClipCommand(a.id, a.trackId, 96123, a.trackId, 384000)); // tick 1536
      final real = fake.clips[a.id]!.startFrame;
      final n = fake.published[a.id]!.length;
      for (final b in [121.0, 133.3, 140.0]) {
        _p(c).setBpm(b);
        expect(fake.placed[a.id]!.start, 1536);
        expect(fake.clips[a.id]!.startFrame, real);
      }
      expect(_audio(c).single.info.startFrame, _p(c).tickFrames(1536));
      expect(fake.published[a.id]!.sublist(n), isEmpty); // nothing to re-send
      await _h(c).undo();
      expect(fake.placed[a.id]!.start, closeTo(384.492, 1e-9));
      _p(c).setBpm(120);
      expect(_audio(c).single.info.startFrame, 96123);
    });
  });

  group('I4 time edits on audio', () {
    Future<(FakeEngine, ProviderContainer)> takes({bool mapped = false, double bpm = 140}) async {
      final fake = FakeEngine()..clipLength = 50001;
      final c = _container(fake);
      _p(c).setBpm(bpm);
      if (mapped) {
        final autos = c.read(automationsProvider.notifier)..createTempoClip();
        autos.setPoints(c.read(automationsProvider).single.id,
            [AutoPoint(0, tempoNorm(90)), AutoPoint(1536, tempoNorm(171))]);
      }
      // Three contiguous recorded takes, off the tick grid.
      for (var k = 0; k < 3; k++) {
        await _p(c).placeTake(
            (insert: 1, path: '/t$k.wav', startFrame: 200123 + k * 50001, offsetFrames: 0, channels: 2));
      }
      return (fake, c);
    }

    List<(int, int, int)> layout(ProviderContainer c) =>
        [for (final x in _audio(c)) (x.info.startFrame, x.offsetFrames, x.info.lengthFrames)]..sort((a, b) => a.$1 - b.$1);

    void contiguous(FakeEngine f, ProviderContainer c) {
      final l = [for (final x in _audio(c)) _real(f, x.info.id)]..sort((a, b) => a.$1 - b.$1);
      for (var i = 1; i < l.length; i++) {
        expect(l[i].$1, l[i - 1].$2);
      }
    }

    for (final mapped in [false, true]) {
      test('remove / insert keep the pieces contiguous, undo is exact (map: $mapped)', () async {
        final (fake, c) = await takes(mapped: mapped);
        contiguous(fake, c);
        final m = c.read(markersProvider.notifier);
        final before = layout(c);
        final real = {for (final x in _audio(c)) _real(fake, x.info.id)};
        final cut = _p(c).ticksOf(_audio(c)[1].info.startFrame) + 60; // inside the 2nd take
        for (final edit in [
          () => RemoveTimeCommand(m, 0, 131),
          () => InsertTimeCommand(m, 0, 77),
          () => RemoveTimeCommand(m, cut, cut + 31),
        ]) {
          expect(_h(c).run(edit()), isTrue);
          contiguous(fake, c);
          await _h(c).undo();
          expect(layout(c), before);
          expect({for (final x in _audio(c)) _real(fake, x.info.id)}, real);
          _h(c).redo();
          contiguous(fake, c);
          await _h(c).undo();
          expect(layout(c), before);
        }
      });
    }

    test('without a map the shift is the removed frames exactly', () async {
      final (_, c) = await takes(bpm: 120);
      _h(c).run(RemoveTimeCommand(c.read(markersProvider.notifier), 0, 131));
      expect(layout(c).first.$1, 200123 - 131 * 250);
    });

    test('clips on a locked track move too (whole-song edit)', () async {
      final (_, c) = await takes(bpm: 120);
      _h(c).run(SetTrackPropsCommand(_audio(c).first.info.trackId, 'Lock', locked: true));
      _h(c).run(InsertTimeCommand(c.read(markersProvider.notifier), 0, 96));
      expect(layout(c).first.$1, 200123 + 24000);
    });

    test('the exact starts survive save and open', () async {
      final (_, c) = await takes(mapped: true);
      final doc = ProjectDocument.fromJson(captureDocument(c).toJson());
      final want = [for (final x in _audio(c)) (x.info.startFrame, x.at)];
      final fake = FakeEngine()..clipLength = 50001;
      final c2 = _container(fake);
      final samples = {for (final e in doc.samples.entries) e.key: '/${e.key}.wav'};
      await _p(c2).loadFrom(doc, samples);
      expect([for (final x in _audio(c2)) (x.info.startFrame, x.at)], unorderedEquals(want));
    });

    test('a deleted take comes back at the exact place', () async {
      final (fake, c) = await takes(mapped: true);
      final x = _audio(c)[1];
      final real = _real(fake, x.info.id);
      _h(c).run(DeleteClipsCommand([x.info.id]));
      await _h(c).undo();
      expect({for (final y in _audio(c)) _real(fake, y.info.id)}, contains(real));
      contiguous(fake, c);
    });
  });

  group('I5 locked tracks', () {
    test('a take skips a locked track, with a hint', () async {
      final c = _container(FakeEngine());
      _p(c).ensureTrack(1);
      final t = c.read(projectProvider).tracks;
      _h(c).run(SetTrackPropsCommand(t[0].id, 'Lock', locked: true));
      final id = await _p(c)
          .placeTake((insert: 1, path: '/t.wav', startFrame: 0, offsetFrames: 0, channels: 2));
      expect(_p(c).clipById(id)!.info.trackId, t[1].id);
      expect(c.read(hintProvider), contains('travada'));
    });

    test('the audio editor does not open for, nor save to, a locked clip', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      await _p(c).addFile('/a.wav');
      final a = _audio(c).single.info;
      final ed = c.read(audioEditorProvider.notifier);
      expect(await ed.openClip(a.id), isTrue);
      ed.select(100, 300);
      expect(ed.apply(EditOp.delete), isTrue);
      _h(c).run(SetTrackPropsCommand(a.trackId, 'Lock', locked: true));
      expect(await ed.applyChanges(), isFalse);
      expect(_audio(c).single.path, '/a.wav');
      expect(c.read(hintProvider), contains('travada'));
      ed.closeNow();
      c.read(hintProvider.notifier).clear();
      expect(await ed.openClip(a.id), isFalse);
      expect(c.read(hintProvider), contains('travada'));
    });
  });

  test('recording under a map: grid start, real length, free lane by real span', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    _steps(c, 60, 60);
    final id = await _p(c)
        .placeTake((insert: 1, path: '/t.wav', startFrame: 48000, offsetFrames: 1000, channels: 2));
    final x = _p(c).clipById(id)!;
    expect((x.info.startFrame, x.offsetFrames, x.info.lengthFrames), (24000, 1000, 95000));
    expect(_real(fake, id), (48000, 143000));
    expect(fake.published[id]!.toSet(), {48000});
  });
}

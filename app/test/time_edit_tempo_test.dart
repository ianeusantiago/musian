import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/time_edit.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) {
  final c = ProviderContainer(overrides: [
    engineProvider.overrideWithValue(fake),
    windowTitleProvider.overrideWithValue((_) {}),
  ]);
  addTearDown(c.dispose);
  return c;
}

History _h(ProviderContainer c) => c.read(historyProvider.notifier);
ProjectState _p(ProviderContainer c) => c.read(projectProvider.notifier);
Markers _m(ProviderContainer c) => c.read(markersProvider.notifier);
List<ClipModel> _tempo(ProviderContainer c) => [for (final x in _p(c).allClips) if (x.isAutomation) x];

/// A tempo clip at [start] with (tick, BPM) [points], [length] ticks long.
void _clip(ProviderContainer c, int start, int length, List<(int, double)> points,
    {int lane = 0, int offset = 0, CurveType type = CurveType.single, double tension = 0}) {
  final autos = c.read(automationsProvider.notifier)..createTempoClip();
  final a = c.read(automationsProvider).last;
  autos.setPoints(a.id, [
    for (final (t, b) in points) AutoPoint(t.toDouble(), tempoNorm(b), type: type, tension: tension),
  ]);
  final x = _tempo(c).firstWhere((x) => x.automation == a.id);
  expect(
      _p(c).setPatternTicks(x.info.id, (start: start, length: length, offset: offset),
          trackId: _p(c).ensureTrack(lane)),
      isTrue);
}

int _at(FakeEngine f, int tick) => f.tickToFrame(tick.toDouble());

void main() {
  /// Arrangements of tempo clips, by name.
  final songs = <String, void Function(ProviderContainer)>{
    'ramp': (c) => _clip(c, 0, 1536, [(0, 120), (1536, 60)]),
    'late ramp': (c) => _clip(c, 960, 960, [(0, 150), (960, 70)]),
    'trimmed ramp': (c) => _clip(c, 0, 1200, [(0, 120), (1536, 60)], offset: 100),
    'curved ramp': (c) => _clip(c, 0, 1536, [(0, 120), (1536, 60)], tension: .6),
    'several': (c) {
      _clip(c, 0, 1000, [(0, 120), (1000, 60)]);
      _clip(c, 1300, 300, [(0, 90), (300, 180)]);
      _clip(c, 2600, 400, [(0, 100), (400, 80)]);
    },
    'overlapped': (c) {
      _clip(c, 0, 3000, [(0, 120), (3000, 60)]);
      _clip(c, 900, 500, [(0, 200), (500, 180)], lane: 1);
    },
    'same start': (c) {
      _clip(c, 600, 1800, [(0, 120), (1800, 60)]);
      _clip(c, 600, 900, [(0, 200), (900, 90)], lane: 1);
    },
  };
  final ranges = <String, (int, int)>{
    'over the end': (1152, 2304),
    'over the start': (0, 1100),
    'inside': (400, 700),
    'all': (0, 3100),
    'the middle clip': (1200, 1700),
    'up to a clip': (700, 2600),
  };

  /// Frames from [from] to every 12th tick after it, over 2400 ticks.
  List<int> tail(FakeEngine f, int from) =>
      [for (var d = 0; d <= 2400; d += 12) _at(f, from + d) - _at(f, from)];
  List<int> head(FakeEngine f, int to) => [for (var t = 0; t <= to; t += 12) _at(f, t)];
  void same(List<int> got, List<int> want, String why) {
    for (var i = 0; i < want.length; i++) {
      expect(got[i], closeTo(want[i], 2), reason: '$why, step $i');
    }
  }

  for (final song in songs.entries) {
    test('removed time keeps the tempo of the rest: ${song.key}', () async {
      for (final r in ranges.entries) {
        final why = '${song.key}, ${r.key}';
        final fake = FakeEngine();
        final c = _container(fake);
        song.value(c);
        final (from, to) = r.value;
        final before = head(fake, from), after = tail(fake, to);
        final map = fake.tempoMap, autos = c.read(automationsProvider), n = fake.tempoPublishes;
        Set<Object?> clips() => {for (final x in _tempo(c)) (x.info.trackId, x.ticks, x.automation)};
        final placed = clips();
        final did = _h(c).run(RemoveTimeCommand(_m(c), from, to));
        expect(fake.tempoPublishes - n, lessThanOrEqualTo(1));
        same(head(fake, from), before, '$why: before the cut');
        same(tail(fake, from), after, '$why: after the cut');
        if (!did) {
          expect(clips(), placed); // the range held a tempo, nothing else
          continue;
        }
        final edited = fake.tempoMap;
        await _h(c).undo();
        expect(fake.tempoMap, map, reason: why);
        expect(clips(), placed);
        expect(c.read(automationsProvider), autos);
        _h(c).redo();
        expect(fake.tempoMap, edited, reason: why);
        await _h(c).undo();
        expect(fake.tempoMap, map, reason: why);
      }
    });

    test('inserted time holds the tempo and keeps the rest: ${song.key}', () async {
      for (final at in [301, 768, 1100, 1500, 2700]) {
        const len = 500;
        final why = '${song.key}, insert at $at';
        final fake = FakeEngine();
        final c = _container(fake);
        song.value(c);
        final before = head(fake, at), after = tail(fake, at);
        final map = fake.tempoMap;
        final slope = (_at(fake, at) - _at(fake, at - 2)) / 2;
        if (!_h(c).run(InsertTimeCommand(_m(c), at, len))) continue; // nothing after it
        same(head(fake, at), before, '$why: before');
        same(tail(fake, at + len), after, '$why: after');
        expect(_at(fake, at + len) - _at(fake, at), closeTo(len * slope, len * 1.5), reason: '$why: gap');
        await _h(c).undo();
        expect(fake.tempoMap, map, reason: why);
      }
    });
  }

  test('the reviewed ramp stays at 60; no extra clip when nothing changes', () {
    final fake = FakeEngine();
    final c = _container(fake);
    songs['ramp']!(c);
    _h(c).run(RemoveTimeCommand(_m(c), 1152, 2304));
    expect(fake.tempoMap.last.bpm, closeTo(60, 1e-9));
    expect(_tempo(c), hasLength(2));
    final c2 = _container(FakeEngine());
    songs['ramp']!(c2);
    _h(c2).run(RemoveTimeCommand(_m(c2), 400, 700));
    expect(_tempo(c2), hasLength(2)); // the ramp's two pieces
  });

  test('two tempo clips with one start: the same one wins after undo', () async {
    for (final first in [0, 1]) {
      final fake = FakeEngine();
      final c = _container(fake);
      _clip(c, 384, 768, [(0, 100), (768, 100)]);
      _clip(c, 384, 384, [(0, 150), (384, 150)]);
      final map = fake.tempoMap;
      _h(c).run(DeleteClipsCommand([_tempo(c)[first].info.id]));
      await _h(c).undo();
      expect(fake.tempoMap, map);
    }
  });

  test('a stretched clip moved onto a tempo step by removed time reads the new tempo', () async {
    final fake = FakeEngine()..clipLength = 121263;
    final c = _container(fake);
    _p(c).setBpm(95);
    _clip(c, 0, 3072, [(0, 95), (3072, 95)]);
    _clip(c, 3072, 384, [(0, 60), (384, 60)]);
    await _p(c).addFile('/loop 95bpm.wav');
    ClipModel a() => _p(c).allClips.firstWhere((x) => !x.isAutomation);
    final i = a().info;
    _h(c).run(MoveClipCommand(i.id, i.trackId, 0, i.trackId, _p(c).tickFrames(3072)));
    expect(a().info.lengthFrames, closeTo(192000, 1));
    _h(c).run(RemoveTimeCommand(_m(c), 0, 1536));
    expect(a().info.lengthFrames, closeTo(192000, 1));
  });
}

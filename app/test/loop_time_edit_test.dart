import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/playlist_view.dart';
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

/// The loop in whole ticks (as shown on the ruler).
(int, int)? _loop(ProviderContainer c) {
  final l = c.read(projectProvider).loop;
  return l == null ? null : (_p(c).ticksOf(l.start), _p(c).ticksOf(l.end));
}

void _hand(ProviderContainer c, int a, int b) => _p(c).setLoop(_p(c).tickFrames(a), _p(c).tickFrames(b));
void _pair(ProviderContainer c, int a, int b) {
  _m(c).add(a, type: MarkerType.loopStart);
  _m(c).add(b, type: MarkerType.loopEnd);
}

List<int> _ticks(ProviderContainer c) => [for (final m in _m(c).all) m.tick];
InsertTimeCommand _ins(ProviderContainer c, int at, int n) => InsertTimeCommand(_m(c), at, n);
RemoveTimeCommand _rem(ProviderContainer c, int a, int b) => RemoveTimeCommand(_m(c), a, b);

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  setUp(() {
    fake = FakeEngine();
    c = _container(fake);
    c.read(patternsProvider.notifier).paintClip(3, 3840000); // something to move
  });

  /// The engine plays the loop the state shows.
  void sent() {
    final l = c.read(projectProvider).loop;
    if (fake.tempoMap.isNotEmpty) {
      final r = fake.loopRegion;
      expect(r == null || r.end <= r.start ? null : (r.start, r.end), _loop(c));
    } else {
      expect(fake.loop!.enabled ? (fake.loop!.start, fake.loop!.end) : null,
          l == null ? null : (l.start, l.end));
    }
  }

  group('I1 the loop is kept in ticks', () {
    for (final mapped in [false, true]) {
      for (final (a, b) in [(120.0, 140.0), (140.0, 60.0), (130.0, 60.0)]) {
        test('insert, BPM $a -> $b, undo (map: $mapped)', () async {
          _p(c).setBpm(a);
          if (mapped) c.read(automationsProvider.notifier).createTempoClip();
          _hand(c, 384, 768);
          _h(c).run(_ins(c, 384, 384));
          expect(_loop(c), (768, 1152));
          _p(c).setBpm(b);
          expect(c.read(projectProvider).loop, (start: _p(c).tickFrames(768), end: _p(c).tickFrames(1152)));
          sent();
          await _h(c).undo();
          expect(c.read(projectProvider).loop, (start: _p(c).tickFrames(384), end: _p(c).tickFrames(768)));
          sent();
          _h(c).redo();
          expect(c.read(projectProvider).loop, (start: _p(c).tickFrames(768), end: _p(c).tickFrames(1152)));
          sent();
        });
      }
    }

    test('a loop keeps its bars when a tempo map comes and goes', () async {
      _p(c).setBpm(130);
      _hand(c, 384, 768);
      c.read(automationsProvider.notifier).createTempoClip();
      expect(fake.loopRegion, (start: 384, end: 768));
      _p(c).setBpm(60);
      await _h(c).undo();
      expect(c.read(projectProvider).loop, (start: 192000, end: 384000));
      sent();
    });
  });

  group('I2 a loop-marker pair follows the same rules', () {
    final cases = <String, ((int, int), EditCommand Function(ProviderContainer), (int, int)?)>{
      'cut right after it': ((0, 384), (c) => _rem(c, 384, 768), (0, 384)),
      'cut over its end': ((384, 1152), (c) => _rem(c, 768, 1536), (384, 768)),
      'cut over its start': ((384, 1152), (c) => _rem(c, 0, 768), (0, 384)),
      'cut inside it': ((384, 1152), (c) => _rem(c, 480, 576), (384, 1056)),
      'cut all of it': ((384, 1152), (c) => _rem(c, 384, 1152), null),
      'insert at its end': ((384, 768), (c) => _ins(c, 768, 96), (384, 768)),
      'insert at its start': ((384, 768), (c) => _ins(c, 384, 96), (480, 864)),
      'insert inside it': ((384, 768), (c) => _ins(c, 480, 96), (384, 864)),
    };
    for (final e in cases.entries) {
      for (final markers in [false, true]) {
        test('${e.key} (${markers ? 'markers' : 'by hand'})', () async {
          final (loop, cmd, want) = e.value;
          markers ? _pair(c, loop.$1, loop.$2) : _hand(c, loop.$1, loop.$2);
          expect(_h(c).run(cmd(c)), isTrue);
          expect(_loop(c), want);
          if (markers) expect(_ticks(c), want == null ? isEmpty : [want.$1, want.$2]);
          sent();
          await _h(c).undo();
          expect(_loop(c), loop);
          if (markers) expect(_ticks(c), [loop.$1, loop.$2]);
          _h(c).redo();
          expect(_loop(c), want);
          sent();
        });
      }
    }
  });

  test('I3 a loop cleared by hand stays cleared when its markers move', () async {
    _pair(c, 384, 768);
    _p(c).clearLoop();
    _h(c).run(_ins(c, 0, 96));
    expect(_loop(c), isNull);
    expect(_ticks(c), [480, 864]);
    sent();
    await _h(c).undo();
    expect(_loop(c), isNull);
    expect(_ticks(c), [384, 768]);
    _h(c).redo();
    expect(_loop(c), isNull);
    _p(c).setBpm(90);
    expect(_loop(c), isNull);
  });

  group('I4 a hand-set loop survives undo and redo', () {
    test('set between undo and redo', () async {
      _hand(c, 384, 768);
      _h(c).run(_ins(c, 0, 96));
      await _h(c).undo();
      _hand(c, 960, 1152);
      _h(c).redo();
      expect(_loop(c), (960, 1152));
      await _h(c).undo();
      expect(_loop(c), (960, 1152));
      sent();
    });

    test('even when it is set to the very same place', () async {
      _hand(c, 384, 768);
      _h(c).run(_ins(c, 0, 96));
      _hand(c, 480, 864); // where the edit put it, but by hand
      await _h(c).undo();
      expect(_loop(c), (480, 864));
    });

    test('and with loop markers', () async {
      _hand(c, 0, 96);
      _pair(c, 384, 768);
      await _h(c).undo();
      expect(_loop(c), (0, 96));
      _hand(c, 960, 1152);
      _h(c).redo();
      expect(_loop(c), (960, 1152));
      await _h(c).undo();
      expect(_loop(c), (960, 1152));
    });
  });

  test('20 rounds of save and open keep a stretched region', () async {
    fake
      ..clipLength = 2880002 // 60 s; at 90 BPM the engine's buffer is < 1 frame short
      ..floorStretch = true;
    await _p(c).addFile('/loop 120bpm.wav');
    _p(c).setBpm(90);
    ClipModel clip(ProviderContainer c) => _p(c).allClips.firstWhere((x) => !x.isPattern);
    for (final trim in [false, true]) {
      if (trim) _p(c).trimClip(clip(c).info.id, newOffset: 1234567, newLength: 1111111);
      final want = (clip(c).offsetFrames, clip(c).info.lengthFrames);
      var now = c;
      for (var i = 0; i < 20; i++) {
        final doc = ProjectDocument.fromJson(captureDocument(now).toJson());
        now = _container(FakeEngine()
          ..clipLength = 2880002
          ..floorStretch = true);
        await _p(now).loadFrom(doc, {for (final k in doc.samples.keys) k: '/loop 120bpm.wav'});
      }
      expect(clip(now).offsetFrames, closeTo(want.$1, 1));
      expect(clip(now).info.lengthFrames, closeTo(want.$2, 1));
    }
  });

  testWidgets('a slip dragged across a buffer swap keeps its place in the audio', (tester) async {
    _p(c).setBpm(100);
    fake.holdStretch();
    await _p(c).addFile('/loop 120bpm.wav'); // 96000 frames until the stretch lands: 115200
    final id = _p(c).allClips.firstWhere((x) => !x.isPattern).info.id;
    _p(c).trimClip(id, newOffset: 48000, newLength: 48000);
    c.read(playlistViewProvider.notifier)
      ..setTool(PlaylistTool.slip)
      ..setSnap(Snap.none);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    final g = await tester.startGesture(tester.getCenter(find.byKey(ValueKey('clip$id'))),
        kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(5, 0));
    await g.moveBy(const Offset(11, 0)); // 16 px = half a beat = 14400 frames
    await tester.pump();
    fake.finishStretch();
    _p(c).tick();
    await tester.pump();
    await g.up();
    await tester.pump();
    final x = _p(c).clipById(id)!;
    expect(x.bufferFrames, 115200);
    expect(x.offsetFrames, closeTo((48000 - 14400) * 1.2, 2));
    await _h(c).undo();
    expect(_p(c).clipById(id)!.offsetFrames, closeTo(57600, 1));
    await tester.pump(const Duration(seconds: 1));
  });
}

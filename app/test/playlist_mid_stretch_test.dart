import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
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
    windowTitleProvider.overrideWithValue((_) {}),
  ]);
  addTearDown(c.dispose);
  return c;
}

History _h(ProviderContainer c) => c.read(historyProvider.notifier);
ProjectState _p(ProviderContainer c) => c.read(projectProvider.notifier);
Markers _m(ProviderContainer c) => c.read(markersProvider.notifier);
List<ClipModel> _audio(ProviderContainer c) =>
    [for (final x in _p(c).allClips) if (!x.isPattern && !x.isAutomation) x];

/// Saved (offset, length) of the audio clips.
List<(int, int)> _saved(ProviderContainer c) => [
      for (final t in ProjectDocument.fromJson(captureDocument(c).toJson()).tracks)
        for (final x in t.clips)
          if (!x.isPattern && !x.isAutomation) (x.offset, x.length),
    ];

void _close(List<(int, int)> got, List<(int, int)> want) {
  expect(got, hasLength(want.length));
  for (var i = 0; i < want.length; i++) {
    expect(got[i].$1, closeTo(want[i].$1, 1), reason: '$got != $want');
    expect(got[i].$2, closeTo(want[i].$2, 1), reason: '$got != $want');
  }
}

void main() {
  group('regions while a stretch job runs', () {
    // 96000 source frames at 120 BPM; project 100: 115200 stretched.
    Future<(FakeEngine, ProviderContainer, int)> loop() async {
      final fake = FakeEngine();
      final c = _container(fake);
      _p(c).setBpm(100);
      fake.holdStretch();
      await _p(c).addFile('/loop 120bpm.wav');
      return (fake, c, _audio(c).single.info.id);
    }

    test('save before the first stretch lands = save after it', () async {
      final (fake, c, id) = await loop();
      expect(_audio(c).single.bufferFrames, 96000);
      _p(c).trimClip(id, newOffset: 24000, newLength: 48000);
      _close(_saved(c), [(28800, 57600)]);
      fake.finishStretch(); // swapped, not polled yet
      _close(_saved(c), [(28800, 57600)]);
      _p(c).tick();
      expect(_audio(c).single.bufferFrames, 115200);
      _close(_saved(c), [(28800, 57600)]);
      // Opened again, also with its stretch still pending.
      final doc = captureDocument(c);
      final f2 = FakeEngine()..holdStretch();
      final c2 = _container(f2);
      await _p(c2).loadFrom(doc, {for (final k in doc.samples.keys) k: '/loop 120bpm.wav'});
      _close([(_audio(c2).single.offsetFrames, _audio(c2).single.info.lengthFrames)], [(24000, 48000)]);
      _close(_saved(c2), [(28800, 57600)]);
    });

    test('save after a BPM change, with the buffer of the old BPM', () async {
      final (fake, c, id) = await loop();
      fake.finishStretch();
      _p(c).tick();
      _p(c).trimClip(id, newOffset: 28800, newLength: 57600);
      fake.holdStretch();
      _p(c).setBpm(60);
      expect(_audio(c).single.bufferFrames, 115200);
      _close(_saved(c), [(48000, 96000)]); // at 60 BPM
      fake.finishStretch();
      _p(c).tick();
      _close(_saved(c), [(48000, 96000)]);
    });

    test('save under a tempo map, clip moved into another tempo', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      await _p(c).addFile('/loop 120bpm.wav');
      final autos = c.read(automationsProvider.notifier)..createTempoClip();
      autos.setPoints(c.read(automationsProvider).last.id, [
        AutoPoint(0, tempoNorm(120), type: CurveType.hold),
        AutoPoint(1152, tempoNorm(60), type: CurveType.hold),
        AutoPoint(1536, tempoNorm(60)),
      ]);
      final a = _audio(c).single.info;
      _p(c).trimClip(a.id, newOffset: 24000, newLength: 48000);
      fake.holdStretch();
      _h(c).run(MoveClipCommand(a.id, a.trackId, 0, a.trackId, 288000));
      _close(_saved(c), [(24000, 48000)]);
      fake.finishStretch();
      _p(c).tick();
      expect(_audio(c).single.info.lengthFrames, 96000);
      _close(_saved(c), [(24000, 48000)]);
    });

    test('undo snapshots taken before the swap restore the same audio after it', () async {
      final edits = <String, EditCommand Function(ClipModel)>{
        'trim': (x) => TrimClipCommand(
            x.info.id, (start: 0, offset: 24000, length: 48000), (start: 0, offset: 30000, length: 12000)),
        'slice': (x) => SliceClipCommand(x.info.id, 12000),
        'delete': (x) => DeleteClipsCommand([x.info.id]),
      };
      for (final e in edits.entries) {
        for (final polled in [true, false]) {
          final (fake, c, id) = await loop();
          _p(c).trimClip(id, newOffset: 24000, newLength: 48000);
          expect(_h(c).run(e.value(_audio(c).single)), isTrue, reason: e.key);
          fake.finishStretch();
          if (polled) _p(c).tick();
          await _h(c).undo();
          _p(c).tick();
          final r = fake.clipRegion(_audio(c).single.info.id)!;
          _close([(r.offset, r.length)], [(28800, 57600)]);
          _close(_saved(c), [(28800, 57600)]);
        }
      }
    });

    test('an edit right after an unpolled swap uses the new buffer', () async {
      final (fake, c, id) = await loop();
      final x = _audio(c).single;
      fake.finishStretch();
      _h(c).run(TrimClipCommand(
          id, (start: 0, offset: 0, length: x.info.lengthFrames), (start: 0, offset: 24000, length: 48000)));
      final r = fake.clipRegion(id)!;
      _close([(r.offset, r.length)], [(28800, 57600)]);
      _h(c).run(SliceClipCommand(id, 28800));
      _close([for (final y in _audio(c)) (y.offsetFrames, y.info.lengthFrames)], [(28800, 28800), (57600, 28800)]);
    });

    test('an audio edit (new file) and its undo keep the region', () async {
      final (fake, c, id) = await loop();
      fake.finishStretch();
      _p(c).tick();
      _p(c).trimClip(id, newOffset: 28800, newLength: 57600);
      final before = _audio(c).single;
      fake.holdStretch(); // the new decode starts unstretched
      expect(await _p(c).repointClip(id, '/edit.wav'), greaterThan(0));
      _close(_saved(c), [(28800, 57600)]);
      _h(c).run(RepointClipCommand(id, before, '/edit.wav'));
      await _h(c).undo();
      _close(_saved(c), [(28800, 57600)]);
      fake.finishStretch();
      _p(c).tick();
      final r = fake.clipRegion(_audio(c).single.info.id)!;
      _close([(r.offset, r.length)], [(28800, 57600)]);
    });
  });

  group('loop region in undo', () {
    ({int start, int end})? loopOf(ProviderContainer c) => c.read(projectProvider).loop;

    test('undoing a loop-marker pair restores the loop set by hand', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      _p(c).setLoop(1000, 50000);
      final m = _m(c);
      m.add(384, type: MarkerType.loopStart);
      expect(loopOf(c), (start: 1000, end: 50000));
      m.add(768, type: MarkerType.loopEnd);
      expect(loopOf(c), (start: 96000, end: 192000));
      await _h(c).undo();
      expect(loopOf(c), (start: 1000, end: 50000));
      expect(fake.loop, (start: 1000, end: 50000, enabled: true));
      _h(c).redo();
      expect(loopOf(c), (start: 96000, end: 192000));
      // A loop set by hand since then is the user's: undo leaves it.
      _p(c).setLoop(0, 24000);
      await _h(c).undo();
      expect(loopOf(c), (start: 0, end: 24000));
    });

    test('a pair with no loop before: undo clears it', () async {
      final c = _container(FakeEngine());
      _m(c).add(384, type: MarkerType.loopStart);
      _m(c).add(768, type: MarkerType.loopEnd);
      await _h(c).undo();
      expect(loopOf(c), isNull);
    });

    for (final mapped in [false, true]) {
      test('insert / remove time move the loop with the song; undo restores (map: $mapped)', () async {
        final fake = FakeEngine();
        final c = _container(fake);
        c.read(patternsProvider.notifier).paintClip(1, 384000);
        if (mapped) {
          c.read(automationsProvider.notifier).createTempoClip();
        }
        _p(c).setLoop(96000, 192000);
        Object? played() => mapped ? fake.loopRegion : fake.loop;
        final engineLoop = played();
        final d = _h(c).depth;
        _h(c).run(InsertTimeCommand(_m(c), 384, 384));
        expect(loopOf(c), (start: 192000, end: 288000));
        await _h(c).undo();
        expect((loopOf(c), _h(c).depth), ((start: 96000, end: 192000), d));
        expect(played(), engineLoop);
        _h(c).run(RemoveTimeCommand(_m(c), 384, 768)); // the selection itself
        expect(loopOf(c), isNull);
        await _h(c).undo();
        expect(loopOf(c), (start: 96000, end: 192000));
        expect(played(), engineLoop);
        _h(c).run(RemoveTimeCommand(_m(c), 0, 576)); // half of it
        expect(loopOf(c), (start: 0, end: 48000));
        await _h(c).undo();
        expect(loopOf(c), (start: 96000, end: 192000));
        _h(c).redo();
        expect(loopOf(c), (start: 0, end: 48000));
      });
    }
  });

  testWidgets('dragging a clip on a locked track shows the lock hint', (tester) async {
    final c = _container(FakeEngine());
    c.read(patternsProvider.notifier).paintClip(0, 0);
    final clip = _p(c).allClips.single.info;
    _h(c).run(SetTrackPropsCommand(clip.trackId, 'Lock', locked: true));
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    c.read(hintProvider.notifier).clear();
    await tester.dragFrom(tester.getCenter(find.byKey(ValueKey('clip${clip.id}'))), const Offset(100, 0),
        kind: PointerDeviceKind.touch);
    expect(c.read(hintProvider), contains('travada'));
    await tester.pumpAndSettle(const Duration(seconds: 1));
  });
}

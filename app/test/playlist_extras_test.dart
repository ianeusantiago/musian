import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/playlist_view.dart';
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

Markers _m(ProviderContainer c) => c.read(markersProvider.notifier);
History _h(ProviderContainer c) => c.read(historyProvider.notifier);
ProjectState _p(ProviderContainer c) => c.read(projectProvider.notifier);
Automations _a(ProviderContainer c) => c.read(automationsProvider.notifier);
List<ClipModel> _clips(ProviderContainer c) => [for (final t in c.read(projectProvider).tracks) ...t.clips];

/// Tempo clip with a flat [bpm] from tick 0 over 4 bars; its automation id.
int _tempo(ProviderContainer c, {double bpm = 60, double? to}) {
  _a(c).createTempoClip();
  final id = c.read(automationsProvider).firstWhere((a) => a.target.kind == kAutoTempo).id;
  _a(c).setPoints(id, [AutoPoint(0, tempoNorm(bpm)), AutoPoint(1536, tempoNorm(to ?? bpm))]);
  return id;
}

void main() {
  group('markers', () {
    test('add / rename / type / delete, each one undo step; jump seeks', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      final id = _m(c).add(384)!;
      expect(c.read(markersProvider).single.tick, 384);
      expect(c.read(markersProvider).single.name, 'Marcador 1');
      expect(_h(c).depth, 1);
      expect(_m(c).rename(id, 'Refrão'), isTrue);
      expect(c.read(markersProvider).single.name, 'Refrão');
      expect(_m(c).setType(id, MarkerType.timeSig, num: 7, den: 8), isTrue);
      expect(c.read(markersProvider).single.type, MarkerType.timeSig);
      expect(_h(c).depth, 3);
      _m(c).jump(id);
      expect(fake.pos, 96000); // bar 2 at 120 BPM
      expect(_m(c).delete(id), isTrue);
      expect(c.read(markersProvider), isEmpty);
      await _h(c).undo();
      expect(c.read(markersProvider).single.name, 'Refrão');
      await _h(c).undo();
      expect(c.read(markersProvider).single.type, MarkerType.section);
      await _h(c).undo();
      await _h(c).undo();
      expect(c.read(markersProvider), isEmpty);
    });

    test('Alt+T adds a marker at the playhead', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      _p(c).seek(48000); // 2 beats
      expect(_m(c).addAtPlayhead(), isNotNull);
      expect(c.read(markersProvider).single.tick, 192);
    });

    test('signature markers publish to the engine and drive the bar map', () {
      final fake = FakeEngine();
      final c = _container(fake);
      final a = _m(c).add(0)!;
      _m(c).setType(a, MarkerType.timeSig, num: 7, den: 8);
      final b = _m(c).add(336 * 2)!; // after two 7/8 bars
      _m(c).setType(b, MarkerType.timeSig, num: 4, den: 4);
      expect(fake.timeSigs, [(tick: 0, num: 7, den: 8), (tick: 672, num: 4, den: 4)]);
      final bars = _m(c).bars;
      expect(bars.barAt(0), 0);
      expect(bars.barAt(335), 0);
      expect(bars.barAt(336), 1);
      expect(bars.barAt(672), 2);
      expect(bars.barAt(672 + 384), 3);
      expect(bars.barStart(3), 1056);
      expect(bars.beatTicksAt(100), 48);
      expect(bars.beatTicksAt(700), 96);
      // Snap to bar follows the bar map (frames at 120 BPM: 250 per tick).
      expect(snapFrame(320 * 250, Snap.bar, 120, 48000, bars: bars), 336 * 250);
      expect(snapFrame(320 * 250, Snap.bar, 120, 48000), 384 * 250);
    });

    test('default 4/4 bar map; no signature marker sends nothing extra', () {
      final fake = FakeEngine();
      final c = _container(fake);
      expect(_m(c).bars.barAt(384 * 3), 3);
      _m(c).add(0);
      expect(fake.timeSigs, isEmpty);
    });

    test('loop start / end markers set the loop region', () {
      final fake = FakeEngine();
      final c = _container(fake);
      final s = _m(c).add(384)!;
      final e = _m(c).add(768)!;
      _m(c).setType(s, MarkerType.loopStart);
      _m(c).setType(e, MarkerType.loopEnd);
      expect(c.read(projectProvider).loop, (start: 96000, end: 192000));
      expect(fake.loop?.enabled, isTrue);
    });

    test('document round trip; old document has no markers', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      final a = _m(c).add(384, name: 'Verso')!;
      _m(c).setType(a, MarkerType.timeSig, num: 3, den: 4);
      _m(c).add(768, name: 'Refrão');
      final doc = ProjectDocument.fromJson(captureDocument(c).toJson());
      expect(doc.markers.length, 2);
      final c2 = _container(FakeEngine());
      await c2.read(projectFileProvider.notifier).replayForTest(doc, const {});
      final l = c2.read(markersProvider);
      expect([for (final m in l) (m.tick, m.name, m.type, m.num, m.den)], [
        (384, 'Verso', MarkerType.timeSig, 3, 4),
        (768, 'Refrão', MarkerType.section, 4, 4),
      ]);
      final old = ProjectDocument.fromJson({'format': kProjectFormat, 'version': 1});
      expect(old.markers, isEmpty);
    });
  });

  group('tempo automation', () {
    test('Automatizar tempo makes a tempo clip; its points become the tempo map', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      expect(_a(c).createTempoClip(), isNotNull);
      final a = c.read(automationsProvider).single;
      expect(a.target, const AutoTarget(kAutoTempo));
      expect(_clips(c).single.isAutomation, isTrue);
      expect(fake.tempoMap, [(tick: 0.0, bpm: 120.0, curve: 0), (tick: 1536.0, bpm: 120.0, curve: 1)]);
      final pubs = fake.tempoPublishes;
      _a(c).setPoints(a.id, [AutoPoint(0, tempoNorm(120)), AutoPoint(1536, tempoNorm(60))]);
      expect(fake.tempoPublishes, pubs + 1); // one publish per edit
      expect(fake.tempoMap, [(tick: 0.0, bpm: 120.0, curve: 0), (tick: 1536.0, bpm: 60.0, curve: 1)]);
      await _h(c).undo();
      expect(fake.tempoMap.last.bpm, 120);
      await _h(c).undo();
      expect(fake.tempoMap, isEmpty);
      expect(tempoOf(0), 10);
      expect(tempoOf(1), 522);
    });

    test('seek and the position readout go through the tempo map', () {
      final fake = FakeEngine();
      final c = _container(fake);
      _tempo(c, bpm: 60);
      _p(c).seek(24000); // one beat on the 120 BPM grid
      expect(fake.pos, 48000); // one beat at 60 BPM
      expect(c.read(projectProvider).positionFrames, 24000);
      expect(c.read(projectProvider).positionRealFrames, 48000);
      fake.pos = 96000;
      _p(c).tick();
      expect(c.read(projectProvider).positionFrames, 48000);
      expect(c.read(projectProvider).positionRealFrames, 96000);
    });

    test('clips are placed in ticks; loop region in ticks under a map', () {
      final fake = FakeEngine();
      final c = _container(fake);
      _tempo(c, bpm: 90);
      c.read(patternsProvider.notifier).paintClip(1, 96000);
      final pc = _clips(c).firstWhere((x) => x.isPattern);
      expect(fake.placed[pc.info.id]?.start, 384);
      expect(fake.placed[pc.info.id]?.length, 384);
      _p(c).setLoop(96000, 192000);
      expect(fake.loopRegion, (start: 384, end: 768));
    });

    test('a tempo clip survives the document round trip', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      _tempo(c, bpm: 100, to: 140);
      final doc = ProjectDocument.fromJson(captureDocument(c).toJson());
      final f2 = FakeEngine();
      final c2 = _container(f2);
      await c2.read(projectFileProvider.notifier).replayForTest(doc, const {});
      expect(f2.tempoMap.first.bpm, closeTo(100, 1e-6));
      expect(f2.tempoMap.last.bpm, closeTo(140, 1e-6));
    });
  });

  testWidgets('right-click on the BPM offers Automatizar tempo', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    await tester.tap(find.byKey(const Key('bpm')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('automateTempo')));
    await tester.pumpAndSettle();
    expect(c.read(automationsProvider).single.target.kind, kAutoTempo);
    expect(fake.tempoMap, isNotEmpty);
  });

  group('track tools', () {
    TrackModel tr(ProviderContainer c, int i) => c.read(projectProvider).tracks[i];

    test('color / lock / group / collapse are one undo step each', () async {
      final c = _container(FakeEngine());
      _p(c).ensureTrack(2);
      final t0 = tr(c, 0).id, t1 = tr(c, 1).id;
      expect(_h(c).run(SetTrackPropsCommand(t0, 'Track color', colorIndex: 3)), isTrue);
      expect(tr(c, 0).colorIndex, 3);
      expect(_h(c).run(SetTrackPropsCommand(t0, 'Lock track', locked: true)), isTrue);
      expect(tr(c, 0).locked, isTrue);
      expect(_h(c).run(groupWithAbove(c.read(projectProvider), t1)!), isTrue);
      expect(tr(c, 1).group, t0);
      expect(_h(c).run(SetTrackPropsCommand(t0, 'Collapse group', collapsed: true)), isTrue);
      expect(tr(c, 0).collapsed, isTrue);
      expect(_h(c).depth, 4);
      await _h(c).undo();
      await _h(c).undo();
      expect((tr(c, 0).collapsed, tr(c, 1).group), (false, 0));
      await _h(c).undo();
      await _h(c).undo();
      expect((tr(c, 0).colorIndex, tr(c, 0).locked), (0, false));
      // Same value: rejected, nothing recorded.
      expect(_h(c).run(SetTrackPropsCommand(t0, 'Lock track', locked: false)), isFalse);
    });

    test('document round trip keeps track props (group remapped); old files default', () async {
      final c = _container(FakeEngine());
      _p(c).ensureTrack(1);
      final t0 = tr(c, 0).id, t1 = tr(c, 1).id;
      _h(c).run(SetTrackPropsCommand(t0, 'x', colorIndex: 2, collapsed: true, locked: true));
      _h(c).run(SetTrackPropsCommand(t1, 'x', group: t0));
      final doc = ProjectDocument.fromJson(captureDocument(c).toJson());
      final f2 = FakeEngine()..addTrack(); // different engine ids on load
      final c2 = _container(f2);
      await c2.read(projectFileProvider.notifier).replayForTest(doc, const {});
      final a = tr(c2, 0), b = tr(c2, 1);
      expect((a.colorIndex, a.locked, a.collapsed), (2, true, true));
      expect(b.group, a.id);
      final old = TrackDoc.fromJson({'id': 1, 'name': 'T'});
      expect((old.locked, old.group, old.collapsed), (false, 0, false));
    });

    Future<void> pump(WidgetTester tester, ProviderContainer c) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
      await tester.pump();
    }

    testWidgets('a locked track rejects drag / delete / paint but still plays', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      c.read(patternsProvider.notifier).paintClip(0, 0);
      final id = _clips(c).single.info.id;
      _h(c).run(SetTrackPropsCommand(tr(c, 0).id, 'Lock track', locked: true));
      await pump(tester, c);
      final depth = _h(c).depth;
      final at = tester.getCenter(find.byKey(ValueKey('clip$id')));
      await tester.dragFrom(at, const Offset(200, 0));
      await tester.pump();
      expect(_clips(c).single.ticks!.start, 0);
      c.read(playlistViewProvider.notifier).setTool(PlaylistTool.delete);
      await tester.pump();
      await tester.tapAt(at);
      await tester.pump();
      expect(_clips(c), hasLength(1));
      c.read(playlistViewProvider.notifier).setTool(PlaylistTool.draw);
      await tester.pump();
      await tester.tapAt(at + const Offset(300, 0)); // empty part of the locked lane
      await tester.pump();
      expect(_clips(c), hasLength(1));
      expect(_h(c).depth, depth);
      expect(fake.clips.containsKey(id), isTrue);
      expect(fake.mutes[id] ?? false, isFalse);
    });

    testWidgets('a collapsed group hides its tracks; their clips keep playing', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      c.read(patternsProvider.notifier).paintClip(1, 0);
      final id = _clips(c).single.info.id;
      final t0 = tr(c, 0).id;
      _h(c).run(groupWithAbove(c.read(projectProvider), tr(c, 1).id)!);
      await pump(tester, c);
      expect(find.byKey(ValueKey('clip$id')), findsOneWidget);
      _h(c).run(SetTrackPropsCommand(t0, 'Collapse group', collapsed: true));
      await tester.pump();
      expect(find.byKey(ValueKey('clip$id')), findsNothing);
      expect(find.byKey(const Key('trackName1')), findsNothing);
      expect(fake.clips.containsKey(id), isTrue);
      expect(fake.mutes[id] ?? false, isFalse);
    });

    testWidgets('track menu: right-click the name, lock it', (tester) async {
      final c = _container(FakeEngine());
      _p(c).ensureTrack(0);
      await pump(tester, c);
      await tester.tap(find.byKey(const Key('trackName0')), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('trackMenuLock')));
      await tester.pumpAndSettle();
      expect(tr(c, 0).locked, isTrue);
      expect(find.byKey(const Key('trackLocked0')), findsOneWidget);
    });
  });

  group('clip tools', () {
    Future<void> pump(WidgetTester tester, ProviderContainer c) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
      await tester.pump();
    }

    testWidgets('Paint drags a run of clips, one undo step', (tester) async {
      final c = _container(FakeEngine());
      await pump(tester, c);
      c.read(playlistViewProvider.notifier).setTool(PlaylistTool.paint);
      await tester.pump();
      final o = tester.getTopLeft(find.byKey(const Key('paintRunArea')));
      // 32 px per beat: one bar (the pattern) = 128 px; drag over 2.5 bars.
      await tester.dragFrom(o + const Offset(4, 20), const Offset(316, 0));
      await tester.pump();
      final starts = [for (final x in _clips(c)) x.ticks!.start]..sort();
      expect(starts, [0, 384, 768]);
      expect(_h(c).depth, 1);
      await _h(c).undo();
      expect(_clips(c), isEmpty);
    });

    testWidgets('Slip moves the content inside the clip, one undo step', (tester) async {
      final c = _container(FakeEngine());
      c.read(patternsProvider.notifier).paintClip(0, 0);
      final id = _clips(c).single.info.id;
      await pump(tester, c);
      c.read(playlistViewProvider.notifier).setTool(PlaylistTool.slip);
      await tester.pump();
      await tester.dragFrom(tester.getCenter(find.byKey(ValueKey('clip$id'))), const Offset(-40, 0));
      await tester.pump();
      final t = _clips(c).single.ticks!;
      expect((t.start, t.length, t.offset), (0, 384, 96)); // snapped to the beat
      await _h(c).undo();
      expect(_clips(c).single.ticks!.offset, 0);
      _h(c).run(SetTrackPropsCommand(c.read(projectProvider).tracks[0].id, 'Lock', locked: true));
      await tester.pump();
      await tester.dragFrom(tester.getCenter(find.byKey(ValueKey('clip$id'))), const Offset(-40, 0));
      await tester.pump();
      expect(_clips(c).single.ticks!.offset, 0);
    });

    test('Make unique is one undo step', () async {
      final c = _container(FakeEngine());
      final pats = c.read(patternsProvider.notifier);
      pats.paintClip(0, 0);
      pats.paintClip(0, 96000);
      final id = _clips(c).first.info.id;
      final depth = _h(c).depth;
      expect(pats.makeUnique(id), isTrue);
      expect(_h(c).depth, depth + 1);
      expect(_clips(c).map((x) => x.pattern).toSet(), hasLength(2));
      await _h(c).undo();
      expect(_clips(c).map((x) => x.pattern).toSet(), hasLength(1));
    });
  });

  group('insert / remove time', () {
    // Lane 0: pattern clips (1 bar) at bars 0, 1, 3; lane 1: a tempo ramp
    // 120 -> 60 over 4 bars; markers at ticks 576 and 1200.
    ProviderContainer song(FakeEngine fake) {
      final c = _container(fake);
      final pats = c.read(patternsProvider.notifier);
      for (final f in [0, 96000, 288000]) {
        pats.paintClip(0, f);
      }
      _tempo(c, bpm: 120, to: 60);
      _m(c).add(576, name: 'A');
      _m(c).add(1200, name: 'B');
      return c;
    }

    List<(int, int, int, int)> layout(ProviderContainer c) => [
          for (var i = 0; i < c.read(projectProvider).tracks.length; i++)
            for (final x in c.read(projectProvider).tracks[i].clips)
              (i, x.ticks!.start, x.ticks!.length, x.ticks!.offset),
        ]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);

    test('Ctrl+Delete range: clips cut / shortened / shifted, marker removed, tempo shifted; undo exact', () async {
      final fake = FakeEngine();
      final c = song(fake);
      final before = layout(c);
      final mapBefore = fake.tempoMap;
      final depth = _h(c).depth;
      expect(_h(c).run(RemoveTimeCommand(_m(c), 192, 768)), isTrue);
      expect(_h(c).depth, depth + 1);
      expect(layout(c), [
        (0, 0, 192, 0), // half a clip: shortened
        (0, 576, 384, 0), // after the range: shifted left
        (1, 0, 192, 0), // tempo clip: cut around the range
        (1, 192, 768, 768),
      ]);
      expect([for (final m in c.read(markersProvider)) (m.name, m.tick)], [('B', 624)]);
      expect(fake.tempoMap, [
        (tick: 0.0, bpm: 120.0, curve: 0),
        (tick: 192.0, bpm: 112.5, curve: 1),
        (tick: 192.0, bpm: 90.0, curve: 0),
        (tick: 960.0, bpm: 60.0, curve: 1),
      ]);
      await _h(c).undo();
      expect(layout(c), before);
      expect([for (final m in c.read(markersProvider)) m.tick], [576, 1200]);
      expect(fake.tempoMap, mapBefore);
    });

    test('Ctrl+Insert: clips split at the point, the rest shifted right; markers follow', () async {
      final fake = FakeEngine();
      final c = song(fake);
      final before = layout(c);
      expect(_h(c).run(InsertTimeCommand(_m(c), 192, 96)), isTrue);
      expect(layout(c), [
        (0, 0, 192, 0),
        (0, 288, 192, 192),
        (0, 480, 384, 0),
        (0, 1248, 384, 0),
        (1, 0, 192, 0),
        (1, 288, 1344, 192),
      ]);
      expect([for (final m in c.read(markersProvider)) m.tick], [672, 1296]);
      await _h(c).undo();
      expect(layout(c), before);
    });

    testWidgets('Ctrl+drag on the ruler selects, Ctrl+Delete removes it (Playlist focus)', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      c.read(patternsProvider.notifier).paintClip(0, 192000); // bar 2
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
      await tester.pump();
      final r = tester.getTopLeft(find.byKey(const Key('ruler')));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.dragFrom(r + const Offset(1, 10), const Offset(128, 0)); // bar 1
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(c.read(projectProvider).loop, (start: 0, end: 96000));
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(_clips(c).single.ticks!.start, 384);
    });
  });

  group('playlist shortcuts', () {
    testWidgets('Alt+T with Playlist focus adds a marker; B / S pick Paint / Slip', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f5); // focus the Playlist
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(c.read(markersProvider).length, 1);
      expect(find.byKey(Key('marker${c.read(markersProvider).single.id}')), findsOneWidget);
      // Alt+T did not pick the mute tool.
      expect(c.read(playlistViewProvider).tool, PlaylistTool.draw);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.pump();
      expect(c.read(playlistViewProvider).tool, PlaylistTool.paint);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.pump();
      expect(c.read(playlistViewProvider).tool, PlaylistTool.slip);
    });
  });
}

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';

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

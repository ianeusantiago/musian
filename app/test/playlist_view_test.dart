import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/playlist/playlist.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(
      overrides: [
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(() async => '/a.wav'),
      ],
    );

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Offset _rulerAt(WidgetTester tester, double beats, {double ppb = 32}) =>
    tester.getTopLeft(find.byKey(const Key('ruler'))) + Offset(beats * ppb, 10);

void main() {
  test('snapFrame rounds to nearest at 120 BPM / 48k', () {
    expect(framesPerTick(120, 48000), 250);
    expect(snapFrame(23999, Snap.beat, 120, 48000), 24000);
    expect(snapFrame(11999, Snap.beat, 120, 48000), 0);
    expect(snapFrame(12001, Snap.beat, 120, 48000), 24000);
    expect(snapFrame(95000, Snap.bar, 120, 48000), 96000);
    expect(snapFrame(7000, Snap.step, 120, 48000), 6000);
    expect(snapFrame(12345, Snap.none, 120, 48000), 12345);
    expect(Snap.step.ticks, 24);
    expect(Snap.beat.ticks, 96);
    expect(Snap.bar.ticks, 384);
    expect(Snap.none.ticks, 1);
  });

  test('frame/px conversion round-trips', () {
    expect(frameToPx(24000, 32, 120, 48000), 32);
    expect(pxToFrame(64, 32, 120, 48000), 48000);
  });

  test('view defaults and zoom clamps to 8..256', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(playlistViewProvider.notifier);
    expect(c.read(playlistViewProvider).snap, Snap.beat);
    expect(c.read(playlistViewProvider).pxPerBeat, 32);
    expect(c.read(playlistViewProvider).tool, PlaylistTool.draw);
    n.zoomAt(100, 0);
    expect(c.read(playlistViewProvider).pxPerBeat, 256);
    n.zoomAt(0.0001, 0);
    expect(c.read(playlistViewProvider).pxPerBeat, 8);
  });

  test('zoomAt keeps the anchor frame under the mouse', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(playlistViewProvider.notifier);
    n.setScroll(50);
    const anchor = 100.0;
    final before = pxToFrame(50 + anchor, 32, 120, 48000);
    n.zoomAt(2, anchor);
    final v = c.read(playlistViewProvider);
    expect(v.pxPerBeat, 64);
    final after = pxToFrame(v.scrollPx + anchor, v.pxPerBeat, 120, 48000);
    expect((after - before).abs(), lessThan(5));
  });

  test('selection add / replace / clear', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(playlistViewProvider.notifier);
    n.select({1});
    n.select({2}, add: true);
    expect(c.read(playlistViewProvider).selection, {1, 2});
    n.select({3});
    expect(c.read(playlistViewProvider).selection, {3});
    n.clearSelection();
    expect(c.read(playlistViewProvider).selection, isEmpty);
  });

  testWidgets('keys P/E/C/D/T set the tool', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    final keys = {
      LogicalKeyboardKey.keyE: PlaylistTool.select,
      LogicalKeyboardKey.keyC: PlaylistTool.slice,
      LogicalKeyboardKey.keyD: PlaylistTool.delete,
      LogicalKeyboardKey.keyT: PlaylistTool.mute,
      LogicalKeyboardKey.keyP: PlaylistTool.draw,
    };
    for (final e in keys.entries) {
      await tester.sendKeyEvent(e.key);
      await tester.pump();
      expect(c.read(playlistViewProvider).tool, e.value);
    }
  });

  testWidgets('tool strip: buttons set the tool, Zoom disabled', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.tap(find.byKey(const Key('tool-slice')));
    await tester.pump();
    expect(c.read(playlistViewProvider).tool, PlaylistTool.slice);
    await tester.tap(find.byKey(const Key('tool-zoom')));
    await tester.pump();
    expect(c.read(playlistViewProvider).tool, PlaylistTool.slice);
    await tester.tap(find.byKey(const Key('tool-paint')));
    await tester.pump();
    expect(c.read(playlistViewProvider).tool, PlaylistTool.paint);
    await tester.tap(find.byKey(const Key('tool-slip')));
    await tester.pump();
    expect(c.read(playlistViewProvider).tool, PlaylistTool.slip);
  });

  testWidgets('snap menu changes snap', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.tap(find.byKey(const Key('snapMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compasso').last);
    await tester.pumpAndSettle();
    expect(c.read(playlistViewProvider).snap, Snap.bar);
  });

  testWidgets('ruler click at bar 3 seeks to 2 bars', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    final g = await tester.startGesture(_rulerAt(tester, 8), kind: PointerDeviceKind.mouse);
    await g.up();
    await tester.pump();
    expect(fake.pos, 192000);
    expect(c.read(projectProvider).positionFrames, 192000);
  });

  testWidgets('Ctrl+drag on ruler sets loop, right-click clears it', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final g = await tester.startGesture(_rulerAt(tester, 4), kind: PointerDeviceKind.mouse);
    await g.moveTo(_rulerAt(tester, 8));
    await g.moveTo(_rulerAt(tester, 12));
    await g.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(fake.loop, (start: 96000, end: 288000, enabled: true));
    expect(c.read(projectProvider).loop, (start: 96000, end: 288000));
    final r = await tester.startGesture(_rulerAt(tester, 6),
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await r.up();
    await tester.pump();
    expect(c.read(projectProvider).loop, isNull);
    expect(fake.loop!.enabled, isFalse);
  });

  testWidgets('Ctrl+wheel zooms; plain wheel does not', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    final at = _rulerAt(tester, 8);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(at));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(c.read(playlistViewProvider).pxPerBeat, greaterThan(32));
    final z = c.read(playlistViewProvider).pxPerBeat;
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    await tester.pump();
    expect(c.read(playlistViewProvider).pxPerBeat, z);
  });

  testWidgets('Alt+click on ruler seeks unsnapped', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    final g = await tester.startGesture(_rulerAt(tester, 8) + const Offset(5, 0),
        kind: PointerDeviceKind.mouse);
    await g.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(fake.pos, isNot(192000));
    expect(fake.pos, closeTo(192000 + 5 / 32 * 24000, 1));
  });

  Future<void> pumpSmall(WidgetTester tester, ProviderContainer c) async {
    tester.view.physicalSize = const Size(1440, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    c.read(playlistViewProvider.notifier).zoomAt(8, 0); // 256 px/beat: wide
    await tester.pump();
    await tester.pump();
  }

  double vOffset(WidgetTester t) => t
      .state<ScrollableState>(find
          .descendant(of: find.byType(Playlist), matching: find.byType(Scrollable))
          .evaluate()
          .map((e) => find.byElementPredicate((x) => x == e))
          .firstWhere((f) => t.state<ScrollableState>(f).position.axis == Axis.vertical))
      .position
      .pixels;

  testWidgets('plain wheel scrolls vertically, Shift+wheel horizontally', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await pumpSmall(tester, c);
    final at = _rulerAt(tester, 4, ppb: 256);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(at));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 60)));
    await tester.pump();
    expect(c.read(playlistViewProvider).scrollPx, 0);
    expect(vOffset(tester), greaterThan(0));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 60)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(c.read(playlistViewProvider).scrollPx, 60);
  });

  testWidgets('trackpad pan scrolls both axes', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await pumpSmall(tester, c);
    final at = _rulerAt(tester, 4, ppb: 256);
    final pad = TestPointer(2, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(pad.panZoomStart(at));
    await tester.sendEventToBinding(pad.panZoomUpdate(at, pan: const Offset(-40, -30)));
    await tester.sendEventToBinding(pad.panZoomEnd());
    await tester.pump();
    expect(c.read(playlistViewProvider).scrollPx, 40);
    expect(vOffset(tester), greaterThan(0));
  });

  testWidgets('typing in the BPM field does not trigger letter shortcuts', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    final bpm = find.byKey(const Key('bpm'));
    await tester.tap(bpm);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(bpm);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('bpmField')), findsOneWidget);
    final song = c.read(projectProvider).songMode;
    final tool = c.read(playlistViewProvider).tool;
    for (final k in [
      LogicalKeyboardKey.keyL,
      LogicalKeyboardKey.keyE,
      LogicalKeyboardKey.keyC,
      LogicalKeyboardKey.space,
    ]) {
      await tester.sendKeyEvent(k);
      await tester.pump();
    }
    expect(c.read(projectProvider).songMode, song);
    expect(c.read(playlistViewProvider).tool, tool);
    expect(c.read(projectProvider).isPlaying, isFalse);
  });
}

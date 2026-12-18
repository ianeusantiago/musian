import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/playlist/grid.dart';

import 'fake_engine.dart';

// FakeEngine clips are 96000 frames = 4 beats at 120 BPM / 48 kHz = 128 px at 32 px/beat.
const _beat = 24000;
const _beatPx = 32.0;

Future<(FakeEngine, ProviderContainer)> _setup(WidgetTester tester, {int files = 1}) async {
  final fake = FakeEngine();
  final c = ProviderContainer(overrides: [
    engineProvider.overrideWithValue(fake),
    audioPickerProvider.overrideWithValue(() async => '/a.wav'),
  ]);
  addTearDown(c.dispose);
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  for (var i = 0; i < files; i++) {
    await c.read(projectProvider.notifier).addFile('/a$i.wav');
  }
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  return (fake, c);
}

Finder _clip(int id) => find.byKey(ValueKey('clip$id'));

ClipModel _model(ProviderContainer c, int id) =>
    c.read(projectProvider).tracks.expand((t) => t.clips).firstWhere((m) => m.info.id == id);

List<ClipModel> _all(ProviderContainer c) =>
    c.read(projectProvider).tracks.expand((t) => t.clips).toList();

Future<void> _dragFrom(WidgetTester tester, Offset from, Offset by) async {
  final g = await tester.startGesture(from);
  await g.moveBy(by / 2);
  await g.moveBy(by / 2);
  await g.up();
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey k, {bool ctrl = false}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(k);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  testWidgets('drag moves snapped to the beat and onto another lane', (tester) async {
    final (fake, c) = await _setup(tester, files: 2);
    final at = tester.getTopLeft(_clip(1)) + const Offset(40, 20);
    await _dragFrom(tester, at, const Offset(_beatPx * 2 + 5, kLaneHeight));
    final m = _model(c, 1);
    expect(m.info.startFrame, 2 * _beat);
    expect(m.info.trackId, c.read(projectProvider).tracks[1].id);
    expect(fake.calls, contains('move:1:${m.info.trackId}:${2 * _beat}'));
  });

  testWidgets('drag before 0 clamps to 0, below last lane clamps', (tester) async {
    final (_, c) = await _setup(tester, files: 2);
    final at = tester.getTopLeft(_clip(1)) + const Offset(40, 20);
    await _dragFrom(tester, at, const Offset(-300, kLaneHeight * 10));
    final m = _model(c, 1);
    expect(m.info.startFrame, 0);
    expect(m.info.trackId, c.read(projectProvider).tracks.last.id);
  });

  testWidgets('trim right edge to 1 beat updates the engine region', (tester) async {
    final (fake, c) = await _setup(tester);
    final at = tester.getTopRight(_clip(1)) + const Offset(-2, 20);
    await _dragFrom(tester, at, const Offset(-_beatPx * 3, 0));
    expect(_model(c, 1).info.lengthFrames, _beat);
    expect(fake.regions[1], (offset: 0, length: _beat));
    expect(tester.getSize(_clip(1)).width, _beatPx);
  });

  testWidgets('trim left edge moves start and offset together', (tester) async {
    final (fake, c) = await _setup(tester);
    final at = tester.getTopLeft(_clip(1)) + const Offset(2, 20);
    await _dragFrom(tester, at, const Offset(_beatPx, 0));
    final m = _model(c, 1);
    expect((m.info.startFrame, m.offsetFrames, m.info.lengthFrames), (_beat, _beat, 3 * _beat));
    expect(fake.regions[1], (offset: _beat, length: 3 * _beat));
  });

  testWidgets('trim below 1 step is rejected', (tester) async {
    final (fake, c) = await _setup(tester);
    c.read(playlistViewProvider.notifier).setSnap(Snap.none);
    final at = tester.getTopRight(_clip(1)) + const Offset(-2, 20);
    await _dragFrom(tester, at, const Offset(-125, 0));
    expect(_model(c, 1).info.lengthFrames, 4 * _beat);
    expect(fake.regions, isEmpty);
  });

  testWidgets('slice at the middle makes two clips whose regions sum to the original',
      (tester) async {
    final (fake, c) = await _setup(tester);
    c.read(playlistViewProvider.notifier).setTool(PlaylistTool.slice);
    await tester.pump();
    final left = tester.getTopLeft(_clip(1));
    await tester.tapAt(left + const Offset(_beatPx * 2 + 3, 20));
    await tester.pump();
    final clips = _all(c);
    expect(clips, hasLength(2));
    final b = clips.firstWhere((m) => m.info.id != 1);
    expect(fake.regions[1], (offset: 0, length: 2 * _beat));
    expect(fake.regions[b.info.id], (offset: 2 * _beat, length: 2 * _beat));
    expect(b.info.startFrame, 2 * _beat);
    expect(tester.getTopLeft(_clip(b.info.id)).dx, left.dx + _beatPx * 2);
    expect(tester.getSize(_clip(1)).width, _beatPx * 2);
  });

  testWidgets('slice at the edge is rejected', (tester) async {
    final (_, c) = await _setup(tester);
    c.read(playlistViewProvider.notifier).setTool(PlaylistTool.slice);
    await tester.pump();
    await tester.tapAt(tester.getTopLeft(_clip(1)) + const Offset(8, 20));
    await tester.pump();
    expect(_all(c), hasLength(1));
    expect(c.read(projectProvider.notifier).sliceClip(1, 0), -1);
    expect(c.read(historyProvider).canUndo, isFalse);
  });

  testWidgets('delete then Ctrl+Z restores an identical clip in the engine', (tester) async {
    final (fake, c) = await _setup(tester);
    final ps = c.read(projectProvider.notifier);
    ps.moveClip(1, c.read(projectProvider).tracks[0].id, _beat);
    expect(ps.trimClip(1, newOffset: _beat, newLength: 2 * _beat), isTrue);
    ps.setClipMute(1, true);
    await tester.pump();
    c.read(playlistViewProvider.notifier).setTool(PlaylistTool.delete);
    await tester.pump();
    await tester.tap(_clip(1));
    await tester.pump();
    expect(_all(c), isEmpty);
    expect(fake.clips.containsKey(1), isFalse);

    await _key(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    await tester.pump();
    final m = _all(c).single;
    final id = m.info.id;
    expect(fake.clips[id]!.startFrame, _beat);
    expect(fake.clips[id]!.trackId, c.read(projectProvider).tracks[0].id);
    expect(fake.regions[id], (offset: _beat, length: 2 * _beat));
    expect(fake.mutes[id], isTrue);
    expect(fake.gains[id], 1.0);
    expect((m.offsetFrames, m.info.lengthFrames, m.muted, m.gain), (_beat, 2 * _beat, true, 1.0));
  });

  testWidgets('slice then Ctrl+Z leaves one clip with the original props', (tester) async {
    final (fake, c) = await _setup(tester);
    final ps = c.read(projectProvider.notifier);
    final track = c.read(projectProvider).tracks[0].id;
    ps.moveClip(1, track, _beat);
    expect(ps.trimClip(1, newOffset: _beat, newLength: 3 * _beat), isTrue);
    ps.setClipGain(1, 0.5);
    ps.setClipMute(1, true);
    c.read(playlistViewProvider.notifier).setTool(PlaylistTool.slice);
    await tester.pump();
    await tester.tapAt(tester.getTopLeft(_clip(1)) + const Offset(_beatPx + 3, 20));
    await tester.pump();
    expect(fake.clips, hasLength(2));
    final second = fake.clips.keys.firstWhere((k) => k != 1);
    expect(fake.mutes[second], isTrue);
    expect(fake.gains[second], 0.5);

    await _key(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(fake.clips.keys, [1]);
    expect(fake.calls, contains('remove:$second'));
    expect((fake.clips[1]!.startFrame, fake.clips[1]!.trackId), (_beat, track));
    expect(fake.regions[1], (offset: _beat, length: 3 * _beat));
    expect((fake.gains[1], fake.mutes[1]), (0.5, true));
    final m = _all(c).single;
    expect((m.info.startFrame, m.offsetFrames, m.info.lengthFrames, m.gain, m.muted),
        (_beat, _beat, 3 * _beat, 0.5, true));
  });

  testWidgets('delete-undo restores non-default gain and mute', (tester) async {
    final (fake, c) = await _setup(tester);
    final ps = c.read(projectProvider.notifier);
    expect(ps.setClipGain(1, 0.5), isTrue);
    ps.setClipMute(1, true);
    ps.trimClip(1, newOffset: 1000, newLength: 50000);
    await tester.pump();
    await tester.tap(_clip(1), buttons: kSecondaryButton);
    await tester.pump();
    expect(fake.clips, isEmpty);
    await _key(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    await tester.pump();
    final id = fake.clips.keys.single;
    expect((fake.gains[id], fake.mutes[id]), (0.5, true));
    expect(fake.regions[id], (offset: 1000, length: 50000));
    expect((fake.clips[id]!.startFrame, fake.clips[id]!.trackId),
        (0, c.read(projectProvider).tracks[0].id));
    final m = _all(c).single;
    expect((m.gain, m.muted, m.offsetFrames, m.info.lengthFrames), (0.5, true, 1000, 50000));
  });

  testWidgets('right-click deletes in any tool', (tester) async {
    final (_, c) = await _setup(tester);
    await tester.tap(_clip(1), buttons: kSecondaryButton);
    await tester.pump();
    expect(_all(c), isEmpty);
  });

  testWidgets('mute tool toggles engine mute and opacity', (tester) async {
    final (fake, c) = await _setup(tester);
    c.read(playlistViewProvider.notifier).setTool(PlaylistTool.mute);
    await tester.pump();
    await tester.tap(_clip(1));
    await tester.pump();
    expect(fake.mutes[1], isTrue);
    expect(_model(c, 1).muted, isTrue);
    final op = tester.widget<Opacity>(
        find.descendant(of: _clip(1), matching: find.byType(Opacity)).first);
    expect(op.opacity, 0.4);
    await tester.tap(_clip(1));
    await tester.pump();
    expect(fake.mutes[1], isFalse);
  });

  testWidgets('Ctrl+B duplicates the selection right after its end', (tester) async {
    final (fake, c) = await _setup(tester);
    c.read(playlistViewProvider.notifier).select({1});
    await _key(tester, LogicalKeyboardKey.keyB, ctrl: true);
    final clips = _all(c);
    expect(clips, hasLength(2));
    final d = clips.firstWhere((m) => m.info.id != 1);
    expect(d.info.startFrame, 4 * _beat);
    expect(fake.clips[d.info.id]!.startFrame, 4 * _beat);
    expect(c.read(playlistViewProvider).selection, {d.info.id});
  });

  testWidgets('select tool: rubber band and Ctrl+click toggle', (tester) async {
    final (_, c) = await _setup(tester, files: 2);
    c.read(playlistViewProvider.notifier).setTool(PlaylistTool.select);
    await tester.pump();
    final tl = tester.getTopLeft(_clip(1));
    await _dragFrom(tester, tl + const Offset(200, -2), const Offset(-180, kLaneHeight * 2));
    expect(c.read(playlistViewProvider).selection, {1, 2});
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_clip(2));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(c.read(playlistViewProvider).selection, {1});
  });

  testWidgets('undo then Ctrl+Y redoes a move', (tester) async {
    final (fake, c) = await _setup(tester);
    final at = tester.getTopLeft(_clip(1)) + const Offset(40, 20);
    await _dragFrom(tester, at, const Offset(_beatPx, 0));
    expect(_model(c, 1).info.startFrame, _beat);
    await _key(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(_model(c, 1).info.startFrame, 0);
    expect(c.read(historyProvider).canRedo, isTrue);
    await _key(tester, LogicalKeyboardKey.keyY, ctrl: true);
    expect(_model(c, 1).info.startFrame, _beat);
    expect(fake.clips[1]!.startFrame, _beat);
  });

  testWidgets('waveform shows only the clip region', (tester) async {
    final (_, c) = await _setup(tester);
    c.read(projectProvider.notifier).trimClip(1, newOffset: _beat * 2, newLength: _beat * 2);
    final m = _model(c, 1);
    expect(m.regionPeaks.length, peakBins); // half the buffer -> half the bins, x2 (min,max)
  });

  test('history keeps at most 200 entries', () {
    final fake = FakeEngine();
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    final h = c.read(historyProvider.notifier);
    for (var i = 0; i < 250; i++) {
      h.run(_Nop());
    }
    expect(h.depth, 200);
  });
}

class _Nop implements EditCommand {
  @override
  bool apply(ProjectState s) => true;
  @override
  void revert(ProjectState s) {}
  @override
  String get label => 'nop';
}

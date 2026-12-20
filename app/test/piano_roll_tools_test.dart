import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/music_theory.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/piano_roll_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/piano_roll/ghost_layer.dart';
import 'package:musian/ui/piano_roll/tool_dialogs.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(
      overrides: [
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
      ],
    );

Future<int> _roll(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
  await tester.pumpAndSettle();
  await tester.sendKeyEvent(LogicalKeyboardKey.f7);
  await tester.pumpAndSettle();
  // Focus the Piano Roll (its shortcuts only fire while it has focus).
  await tester.tap(find.byKey(const Key('prKeyboard')));
  await tester.pumpAndSettle();
  return id;
}

Offset _at(WidgetTester tester, ProviderContainer c, int tick, int pitch) {
  final v = c.read(pianoRollViewProvider);
  final o = tester.getTopLeft(find.byKey(const Key('prGrid')));
  return o +
      Offset(tick / kTicksPerBeat * v.pxPerBeat - v.scrollX + 2,
          (127 - pitch) * v.keyHeight - v.scrollY + v.keyHeight / 2);
}

Future<void> _mod(WidgetTester tester, LogicalKeyboardKey mod, LogicalKeyboardKey k) async {
  await tester.sendKeyDownEvent(mod);
  await tester.sendKeyEvent(k);
  await tester.sendKeyUpEvent(mod);
  await tester.pumpAndSettle();
}

Future<void> _ctrl(WidgetTester t, LogicalKeyboardKey k) => _mod(t, LogicalKeyboardKey.controlLeft, k);
Future<void> _alt(WidgetTester t, LogicalKeyboardKey k) => _mod(t, LogicalKeyboardKey.altLeft, k);

List<NoteModel> _notes(ProviderContainer c, [int? id]) => id == null
    ? c.read(channelRackProvider).first.notes
    : c.read(channelRackProvider).firstWhere((ch) => ch.id == id).notes;

int _rev(ProviderContainer c) => c.read(historyProvider).revision;

void _seed(ProviderContainer c, int id, List<NoteModel> notes) {
  final rack = c.read(channelRackProvider.notifier);
  rack.commitNotes(id, rack.byId(id)!.notes, notes);
}

const _shortcuts = {
  NoteToolKind.quantize: LogicalKeyboardKey.keyQ,
  NoteToolKind.chop: LogicalKeyboardKey.keyU,
  NoteToolKind.articulate: LogicalKeyboardKey.keyL,
  NoteToolKind.strum: LogicalKeyboardKey.keyS,
  NoteToolKind.arpeggiate: LogicalKeyboardKey.keyA,
  NoteToolKind.flam: LogicalKeyboardKey.keyF,
  NoteToolKind.claw: LogicalKeyboardKey.keyW,
  NoteToolKind.limit: LogicalKeyboardKey.keyK,
  NoteToolKind.flip: LogicalKeyboardKey.keyY,
  NoteToolKind.randomize: LogicalKeyboardKey.keyR,
  NoteToolKind.scaleLevels: LogicalKeyboardKey.keyX,
  NoteToolKind.lfo: LogicalKeyboardKey.keyO,
};

void main() {
  testWidgets('every dialog tool opens from its Alt shortcut and from the menu', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _roll(tester, c);
    for (final e in _shortcuts.entries) {
      await _alt(tester, e.value);
      expect(find.byKey(Key('toolDialog-${e.key.name}')), findsOneWidget, reason: e.key.name);
      await tester.tap(find.byKey(const Key('tdCancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('toolDialog-${e.key.name}')), findsNothing);
    }
    for (final k in NoteToolKind.values.where((k) => k.hasDialog)) {
      await tester.tap(find.byKey(const Key('prToolsMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('prToolsItem-${k.name}')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('toolDialog-${k.name}')), findsOneWidget, reason: k.name);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(Key('toolDialog-${k.name}')), findsNothing);
    }
  });

  testWidgets('quick actions: Ctrl+Q quantize, Ctrl+U chop, Ctrl+G glue, Ctrl+L legato; one step each',
      (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 30, length: 48, pitch: 72)]);
    await tester.pumpAndSettle();
    var r = _rev(c);
    await _ctrl(tester, LogicalKeyboardKey.keyQ);
    expect([for (final n in _notes(c)) (n.start, n.length)], [(24, 48)]);
    expect(_rev(c), r + 1);
    await _ctrl(tester, LogicalKeyboardKey.keyU);
    expect([for (final n in _notes(c)) (n.start, n.length)], [(24, 24), (48, 24)]);
    await _ctrl(tester, LogicalKeyboardKey.keyG);
    expect([for (final n in _notes(c)) (n.start, n.length)], [(24, 48)]);
    _seed(c, id, [
      NoteModel(id: 1, start: 0, length: 10, pitch: 72),
      NoteModel(id: 2, start: 48, length: 10, pitch: 70),
    ]);
    await tester.pumpAndSettle();
    await _ctrl(tester, LogicalKeyboardKey.keyL);
    expect([for (final n in _notes(c)) n.length], [48, 10]);
    // Nothing to do: no undo step.
    r = _rev(c);
    await _ctrl(tester, LogicalKeyboardKey.keyL);
    expect(_rev(c), r);
    await tester.tap(find.byKey(const Key('prToolsMenu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('prToolsItem-glue')), findsOneWidget);
    expect(find.byKey(const Key('prToolsQuick-quantize')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('dialog previews live; Aceitar = one undo step; Esc/Cancelar revert without history',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 30, length: 24, pitch: 72)]);
    await tester.pumpAndSettle();
    final r = _rev(c);
    await _alt(tester, LogicalKeyboardKey.keyQ);
    expect(_notes(c).single.start, 24, reason: 'live preview');
    expect(fake.notes[id]!.single.start, 24);
    expect(_rev(c), r);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_notes(c).single.start, 30);
    expect(fake.notes[id]!.single.start, 30);
    expect(_rev(c), r);
    // Changing a parameter updates the preview.
    await _alt(tester, LogicalKeyboardKey.keyY);
    await tester.tap(find.byKey(const Key('tdChoice-axis-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tdCancel')));
    await tester.pumpAndSettle();
    expect(_rev(c), r);
    await _alt(tester, LogicalKeyboardKey.keyQ);
    await tester.tap(find.byKey(const Key('tdAccept')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolDialog-quantize')), findsNothing);
    expect(_notes(c).single.start, 24);
    expect(_rev(c), r + 1);
    await _ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(_notes(c).single.start, 30);
  });

  testWidgets('parameter controls change the preview (scale levels factor)', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 0, length: 24, pitch: 72, velocity: .9)]);
    await tester.pumpAndSettle();
    await _alt(tester, LogicalKeyboardKey.keyX);
    expect(_notes(c).single.velocity, closeTo(.9, 1e-9));
    for (var i = 0; i < 5; i++) {
      await tester.tap(find.byKey(const Key('tdDec-factor')));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(_notes(c).single.velocity, lessThan(.9));
    await tester.tap(find.byKey(const Key('tdCancel')));
    await tester.pumpAndSettle();
    expect(_notes(c).single.velocity, closeTo(.9, 1e-9));
  });

  testWidgets('external change (undo) while a dialog is open closes it consistently', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 30, length: 24, pitch: 72)]);
    _seed(c, id, [NoteModel(id: 1, start: 50, length: 24, pitch: 72)]);
    await tester.pumpAndSettle();
    await _alt(tester, LogicalKeyboardKey.keyQ);
    expect(_notes(c).single.start, 48);
    final r = _rev(c);
    c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolDialog-quantize')), findsNothing);
    expect(_notes(c).single.start, 30);
    expect(_rev(c), r + 1);
    // Pattern switch also closes it; the old pattern keeps its notes.
    await _alt(tester, LogicalKeyboardKey.keyQ);
    expect(find.byKey(const Key('toolDialog-quantize')), findsOneWidget);
    final first = c.read(patternsProvider).current;
    c.read(patternsProvider.notifier).createNext();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolDialog-quantize')), findsNothing);
    expect(c.read(patternsProvider).byId(first)!.dataFor(id).notes.single.start, 30,
        reason: 'preview dropped on pattern switch');
  });

  testWidgets('channel switch drops the preview; save writes the pre-dialog notes', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 30, length: 24, pitch: 72)]);
    await tester.pumpAndSettle();
    await _alt(tester, LogicalKeyboardKey.keyQ);
    expect(_notes(c, id).single.start, 24);
    final doc = captureDocument(c);
    expect(doc.channels.firstWhere((ch) => ch.id == id).notes.single.start, 30);
    expect(doc.patterns.first.channels.firstWhere((d) => d.channel == id).notes.single.start, 30);
    final other = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
    c.read(selectedChannelProvider.notifier).select(other);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolDialog-quantize')), findsNothing);
    expect(_notes(c, id).single.start, 30);
  });

  testWidgets('with a dialog open Ctrl+Q, ↑, Delete do nothing; Ctrl+Z = Cancelar', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    final orig = [NoteModel(id: 1, start: 30, length: 24, pitch: 72, velocity: .5)];
    _seed(c, id, orig);
    c.read(pianoRollViewProvider.notifier).select({1});
    await tester.pumpAndSettle();
    final r = _rev(c);
    await _alt(tester, LogicalKeyboardKey.keyQ);
    await _ctrl(tester, LogicalKeyboardKey.keyQ);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    // Clicking the grid is ignored too.
    await tester.tapAt(_at(tester, c, 520, 72));
    await tester.pumpAndSettle();
    expect(_rev(c), r);
    expect(find.byKey(const Key('toolDialog-quantize')), findsOneWidget);
    expect(_notes(c).single.start, 24);
    await _ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(find.byKey(const Key('toolDialog-quantize')), findsNothing);
    expect(_rev(c), r);
    final n = _notes(c).single;
    expect((n.id, n.start, n.length, n.pitch, n.velocity), (1, 30, 24, 72, .5));
  });

  testWidgets('snap to scale: draw, move, ↑/↓ and Ctrl+↑/↓ stay in scale', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _roll(tester, c);
    final vn = c.read(pianoRollViewProvider.notifier);
    vn.setScale(Scale.major);
    vn.setScaleRoot(0);
    vn.setScaleSnap(true);
    await tester.pumpAndSettle();
    expect(rowOutOfScale(c.read(pianoRollViewProvider), 73), isTrue);
    expect(rowOutOfScale(c.read(pianoRollViewProvider), 72), isFalse);
    await tester.tapAt(_at(tester, c, 0, 73));
    await tester.pumpAndSettle();
    expect(_notes(c).single.pitch, 72);
    vn.select({_notes(c).single.id});
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(_notes(c).single.pitch, 74);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(_notes(c).single.pitch, 76);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(_notes(c).single.pitch, 77);
    await _ctrl(tester, LogicalKeyboardKey.arrowDown);
    expect(_notes(c).single.pitch, 65);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(_notes(c).single.pitch, 64);
    // Move by drag onto an out-of-scale row (63) → snaps to 62 (tie down) or 64.
    final g = await tester.startGesture(_at(tester, c, 4, 64), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await g.moveTo(_at(tester, c, 4, 66));
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();
    expect(_notes(c).single.pitch, 65);
    vn.setScaleSnap(false);
    expect(rowOutOfScale(c.read(pianoRollViewProvider), 73), isFalse);
  });

  testWidgets('chord stamp draws the whole chord in one step', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _roll(tester, c);
    final vn = c.read(pianoRollViewProvider.notifier);
    vn.setChord(Chord.major);
    vn.setInversion(1);
    await tester.pumpAndSettle();
    final r = _rev(c);
    await tester.tapAt(_at(tester, c, 24, 70));
    await tester.pumpAndSettle();
    expect([for (final n in _notes(c)) n.pitch]..sort(), [74, 77, 82]);
    expect({for (final n in _notes(c)) n.start}, {24});
    expect(_rev(c), r + 1);
    vn.setChord(null);
    expect(c.read(pianoRollViewProvider).chord, isNull);
  });

  testWidgets('ghost notes: other channels solid, never hit; Alt+V toggles', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final kick = await _roll(tester, c);
    final snare = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
    _seed(c, snare, [NoteModel(id: 900, start: 0, length: 48, pitch: 72)]);
    c.read(selectedChannelProvider.notifier).select(kick);
    await tester.pumpAndSettle();
    expect(c.read(pianoRollViewProvider).ghosts, isFalse);
    await _alt(tester, LogicalKeyboardKey.keyV);
    expect(c.read(pianoRollViewProvider).ghosts, isTrue);
    final g = c.read(ghostNotesProvider);
    expect([for (final n in g.solid) n.id], [900]);
    expect(find.byKey(const Key('prGhostLayer')), findsOneWidget);
    final ig = tester.widget<IgnorePointer>(
        find.ancestor(of: find.byKey(const Key('prGhostLayer')), matching: find.byType(IgnorePointer)).first);
    expect(ig.ignoring, isTrue);
    // Clicking on the ghost draws a new note on kick; snare untouched.
    await tester.tapAt(_at(tester, c, 0, 72));
    await tester.pumpAndSettle();
    expect(_notes(c, kick).length, 1);
    expect(_notes(c, snare).single.id, 900);
    await _alt(tester, LogicalKeyboardKey.keyV);
    expect(find.byKey(const Key('prGhostLayer')), findsNothing);
  });

  testWidgets('ghost notes from overlapping playlist patterns are outlines', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final kick = await _roll(tester, c);
    final pats = c.read(patternsProvider.notifier);
    final first = c.read(patternsProvider).current;
    final second = pats.createNext()!;
    c.read(channelRackProvider.notifier).applyNotes(kick, [NoteModel(id: 901, start: 24, length: 24, pitch: 60)],
        pattern: second);
    pats.select(first);
    await tester.pumpAndSettle();
    final ok = ghostOutlineSources(
      current: first,
      playheadTick: 10,
      clips: [(pattern: second, start: 0, length: 384, offset: 0)],
    );
    expect(ok, [(pattern: second, shift: 0)]);
    expect(
        ghostOutlineSources(current: first, playheadTick: 400, clips: [(pattern: second, start: 0, length: 384, offset: 0)]),
        isEmpty);
    // Aligned to the current pattern's clip at the playhead.
    expect(
        ghostOutlineSources(current: first, playheadTick: 200, clips: [
          (pattern: first, start: 192, length: 384, offset: 0),
          (pattern: second, start: 96, length: 384, offset: 0),
        ]),
        [(pattern: second, shift: -96)]);
  });

  testWidgets('Ctrl+C / Ctrl+V pastes copies (one step); Ctrl+drag box selects in draw tool',
      (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [
      NoteModel(id: 1, start: 0, length: 24, pitch: 72),
      NoteModel(id: 2, start: 96, length: 24, pitch: 60),
    ]);
    await tester.pumpAndSettle();
    // Ctrl+drag box in the draw tool selects only note 1.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final g = await tester.startGesture(_at(tester, c, 0, 74) - const Offset(1, 0), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await g.moveTo(_at(tester, c, 40, 70));
    await tester.pump();
    await g.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.read(pianoRollViewProvider).selection, {1});
    expect(_notes(c).length, 2);
    await _ctrl(tester, LogicalKeyboardKey.keyC);
    final r = _rev(c);
    await _ctrl(tester, LogicalKeyboardKey.keyV);
    expect(_notes(c).length, 3);
    expect(_rev(c), r + 1);
    final pasted = _notes(c).where((n) => n.id != 1 && n.id != 2).single;
    expect((pasted.start, pasted.pitch), (24, 72));
    expect(c.read(pianoRollViewProvider).selection, {pasted.id});
    await _ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(_notes(c).length, 2);
  });
}

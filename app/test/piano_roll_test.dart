import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/piano_roll_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/piano_roll/note_grid.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) => ProviderContainer(
      overrides: [
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
      ],
    );

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Future<void> _f7(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.f7);
  await tester.pumpAndSettle();
}

/// Adds kick (auto-selected) and opens the Piano Roll on it.
Future<int> _rollWithKick(WidgetTester tester, ProviderContainer c) async {
  await _pump(tester, c);
  final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
  await tester.pumpAndSettle();
  await _f7(tester);
  return id;
}

/// Grid position of [tick] (+2 px) on [pitch]'s row centre.
Offset _at(WidgetTester tester, ProviderContainer c, int tick, int pitch) {
  final v = c.read(pianoRollViewProvider);
  final o = tester.getTopLeft(find.byKey(const Key('prGrid')));
  return o +
      Offset(tick / kTicksPerBeat * v.pxPerBeat - v.scrollX + 2,
          (127 - pitch) * v.keyHeight - v.scrollY + v.keyHeight / 2);
}

Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump();
  for (var i = 1; i <= 6; i++) {
    await g.moveTo(Offset.lerp(from, to, i / 6)!);
    await tester.pump();
  }
  await g.up();
  await tester.pumpAndSettle();
}

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey k) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(k);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Future<void> _undo(WidgetTester tester) => _ctrl(tester, LogicalKeyboardKey.keyZ);

List<NoteModel> _notes(ProviderContainer c) => c.read(channelRackProvider).single.notes;

Future<void> _tool(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(Key('prTool-$id')));
  await tester.pumpAndSettle();
}

void _seed(ProviderContainer c, int id, List<NoteModel> notes) {
  final rack = c.read(channelRackProvider.notifier);
  rack.commitNotes(id, rack.byId(id)!.notes, notes);
}

void main() {
  testWidgets('F7 opens "Piano Roll – kick" for the selected channel', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _rollWithKick(tester, c);
    expect(find.text('Piano Roll – kick'), findsOneWidget);
    expect(find.byKey(const Key('prGrid')), findsOneWidget);
  });

  testWidgets('F7 with no channel shows the hint', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _f7(tester);
    expect(c.read(hintProvider), 'Selecione um canal');
    expect(find.byKey(const Key('prGrid')), findsNothing);
  });

  testWidgets('Draw click creates a note; engine gets it; undo removes it', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    await tester.tapAt(_at(tester, c, 96, 72));
    await tester.pumpAndSettle();
    final n = _notes(c).single;
    expect((n.start, n.pitch, n.length), (96, 72, 24));
    expect(fake.notes[id]!.single, (start: 96, length: 24, pitch: 72, velocity: kDefaultVelocity, muted: false, pan: 0.0, release: kDefaultRelease, modX: 0.0, modY: 0.0, fine: 0.0, slide: false, porta: false, color: 0));
    await _undo(tester);
    expect(fake.notes[id], isEmpty);
    expect(_notes(c), isEmpty);
  });

  testWidgets('drag body moves by snap; drag right edge resizes; right-click deletes',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 96, length: 48, pitch: 72)]);
    await tester.pumpAndSettle();
    // Move body: +2 steps, +1 semitone.
    await _drag(tester, _at(tester, c, 100, 72), _at(tester, c, 100 + 48 + 3, 73));
    expect((_notes(c).single.start, _notes(c).single.pitch), (144, 73));
    expect(fake.notes[id]!.single.start, 144);
    // Resize from the right edge (end 192) to 240.
    final edge = _at(tester, c, 192, 73) - const Offset(4, 0);
    await _drag(tester, edge, edge + Offset(c.read(pianoRollViewProvider).pxPerBeat / 2, 0));
    expect(_notes(c).single.length, 96);
    expect(c.read(pianoRollViewProvider).lastLength, 96);
    await _undo(tester);
    expect(fake.notes[id]!.single.length, 48);
    await _undo(tester);
    expect(fake.notes[id]!.single.start, 96);
    await tester.tapAt(_at(tester, c, 100, 72), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(_notes(c), isEmpty);
    expect(fake.notes[id], isEmpty);
    await _undo(tester);
    expect(fake.notes[id]!.length, 1);
  });

  testWidgets('Paint drag over 4 steps creates 4 notes', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    await _tool(tester, 'paint');
    await _drag(tester, _at(tester, c, 0, 72), _at(tester, c, 72 + 10, 72));
    expect([for (final n in _notes(c)) n.start], [0, 24, 48, 72]);
    expect(fake.notes[id]!.length, 4);
    await _undo(tester);
    expect(fake.notes[id], isEmpty);
  });

  testWidgets('Slice splits a 96-tick note at 48', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 0, length: 96, pitch: 72)]);
    await tester.pumpAndSettle();
    await _tool(tester, 'slice');
    await tester.tapAt(_at(tester, c, 48, 72) - const Offset(2, 0));
    await tester.pumpAndSettle();
    expect([for (final n in _notes(c)) (n.start, n.length)], [(0, 48), (48, 48)]);
    expect(fake.notes[id]!.length, 2);
    await _undo(tester);
    expect(fake.notes[id]!.single.length, 96);
  });

  testWidgets('Mute toggles muted, drawn at 40% opacity', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 0, length: 48, pitch: 72)]);
    await tester.pumpAndSettle();
    await _tool(tester, 'mute');
    await tester.tapAt(_at(tester, c, 10, 72));
    await tester.pumpAndSettle();
    expect(_notes(c).single.muted, isTrue);
    expect(fake.notes[id]!.single.muted, isTrue);
    expect(noteOpacity(_notes(c).single), .4);
    await _undo(tester);
    expect(fake.notes[id]!.single.muted, isFalse);
  });

  testWidgets('Select rubber band, ↑ +1, Ctrl+↑ +12; past 127 rejected', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    _seed(c, id, [
      NoteModel(id: 1, start: 24, length: 24, pitch: 72),
      NoteModel(id: 2, start: 48, length: 24, pitch: 70),
    ]);
    await tester.pumpAndSettle();
    await _tool(tester, 'select');
    await _drag(tester, _at(tester, c, 0, 74), _at(tester, c, 90, 69));
    expect(c.read(pianoRollViewProvider).selection, {1, 2});
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect([for (final n in _notes(c)) n.pitch], [73, 71]);
    await _ctrl(tester, LogicalKeyboardKey.arrowUp);
    expect([for (final n in _notes(c)) n.pitch], [85, 83]);
    expect([for (final n in fake.notes[id]!) n.pitch], [85, 83]);
    await _undo(tester);
    expect([for (final n in fake.notes[id]!) n.pitch], [73, 71]);
    // Move up to the edge, then one more is rejected.
    for (var i = 0; i < 4; i++) {
      await _ctrl(tester, LogicalKeyboardKey.arrowUp);
    }
    expect([for (final n in _notes(c)) n.pitch], [121, 119]);
    await _ctrl(tester, LogicalKeyboardKey.arrowUp);
    expect([for (final n in _notes(c)) n.pitch], [121, 119]);
    expect(c.read(hintProvider), 'Fora do alcance do teclado');
  });

  testWidgets('Ctrl+B duplicates after the selection end', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    _seed(c, id, [
      NoteModel(id: 1, start: 0, length: 24, pitch: 72),
      NoteModel(id: 2, start: 48, length: 48, pitch: 74),
    ]);
    await tester.pumpAndSettle();
    await _tool(tester, 'draw'); // focuses the Piano Roll
    await _ctrl(tester, LogicalKeyboardKey.keyA);
    await _ctrl(tester, LogicalKeyboardKey.keyB);
    expect([for (final n in _notes(c)) (n.start, n.pitch)],
        [(0, 72), (48, 74), (96, 72), (144, 74)]);
    expect(c.read(pianoRollViewProvider).selection.length, 2);
    expect(fake.notes[id]!.length, 4);
    await _undo(tester);
    expect(fake.notes[id]!.length, 2);
  });

  testWidgets('velocity lane drag sets velocity 0.5', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 96, length: 24, pitch: 72)]);
    await tester.pumpAndSettle();
    final lane = tester.getRect(find.byKey(const Key('prVelocity')));
    final x = _at(tester, c, 96, 72).dx;
    await _drag(tester, Offset(x, lane.top + 4), Offset(x, lane.top + lane.height / 2));
    expect(_notes(c).single.velocity, closeTo(.5, .01));
    expect(fake.notes[id]!.single.velocity, closeTo(.5, .01));
    await _undo(tester);
    expect(fake.notes[id]!.single.velocity, kDefaultVelocity);
  });

  testWidgets('clicking the keyboard previews the note', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    final kb = tester.getTopLeft(find.byKey(const Key('prKeyboard')));
    final y = _at(tester, c, 0, 72).dy;
    await tester.tapAt(Offset(kb.dx + 20, y));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('previewNote:$id:72'));
  });

  testWidgets('deleting the channel while open shows the empty state; undo restores',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    _seed(c, id, [NoteModel(id: 1, start: 0, length: 24, pitch: 72)]);
    await tester.pumpAndSettle();
    c.read(channelRackProvider.notifier).remove(id);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('prEmpty')), findsOneWidget);
    expect(find.byKey(const Key('prGrid')), findsNothing);
    await _undo(tester);
    final nid = c.read(channelRackProvider).single.id;
    expect(find.byKey(const Key('prGrid')), findsOneWidget);
    expect(fake.notes[nid]!.single.pitch, 72);
    // Edits recorded before the delete apply to the restored channel.
    await _undo(tester);
    expect(fake.notes[nid], isEmpty);
  });

  testWidgets('channel row shows the notes preview when notes exist', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rollWithKick(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('step0_0')), findsOneWidget);
    _seed(c, id, [NoteModel(id: 1, start: 0, length: 24, pitch: 72)]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('notesPreview0')), findsOneWidget);
    expect(find.byKey(const Key('step0_0')), findsNothing);
  });
}

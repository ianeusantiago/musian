import 'dart:convert';
import 'dart:ffi' hide Size;

import 'package:ffi/ffi.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/musian_ffi.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/note_tools.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/piano_roll_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/theme/musian_palette.dart';
import 'package:musian/ui/piano_roll/note_grid.dart';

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

Future<void> _undo(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

List<NoteModel> _notes(ProviderContainer c) => c.read(channelRackProvider).single.notes;

void _seed(ProviderContainer c, int id, List<NoteModel> notes) {
  final rack = c.read(channelRackProvider.notifier);
  rack.commitNotes(id, rack.byId(id)!.notes, notes);
}

Rect _lane(WidgetTester tester) => tester.getRect(find.byKey(const Key('prVelocity')));

Future<void> _pickLane(WidgetTester tester, NoteProp p) async {
  await tester.tap(find.byKey(const Key('prLaneMenu')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key('prLane-${p.name}')));
  await tester.pumpAndSettle();
}

void main() {
  test('MusianNoteEx matches the 48-byte C layout', () {
    expect(sizeOf<MusianNoteEx>(), 48);
    // Field offsets (C static_asserts the same): fine_pitch 36, pitch 40, color 44.
    final p = calloc<MusianNoteEx>();
    addTearDown(() => calloc.free(p));
    final b = p.cast<Uint8>();
    p.ref
      ..finePitch = 0
      ..pitch = 0xAB
      ..color = 0xCD
      ..porta = 0xEF;
    expect((b[40], b[43], b[44]), (0xAB, 0xEF, 0xCD));
    p.ref.finePitch = 1.0;
    expect((p.cast<Float>() + 9).value, 1.0); // byte 36

    expect(kMusianNoteExVersion, 1);
  });

  testWidgets('lane selector switches property; drag sets pan; one undo per drag', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [const NoteModel(id: 1, start: 96, length: 24, pitch: 72)]);
    await tester.pumpAndSettle();
    expect(find.text('Vel ▾'), findsOneWidget);
    await _pickLane(tester, NoteProp.pan);
    expect(c.read(pianoRollViewProvider).lane, NoteProp.pan);
    expect(find.text('Pan ▾'), findsOneWidget);
    final lane = _lane(tester);
    final x = _at(tester, c, 96, 72).dx;
    // Top of the lane = +1 (right), dragging to 3/4 down = −0.5.
    await _drag(tester, Offset(x, lane.top + 1), Offset(x, lane.top + lane.height * .75));
    expect(_notes(c).single.pan, closeTo(-.5, .02));
    expect(_notes(c).single.velocity, kDefaultVelocity);
    expect(fake.notes[id]!.single.pan, closeTo(-.5, .02));
    await _undo(tester);
    expect(_notes(c).single.pan, 0);
    expect(fake.notes[id]!.single.pan, 0);
  });

  testWidgets('Shift+drag sets a range; Alt+click resets; Alt+wheel adjusts', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [
      for (var i = 0; i < 4; i++) NoteModel(id: i + 1, start: i * 24, length: 24, pitch: 72),
    ]);
    await tester.pumpAndSettle();
    await _pickLane(tester, NoteProp.fine);
    final lane = _lane(tester);
    final x0 = _at(tester, c, 0, 72).dx, x3 = _at(tester, c, 72, 72).dx;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    // Line from +1 (top) to −1 (bottom) over the four notes.
    await _drag(tester, Offset(x0 - 1, lane.top), Offset(x3 + 1, lane.bottom - 0.01));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    final f = [for (final n in _notes(c)) n.fine];
    expect(f.first, greaterThan(.9));
    expect(f.last, lessThan(-.9));
    expect(f[1], greaterThan(f[2]));
    await _undo(tester);
    expect(_notes(c).every((n) => n.fine == 0), isTrue);
    // Alt+wheel up on note 1: +2% of the range (0.04).
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    final g = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(g.hover(Offset(x0, lane.center.dy)));
    await tester.sendEventToBinding(g.scroll(const Offset(0, -40)));
    await tester.pumpAndSettle();
    expect(_notes(c).first.fine, closeTo(.04, 1e-6));
    // Alt+click resets.
    await tester.tapAt(Offset(x0, lane.top + 2));
    await tester.pumpAndSettle();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    expect(_notes(c).first.fine, 0);
    await _undo(tester);
    expect(_notes(c).first.fine, closeTo(.04, 1e-6));
    await _undo(tester);
    expect(_notes(c).first.fine, 0);
  });

  testWidgets('double-click opens the panel; knob drag is one undo step; toggles and color', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [const NoteModel(id: 1, start: 96, length: 48, pitch: 72)]);
    await tester.pumpAndSettle();
    final p = _at(tester, c, 100, 72);
    await tester.tapAt(p);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(p);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('notePropsPanel')), findsOneWidget);
    expect(_notes(c).single.start, 96);
    final k = tester.getCenter(find.byKey(const Key('npKnob-release')));
    final g = await tester.startGesture(k, kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 5; i++) {
      await g.moveBy(const Offset(0, -10));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(_notes(c).single.release, closeTo(.75, .01));
    expect(fake.notes[id]!.single.release, closeTo(.75, .01));
    await tester.tap(find.byKey(const Key('npSlide')));
    await tester.tap(find.byKey(const Key('npColor-5')));
    await tester.tap(find.byKey(const Key('npInc-length')));
    await tester.pumpAndSettle();
    final n = _notes(c).single;
    expect((n.slide, n.color, n.length), (true, 5, 72));
    expect(fake.notes[id]!.single.slide, isTrue);
    expect(fake.notes[id]!.single.color, 5);
    await _undo(tester);
    await _undo(tester);
    await _undo(tester);
    expect((_notes(c).single.slide, _notes(c).single.color), (false, 0));
    expect(_notes(c).single.release, closeTo(.75, .01));
    await _undo(tester);
    expect(_notes(c).single.release, kDefaultRelease);
    await tester.tap(find.byKey(const Key('npClose')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('notePropsPanel')), findsNothing);
  });

  testWidgets('panel knob wheel / double-click reset: one undo each, edits in between survive', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [const NoteModel(id: 1, start: 96, length: 48, pitch: 72)]);
    await tester.pumpAndSettle();
    c.read(pianoRollViewProvider.notifier).openProps(1);
    await tester.pumpAndSettle();
    final k = tester.getCenter(find.byKey(const Key('npKnob-pan')));
    final m = TestPointer(7, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(m.hover(k));
    await tester.sendEventToBinding(m.scroll(const Offset(0, -40)));
    await tester.pumpAndSettle();
    expect(_notes(c).single.pan, closeTo(.04, 1e-6));
    await tester.tap(find.byKey(const Key('npSlide')));
    await tester.pumpAndSettle();
    await tester.sendEventToBinding(m.scroll(const Offset(0, -40)));
    await tester.pumpAndSettle();
    expect(_notes(c).single.pan, closeTo(.08, 1e-6));
    await _undo(tester);
    expect((_notes(c).single.pan, _notes(c).single.slide), (0.04, true));
    // Double-click reset.
    await tester.tapAt(k);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(k);
    await tester.pumpAndSettle();
    expect(_notes(c).single.pan, 0);
    await _undo(tester);
    expect((_notes(c).single.pan, _notes(c).single.slide), (0.04, true));
    await _undo(tester);
    expect(_notes(c).single.slide, isFalse);
    expect(_notes(c).single.pan, closeTo(.04, 1e-6));
  });

  testWidgets('Slide (S) / Porta (O) toggles mark new notes; inert while a tool dialog is open', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _roll(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(c.read(pianoRollViewProvider).slideTool, isTrue);
    await tester.tapAt(_at(tester, c, 0, 72));
    await tester.pumpAndSettle();
    expect(_notes(c).single.slide, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.tap(find.byKey(const Key('prTool-porta')));
    await tester.pumpAndSettle();
    await tester.tapAt(_at(tester, c, 96, 74));
    await tester.pumpAndSettle();
    final n = _notes(c).firstWhere((n) => n.pitch == 74);
    expect((n.slide, n.porta), (false, true));
    // Alt+Q opens a tool dialog (quantize): S/O do nothing then.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('toolDialog-quantize')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(c.read(pianoRollViewProvider).portaTool, isTrue);
    expect(c.read(pianoRollViewProvider).slideTool, isFalse);
  });

  test('markers and color group tints (16 distinct, both themes)', () {
    expect(noteMarker(const NoteModel(id: 1, start: 0, length: 1, pitch: 1, slide: true, porta: true)), NoteMarker.slide);
    expect(noteMarker(const NoteModel(id: 1, start: 0, length: 1, pitch: 1, porta: true)), NoteMarker.porta);
    expect(noteMarker(const NoteModel(id: 1, start: 0, length: 1, pitch: 1)), NoteMarker.none);
    for (final p in [MusianPalette.labWhite, MusianPalette.smoke]) {
      final cs = {for (var g = 0; g < kNoteColors; g++) noteGroupColor(p, g).toARGB32()};
      expect(cs.length, kNoteColors);
      expect(noteGroupColor(p, 0), p.accent);
    }
  });

  testWidgets('markers render without errors', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _roll(tester, c);
    _seed(c, id, [
      const NoteModel(id: 1, start: 0, length: 96, pitch: 72, slide: true, color: 3),
      const NoteModel(id: 2, start: 96, length: 96, pitch: 72, porta: true, color: 15),
    ]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('note tools keep properties; slide notes skip arpeggiate/strum', () {
    const props = NoteModel(id: 1, start: 0, length: 96, pitch: 60, pan: -.3, release: .8, modX: .2, modY: -.4, fine: .1, porta: true, color: 7);
    bool same(NoteModel n) =>
        n.pan == -.3 && n.release == .8 && n.modX == .2 && n.modY == -.4 && n.fine == .1 && n.porta && n.color == 7;
    var next = 100;
    int alloc() => next++;
    final chopped = chop([props], const {}, const ChopParams(pieceTicks: 24), newId: alloc);
    expect(chopped, hasLength(4));
    expect(chopped.every(same), isTrue);
    final (dup, _) = duplicateNotes([props], {1});
    expect(dup.every(same), isTrue);
    final glued = glue([props, props.copyWith(id: 2, start: 96, pan: .9, color: 1)], const {});
    expect(glued.single.length, 192);
    expect(same(glued.single), isTrue);
    final fl = flam([props.copyWith(start: 24)], const {}, const FlamParams(), newId: alloc);
    expect(fl, hasLength(2));
    expect(fl.every(same), isTrue);
    expect(quantize([props.copyWith(start: 5)], const {}, const QuantizeParams()).every(same), isTrue);
    final chord = [
      const NoteModel(id: 1, start: 0, length: 96, pitch: 60, slide: true),
      const NoteModel(id: 2, start: 0, length: 96, pitch: 64, slide: true),
    ];
    expect(identical(arpeggiate(chord, const {}, const ArpParams(), newId: alloc), chord), isTrue);
    expect(identical(strum(chord, const {}, const StrumParams()), chord), isTrue);
  });

  test('document round trip stores only non-defaults; old notes → defaults; clamped', () async {
    expect(const NoteDoc(start: 0, length: 24, pitch: 72).toJson().keys,
        ['start', 'length', 'pitch', 'velocity', 'muted']);
    final old = NoteDoc.fromJson({'start': 0, 'length': 24, 'pitch': 72});
    expect((old.pan, old.release, old.modX, old.modY, old.fine, old.slide, old.porta, old.color),
        (0.0, kDefaultRelease, 0.0, 0.0, 0.0, false, false, 0));
    final cl = NoteDoc.fromJson({'start': 0, 'length': 24, 'pitch': 72, 'pan': 3, 'color': 40, 'release': -1});
    expect((cl.pan, cl.color, cl.release), (1.0, 15, 0.0));

    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/kick.wav');
    rack.commitNotes(id, const [], const [
      NoteModel(id: 1, start: 0, length: 24, pitch: 72, pan: -.5, release: .25, modX: .1, modY: .2, fine: -.3, slide: true, porta: true, color: 9),
    ]);
    final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
    final doc = ProjectDocument.fromJson(json);
    final n = doc.patterns.single.channels.single.notes.single.toModel(1);
    expect((n.pan, n.release, n.modX, n.modY, n.fine, n.slide, n.porta, n.color), (-.5, .25, .1, .2, -.3, true, true, 9));
  });

  test('engine receives the properties via the notes API', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/kick.wav');
    rack.commitNotes(id, const [], const [
      NoteModel(id: 1, start: 0, length: 24, pitch: 72, pan: .5, release: .9, modX: -.1, modY: .3, fine: .25, slide: true, color: 4),
    ]);
    final e = fake.notes[id]!.single;
    expect((e.pan, e.release, e.modX, e.modY, e.fine, e.slide, e.porta, e.color), (.5, .9, -.1, .3, .25, true, false, 4));
  });
}

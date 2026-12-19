import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/project/musian_file.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake, [Directory? dir]) => ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
      if (dir != null) projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Patterns _pats(ProviderContainer c) => c.read(patternsProvider.notifier);
PatternsModel _ps(ProviderContainer c) => c.read(patternsProvider);
History _h(ProviderContainer c) => c.read(historyProvider.notifier);
ProjectState _proj(ProviderContainer c) => c.read(projectProvider.notifier);
List<ClipModel> _clips(ProviderContainer c) =>
    [for (final t in c.read(projectProvider).tracks) ...t.clips];

/// One bar (16 steps) at 120 BPM, 48 kHz.
const _bar = 96000;

void main() {
  test('a new project has Pattern 1, current', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final s = _ps(c);
    expect([for (final p in s.patterns) p.name], ['Pattern 1']);
    expect(s.current, 1);
    expect(s.currentPattern.length, 16);
  });

  testWidgets('F4 creates Pattern 2, selects it, Channel Rack shows empty steps', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    final id = c.read(channelRackProvider.notifier).addSynth();
    c.read(channelRackProvider.notifier).toggleStep(id, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.pumpAndSettle();
    expect([for (final p in _ps(c).patterns) p.name], ['Pattern 1', 'Pattern 2']);
    expect(_ps(c).current, 2);
    expect(find.text('Pattern 2 ▾'), findsOneWidget);
    expect(c.read(channelRackProvider).single.steps.contains(true), isFalse);
    expect(fake.currentPattern, _pats(c).engineId(2));
    // F4 again: Pattern 2 is empty and current, the next empty one is made.
    c.read(channelRackProvider.notifier).toggleStep(id, 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.pumpAndSettle();
    expect(_ps(c).current, 3);
  });

  test('steps and notes edited in Pattern 2 leave Pattern 1 alone', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    rack.toggleStep(id, 0);
    _pats(c).createNext();
    rack.toggleStep(id, 5);
    rack.commitNotes(id, const [], [NoteModel(id: newNoteId(), start: 0, length: 24, pitch: 60)]);
    expect(c.read(channelRackProvider).single.steps[5], isTrue);
    expect(c.read(channelRackProvider).single.steps[0], isFalse);
    final e2 = _pats(c).engineId(2);
    expect(fake.stepsIn[(e2, id)], {5});
    expect(fake.notesIn[(e2, id)]!.length, 1);
    _pats(c).select(1);
    final ch = c.read(channelRackProvider).single;
    expect(ch.steps[0], isTrue);
    expect(ch.steps[5], isFalse);
    expect(ch.notes, isEmpty);
    expect(fake.stepsIn[(1, id)], {0});
    // Undo of the P2 note edit while P1 is current still edits P2.
    await _h(c).undo();
    expect(_ps(c).byId(2)!.dataFor(id).notes, isEmpty);
    expect(c.read(channelRackProvider).single.steps[0], isTrue);
  });

  testWidgets('picker lists patterns, switches on click and wheel; F2 renames', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    _pats(c).createNext();
    _pats(c).createNext();
    await tester.pumpAndSettle();
    expect(_ps(c).current, 3);
    await tester.tap(find.byKey(const Key('patternPicker')));
    await tester.pumpAndSettle();
    expect(find.text('Novo pattern'), findsOneWidget);
    await tester.tap(find.text('Pattern 1').last);
    await tester.pumpAndSettle();
    expect(_ps(c).current, 1);

    final at = tester.getCenter(find.byKey(const Key('patternPicker')));
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(at));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 20)));
    await tester.pumpAndSettle();
    expect(_ps(c).current, 2);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -20)));
    await tester.pumpAndSettle();
    expect(_ps(c).current, 1);

    // Picker focused (clicked): F2 renames the current pattern.
    await tester.tap(find.byKey(const Key('patternPicker')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('patternNameField')), 'Intro');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(_ps(c).byId(1)!.name, 'Intro');
    expect(find.text('Intro ▾'), findsOneWidget);
    await _h(c).undo();
    expect(_ps(c).byId(1)!.name, 'Pattern 1');
  });

  test('clone copies the data; undo removes the clone', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    rack.toggleStep(id, 2);
    final made = _pats(c).clone(1);
    expect(made, isNotNull);
    final p = _ps(c).byId(made!)!;
    expect(p.name, 'Pattern 1 #2');
    expect(p.dataFor(id).steps[2], isTrue);
    expect(fake.stepsIn[(_pats(c).engineId(made), id)], {2});
    expect(_ps(c).current, made);
    await _h(c).undo();
    expect(_ps(c).patterns.length, 1);
    expect(_ps(c).current, 1);
    _h(c).redo();
    expect(_ps(c).byId(made)!.dataFor(id).steps[2], isTrue);
  });

  test('paint a Pattern 2 clip on Track 1 at bar 2 sends frames from the BPM', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _pats(c).createNext();
    expect(_pats(c).paintClip(0, _bar), isTrue);
    final t = c.read(projectProvider).tracks.single;
    expect(t.name, 'Track 1');
    final clip = t.clips.single;
    expect(clip.pattern, 2);
    expect(clip.info.startFrame, _bar);
    expect(clip.info.lengthFrames, _bar);
    expect(fake.calls, contains('patClip:${t.id}:${_pats(c).engineId(2)}:$_bar:$_bar:0'));
    await _h(c).undo();
    expect(_clips(c), isEmpty);
    _h(c).redo();
    expect(_clips(c).single.pattern, 2);
  });

  test('pattern clips: resize, move, slice, mute, duplicate, delete with undo', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    _pats(c).paintClip(0, 0);
    final s = _proj(c);
    final id = _clips(c).single.info.id;
    // Resize longer (loops the pattern).
    expect(
        _h(c).run(TrimClipCommand(id, (start: 0, offset: 0, length: _bar),
            (start: 0, offset: 0, length: _bar * 3))),
        isTrue);
    expect(_clips(c).single.info.lengthFrames, _bar * 3);
    expect(fake.regions[id]!.length, _bar * 3);
    await _h(c).undo();
    expect(_clips(c).single.info.lengthFrames, _bar);
    // Move.
    _h(c).run(MoveClipCommand(id, _clips(c).single.info.trackId, 0, _clips(c).single.info.trackId, _bar));
    expect(fake.clips[id]!.startFrame, _bar);
    await _h(c).undo();
    expect(_clips(c).single.info.startFrame, 0);
    // Slice in the middle: right half starts mid-pattern.
    _h(c).run(SliceClipCommand(id, _bar ~/ 2));
    expect(_clips(c).length, 2);
    final right = _clips(c).firstWhere((x) => x.info.id != id);
    expect(right.offsetFrames, _bar ~/ 2);
    expect(right.pattern, 1);
    await _h(c).undo();
    expect(_clips(c).length, 1);
    // Mute.
    _h(c).run(MuteClipCommand(id, true));
    expect(fake.mutes[id], isTrue);
    await _h(c).undo();
    expect(_clips(c).single.muted, isFalse);
    // Duplicate.
    final dup = DuplicateClipsCommand([id], _bar);
    _h(c).run(dup);
    expect(_clips(c).length, 2);
    expect(fake.patternClipOf[dup.made(s).single], 1);
    await _h(c).undo();
    expect(_clips(c).length, 1);
    // Delete and undo (re-created as a pattern clip).
    _h(c).run(DeleteClipsCommand([id]));
    expect(_clips(c), isEmpty);
    await _h(c).undo();
    final back = _clips(c).single;
    expect(back.pattern, 1);
    expect(fake.patternClipOf[back.info.id], 1);
    expect(s.resolve(id), back.info.id);
  });

  test('deleting a pattern removes its clips; undo restores both', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final ch = rack.addSynth();
    _pats(c).createNext();
    rack.toggleStep(ch, 7);
    _pats(c).paintClip(0, 0);
    _pats(c).paintClip(1, _bar);
    _pats(c).select(1);
    _pats(c).paintClip(0, _bar * 2);
    expect(_clips(c).length, 3);
    expect(_pats(c).delete(2), isTrue);
    expect(_ps(c).patterns.length, 1);
    expect(_clips(c).length, 1);
    expect(fake.patterns.length, 1);
    await _h(c).undo();
    expect([for (final p in _ps(c).patterns) p.name], ['Pattern 1', 'Pattern 2']);
    final e2 = _pats(c).engineId(2);
    expect(e2, isNot(2)); // re-created under a new engine id
    expect(fake.stepsIn[(e2, ch)], {7});
    final p2 = [for (final x in _clips(c)) if (x.pattern == 2) x];
    expect(p2.length, 2);
    for (final x in p2) {
      expect(fake.patternClipOf[x.info.id], e2);
    }
    // The last pattern cannot be deleted.
    _pats(c).delete(2);
    expect(_pats(c).delete(1), isFalse);
  });

  test('Make unique creates "Pattern 2 #2" for that clip only', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final ch = rack.addSynth();
    _pats(c).createNext();
    rack.toggleStep(ch, 1);
    _pats(c).paintClip(0, 0);
    _pats(c).paintClip(0, _bar);
    final first = _clips(c).firstWhere((x) => x.info.startFrame == 0).info.id;
    expect(_pats(c).makeUnique(first), isTrue);
    final made = _ps(c).patterns.last;
    expect(made.name, 'Pattern 2 #2');
    expect(made.dataFor(ch).steps[1], isTrue);
    final now = _proj(c).clipById(_proj(c).resolve(first))!;
    expect(now.pattern, made.id);
    expect(fake.patternClipOf[now.info.id], _pats(c).engineId(made.id));
    expect(_clips(c).firstWhere((x) => x.info.startFrame == _bar).pattern, 2);
    await _h(c).undo();
    expect(_ps(c).patterns.length, 2);
    expect(_proj(c).clipById(_proj(c).resolve(first))!.pattern, 2);
  });

  test('channels: added to every pattern; delete + undo restores every pattern', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final ch = rack.addSynth();
    rack.toggleStep(ch, 0);
    _pats(c).createNext();
    rack.toggleStep(ch, 4);
    rack.commitNotes(ch, const [], [NoteModel(id: newNoteId(), start: 0, length: 24, pitch: 60)]);
    final other = rack.addSynth();
    expect(_ps(c).byId(1)!.dataFor(other).steps, List.filled(16, false));
    expect(c.read(channelRackProvider).last.steps, List.filled(16, false));
    rack.remove(ch);
    expect(c.read(channelRackProvider).length, 1);
    await _h(c).undo();
    final nid = rack.resolve(ch);
    expect(c.read(channelRackProvider).first.id, nid);
    expect(c.read(channelRackProvider).first.steps[4], isTrue);
    expect(c.read(channelRackProvider).first.notes.length, 1);
    expect(_ps(c).byId(1)!.dataFor(nid).steps[0], isTrue);
    expect(fake.stepsIn[(1, nid)], {0});
    expect(fake.stepsIn[(_pats(c).engineId(2), nid)], {4});
  });

  test('BPM change keeps pattern clips on their bars', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    _pats(c).paintClip(0, _bar);
    _proj(c).setBpm(60);
    final x = _clips(c).single;
    expect(x.info.startFrame, _bar * 2);
    expect(x.info.lengthFrames, _bar * 2);
  });

  test('pattern data follows channel re-adds: delete pattern, delete channel, undo, undo', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final ch = rack.addSynth();
    _pats(c).createNext();
    rack.toggleStep(ch, 6);
    _pats(c).select(1);
    _pats(c).delete(2);
    rack.remove(ch);
    await _h(c).undo(); // channel back under a new id
    await _h(c).undo(); // Pattern 2 back
    final nid = rack.resolve(ch);
    expect(nid, isNot(ch));
    final p2 = _ps(c).byId(2)!;
    expect(p2.channels.keys, [nid]);
    expect(p2.dataFor(nid).steps[6], isTrue);
    expect(fake.stepsIn[(_pats(c).engineId(2), nid)], {6});
    final doc = captureDocument(c);
    expect(doc.patterns[1].channels.single.steps[6], isTrue);
  });

  test('pattern clips stay on bars through BPM changes and undo/redo', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final s = _proj(c);
    _pats(c).paintClip(0, _bar);
    final id = _clips(c).single.info.id;
    final tid = _clips(c).single.info.trackId;
    _h(c).run(MoveClipCommand(id, tid, _bar, tid, _bar * 2));
    _h(c).run(TrimClipCommand(id, (start: _bar * 2, offset: 0, length: _bar),
        (start: _bar * 2, offset: 0, length: _bar * 2)));
    for (final b in [90.0, 140.0, 97.3, 133.7, 61.1, 120.0, 90.0, 140.0]) {
      s.setBpm(b);
    }
    int bar() => s.stepFrames(16);
    var x = _clips(c).single;
    expect(x.info.startFrame, s.stepFrames(32));
    expect(x.info.lengthFrames, s.stepFrames(32));
    expect(fake.clips[x.info.id]!.startFrame, s.stepFrames(32));
    expect(fake.regions[x.info.id]!.length, s.stepFrames(32));
    await _h(c).undo(); // trim
    x = _clips(c).single;
    expect(x.info.lengthFrames, bar());
    await _h(c).undo(); // move
    expect(_clips(c).single.info.startFrame, bar());
    _h(c).redo();
    expect(_clips(c).single.info.startFrame, s.stepFrames(32));
    _h(c).redo();
    expect(_clips(c).single.info.lengthFrames, s.stepFrames(32));
    await _h(c).undo();
    await _h(c).undo();
    await _h(c).undo(); // paint
    s.setBpm(77);
    _h(c).redo();
    expect(_clips(c).single.info.startFrame, s.stepFrames(16));
    // Slice/duplicate after a BPM change stay on the grid too.
    _h(c).run(SliceClipCommand(_clips(c).single.info.id, s.stepFrames(24)));
    s.setBpm(120);
    final right = _clips(c).firstWhere((y) => y.info.startFrame != _bar);
    expect(right.info.startFrame, _bar * 3 ~/ 2);
    expect(right.offsetFrames, _bar ~/ 2);
  });

  group('documents', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('musian_pat'));
    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('round trip with patterns and pattern clips', () async {
      final c = _container(FakeEngine(), dir);
      addTearDown(c.dispose);
      c.read(projectFileProvider);
      final rack = c.read(channelRackProvider.notifier);
      final ch = rack.addSynth();
      rack.toggleStep(ch, 0);
      _pats(c).createNext();
      rack.toggleStep(ch, 3);
      _pats(c).rename(2, 'Refrão');
      _pats(c).paintClip(0, _bar);
      _h(c).run(MuteClipCommand(_clips(c).single.info.id, true));
      final doc = ProjectDocument.fromJson(
          jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map);
      expect(doc.patterns.length, 2);
      expect(doc.currentPattern, 2);
      expect(doc.patterns[1].name, 'Refrão');
      final pc = doc.tracks.single.clips.single;
      expect(pc.pattern, 2);
      expect(pc.start, 4 * 96); // ticks
      expect(pc.length, 16 * 24);
      expect(captureDocument(c).toJson().toString(), contains('startTicks'));
      expect(pc.muted, isTrue);

      final path = '${dir.path}/p.musian';
      await writeMusianFile(path, doc);
      final fake2 = FakeEngine();
      final c2 = _container(fake2, dir);
      addTearDown(c2.dispose);
      c2.read(projectFileProvider);
      expect(await c2.read(projectFileProvider.notifier).open(path), isTrue);
      expect([for (final p in _ps(c2).patterns) p.name], ['Pattern 1', 'Refrão']);
      expect(_ps(c2).current, 2);
      final nch = c2.read(channelRackProvider).single.id;
      expect(_ps(c2).byId(1)!.dataFor(nch).steps[0], isTrue);
      expect(_ps(c2).byId(2)!.dataFor(nch).steps[3], isTrue);
      expect(c2.read(channelRackProvider).single.steps[3], isTrue);
      final clip = _clips(c2).single;
      expect(clip.pattern, 2);
      expect(clip.muted, isTrue);
      expect(fake2.patternClipOf[clip.info.id], _pats(c2).engineId(2));
      expect(fake2.stepsIn[(_pats(c2).engineId(2), nch)], {3});
    });

    test('an old document loads into Pattern 1', () async {
      final path = '${dir.path}/old.musian';
      await writeMusianFile(
          path,
          ProjectDocument.fromJson({
            'format': 'musian',
            'version': 1,
            'patternLength': 32,
            'channels': [
              {
                'id': 3,
                'name': 'synth',
                'kind': 'synth',
                'steps': [true, false, true],
                'notes': [
                  {'start': 0, 'length': 24, 'pitch': 60},
                ],
              },
            ],
          }));
      final fake = FakeEngine();
      final c = _container(fake, dir);
      addTearDown(c.dispose);
      c.read(projectFileProvider);
      expect(await c.read(projectFileProvider.notifier).open(path), isTrue);
      final s = _ps(c);
      expect([for (final p in s.patterns) p.name], ['Pattern 1']);
      expect(s.currentPattern.length, 32);
      final ch = c.read(channelRackProvider).single;
      expect(ch.steps.take(3), [true, false, true]);
      expect(ch.notes.single.pitch, 60);
      expect(fake.stepsIn[(fake.currentPattern, ch.id)], {0, 2});
    });
  });
}

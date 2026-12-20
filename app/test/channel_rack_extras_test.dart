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
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_groups.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sampler_settings.dart';
import 'package:musian/state/step_props.dart';
import 'package:musian/ui/channel_rack/graph_editor.dart';
import 'package:musian/ui/channel_rack/step_button.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake, {AudioPicker? picker}) {
  final c = ProviderContainer(overrides: [
    engineProvider.overrideWithValue(fake),
    audioPickerProvider.overrideWithValue(picker ?? () async => '/k/snare.wav'),
  ]);
  c.read(channelRackProvider);
  c.read(patternsProvider);
  return c;
}

ChannelRack _rack(ProviderContainer c) => c.read(channelRackProvider.notifier);
History _hist(ProviderContainer c) => c.read(historyProvider.notifier);
List<ChannelModel> _chs(ProviderContainer c) => c.read(channelRackProvider);
ChannelModel _ch(ProviderContainer c, int id) => _rack(c).byId(_rack(c).resolve(id))!;
List<String> _names(ProviderContainer c) => [for (final x in _chs(c)) x.name];

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.f6);
  await tester.pumpAndSettle();
}

Future<void> _withKey(WidgetTester tester, LogicalKeyboardKey k, Future<void> Function() f) async {
  await tester.sendKeyDownEvent(k);
  await f();
  await tester.sendKeyUpEvent(k);
  await tester.pumpAndSettle();
}

void main() {
  test('MusianStepEx matches the 40-byte C layout', () {
    expect(sizeOf<MusianStepEx>(), 40);
    final p = calloc<MusianStepEx>();
    addTearDown(() => calloc.free(p));
    final b = p.cast<Uint8>();
    p.ref
      ..pitch = 0xAB
      ..rep = 0xCD
      ..on = 0xEF
      ..reserved = 0x12
      ..shift = 1.0
      ..velocity = 0.5;
    expect((b[36], b[37], b[38], b[39]), (0xAB, 0xCD, 0xEF, 0x12));
    expect((p.cast<Float>() + 8).value, 1.0); // shift at byte 32
    expect((p.cast<Float>() + 2).value, 0.5); // velocity at byte 8
    final f = p.cast<Float>();
    p.ref
      ..size = 0x11111111
      ..version = 0x22222222
      ..release = 12
      ..finePitch = 16
      ..modX = 20
      ..modY = 24
      ..pan = 28;
    expect((p.cast<Uint32>()[0], p.cast<Uint32>()[1]), (0x11111111, 0x22222222));
    expect([for (final k in [3, 4, 5, 6, 7]) f[k]], [12, 16, 20, 24, 28]);
    expect(kMusianStepExVersion, 1);
  });

  group('step properties', () {
    test('lane maps: Note free (no scale snap), whole lanes round, Alt reset', () {
      expect(stepLaneSet(StepLane.note, kStepDefaults, 61 / 127).pitch, 61); // C#4: not in C major
      expect(stepLaneSet(StepLane.rep, kStepDefaults, .5).rep, 4);
      expect(stepLaneSet(StepLane.fine, kStepDefaults, 1).fine, 1);
      expect(stepLaneSet(StepLane.pan, kStepDefaults, 0).pan, -1);
      final s = stepLaneSet(StepLane.velocity, kStepDefaults, .2);
      expect(stepLaneReset(StepLane.velocity, s).isDefault, isTrue);
      expect(stepLaneNorm(StepLane.note, kStepDefaults), 72 / 127);
    });

    test('props go through the _ex API and are one undo step', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final id = await _rack(c).add('/k/kick.wav');
      _rack(c).setStep(id, 2, true);
      final before = _ch(c, id).props;
      _rack(c).applyStepProps(id, {2: const StepProps(velocity: .3)});
      _rack(c).applyStepProps(id, {2: const StepProps(velocity: .3, rep: 4)});
      expect(_rack(c).commitStepProps(id, before), isTrue);
      final pat = c.read(patternsProvider.notifier).engineId(c.read(patternsProvider).current);
      expect(fake.stepProps[(pat, id, 2)], const StepProps(velocity: .3, rep: 4));
      expect(fake.stepsIn[(pat, id)], contains(2));
      await _hist(c).undo();
      expect(_ch(c, id).props, isEmpty);
      expect(fake.stepProps[(pat, id, 2)], kStepDefaults);
      expect(_ch(c, id).steps[2], isTrue);
    });

    test('rotate moves steps and props; transpose shifts step pitch and notes', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final id = await _rack(c).add('/k/kick.wav');
      _rack(c).setStep(id, 0, true);
      _rack(c).applyStepProps(id, {0: const StepProps(pan: .5)});
      _rack(c).rotate(id, 1);
      expect(_ch(c, id).steps[1], isTrue);
      expect(_ch(c, id).steps[0], isFalse);
      expect(_ch(c, id).propsAt(1).pan, .5);
      _rack(c).rotate(id, -1);
      _rack(c).rotate(id, -1);
      expect(_ch(c, id).steps[15], isTrue);
      await _hist(c).undo();
      expect(_ch(c, id).steps[0], isTrue);

      c.read(selectedChannelProvider.notifier).select(id);
      _rack(c).applyNotes(id, [NoteModel(id: 1, start: 0, length: 24, pitch: 60)]);
      expect(_rack(c).transpose(12), isTrue);
      expect(_ch(c, id).propsAt(0).pitch, 84);
      expect(_ch(c, id).notes.single.pitch, 72);
      await _hist(c).undo();
      expect(_ch(c, id).propsAt(0).pitch, 72);
      expect(_ch(c, id).notes.single.pitch, 60);
    });

    test('fill each 2/4/8 is one undo step', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final id = await _rack(c).add('/k/kick.wav');
      for (final n in [2, 4, 8]) {
        _rack(c).fillEvery(id, n);
        expect([for (var i = 0; i < 16; i++) if (_ch(c, id).steps[i]) i], [for (var i = 0; i < 16; i += n) i]);
      }
      await _hist(c).undo();
      expect(_ch(c, id).steps.where((x) => x).length, 4);
    });
  });

  group('LED rules', () {
    test('solo: only soloed (and locked) audible; lock forces engine solo; Alt group mute', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      final b = await _rack(c).add('/k/b.wav');
      final d = await _rack(c).add('/k/d.wav');
      _rack(c).toggleSolo(a);
      expect(_rack(c).audible(), {a});
      _rack(c).toggleLock(b);
      expect(fake.calls.last, 'chSolo:$b:true');
      expect(_rack(c).audible(), {a, b});
      _rack(c).toggleSolo(a);
      expect(fake.calls.last, 'chSolo:$b:false');
      expect(_rack(c).audible(), {a, b, d});

      expect(_rack(c).muteGroup(), isTrue); // b locked: untouched
      expect([_ch(c, a).mute, _ch(c, b).mute, _ch(c, d).mute], [true, false, true]);
      _rack(c).muteGroup();
      expect(_ch(c, a).mute, isFalse);
      await _hist(c).undo();
      expect([_ch(c, a).mute, _ch(c, d).mute], [true, true]);
      await _hist(c).undo();
      expect([_ch(c, a).mute, _ch(c, d).mute], [false, false]);
    });

    test('soloed layer makes its children audible', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      final b = await _rack(c).add('/k/b.wav');
      c.read(rackSelectionProvider.notifier).set({a});
      final l = _rack(c).addLayer();
      _rack(c).toggleSolo(l);
      expect(_rack(c).audible(), {l, a});
      expect(_rack(c).audible().contains(b), isFalse);
    });
  });

  group('rack commands', () {
    test('clone keeps settings, steps, notes and props with a new id; one undo', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final id = await _rack(c).add('/k/kick.wav');
      await _rack(c).add('/k/hat.wav');
      _rack(c).setPan(id, .4);
      _rack(c).setSamplerParam(id, SmP.pitchCents, 50);
      _rack(c).setStep(id, 3, true);
      _rack(c).applyStepProps(id, {3: const StepProps(fine: .5)});
      _rack(c).applyNotes(id, [NoteModel(id: 1, start: 0, length: 24, pitch: 60)]);
      final n = (await _rack(c).clone(id))!;
      expect(n, isNot(id));
      expect(_names(c), ['kick', 'kick', 'hat']);
      final m = _ch(c, n);
      expect((m.pan, m.samplerParams[SmP.pitchCents], m.steps[3], m.propsAt(3).fine, m.notes.single.pitch),
          (.4, 50.0, true, .5, 60));
      await _hist(c).undo();
      expect(_names(c), ['kick', 'hat']);
      expect(fake.channels.contains(n), isFalse);
      _hist(c).redo();
      await pumpEventQueue();
      expect(_names(c), ['kick', 'kick', 'hat']);
      expect(_ch(c, id).pan, .4); // the source keeps its id
    });

    test('Alt+C / Alt+Del act on the selection as one undo each', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      final b = await _rack(c).add('/k/b.wav');
      await _rack(c).add('/k/x.wav');
      c.read(rackSelectionProvider.notifier).set({a, b});
      await _rack(c).cloneTargets();
      expect(_names(c), ['a', 'a', 'b', 'b', 'x']);
      await _hist(c).undo();
      expect(_names(c), ['a', 'b', 'x']);
      expect(_rack(c).removeTargets(), isTrue);
      expect(_names(c), ['x']);
      await _hist(c).undo();
      expect(_names(c), ['a', 'b', 'x']);
    });

    test('move, sort (colour/name/mixer/type) keep ids and routing; undo restores order', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final z = await _rack(c).add('/k/zed.wav');
      final a = await _rack(c).add('/k/alpha.wav');
      final s = _rack(c).addSynth();
      _rack(c).setInsert(z, 3);
      _rack(c).setColor(z, 2);
      _rack(c).setColor(a, 1);
      final ids = [for (final x in _chs(c)) x.id];
      _rack(c).sortBy(RackSort.name);
      expect(_names(c), ['alpha', 'Musian Synth', 'zed']);
      expect(_ch(c, z).insert, 3);
      await _hist(c).undo();
      expect([for (final x in _chs(c)) x.id], ids);
      _rack(c).sortBy(RackSort.color);
      expect([for (final x in _chs(c)) x.id], [s, a, z]);
      _rack(c).sortBy(RackSort.mixerTrack);
      expect(_chs(c).last.id, z);
      _rack(c).sortBy(RackSort.type);
      expect(_chs(c).last.id, s);
      c.read(rackSelectionProvider.notifier).set({s});
      _rack(c).moveTargets(-1);
      expect(_chs(c)[1].id, s);
      await _hist(c).undo();
      expect(_chs(c).last.id, s);
    });

    test('select unused; groups + filter + group mute', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      final b = await _rack(c).add('/k/b.wav');
      final d = await _rack(c).add('/k/d.wav');
      _rack(c).setStep(a, 0, true);
      _rack(c).selectUnused();
      expect(c.read(rackSelectionProvider), {b, d});
      expect(_rack(c).groupTargets(), isTrue);
      expect([_ch(c, b).group, _ch(c, d).group, _ch(c, a).group], ['Grupo 1', 'Grupo 1', '']);
      c.read(rackGroupFilterProvider.notifier).set('Grupo 1');
      _rack(c).muteGroup();
      expect([_ch(c, a).mute, _ch(c, b).mute, _ch(c, d).mute], [false, true, true]);
      await _hist(c).undo();
      await _hist(c).undo();
      expect(_ch(c, b).group, '');
    });

    test('cut itself toggles cut group = cut by (one undo)', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      _rack(c).toggleCutSelf(a);
      expect((_ch(c, a).samplerParams[SmP.cutGroup], _ch(c, a).samplerParams[SmP.cutBy]), (1.0, 1.0));
      await _hist(c).undo();
      expect(_ch(c, a).samplerParams[SmP.cutGroup], 0);
    });

    test('load sample and insert channel are one undo each', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      await _rack(c).add('/k/b.wav');
      expect(await _rack(c).loadSample(a), isTrue);
      expect(_ch(c, a).path, '/k/snare.wav');
      await _hist(c).undo();
      expect(_ch(c, a).path, '/k/a.wav');
      await _rack(c).insertAfter(a, synth: true);
      expect(_names(c), ['a', 'Musian Synth', 'b']);
      await _hist(c).undo();
      expect(_names(c), ['a', 'b']);
    });
  });

  group('layers', () {
    test('layer triggers its children; cycles refused with a hint', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      final b = _rack(c).addSynth();
      c.read(rackSelectionProvider.notifier).set({a, b});
      final l = _rack(c).addLayer();
      expect(_ch(c, l).isLayer, isTrue);
      expect(_ch(c, l).layerChildren, [a, b]);
      expect(fake.triggers(l), [a, b]);
      final l2 = _rack(c).addLayer(); // children: a, b (layers skipped)
      expect(_rack(c).setLayerChildren(l2, [l]), isTrue);
      expect(fake.triggers(l2), [a, b]);
      expect(_rack(c).setLayerChildren(l, [l2]), isFalse);
      expect(_ch(c, l).layerChildren, [a, b]);
      await _hist(c).undo();
      expect(_ch(c, l2).layerChildren, [a, b]);
    });

    test('deleting a layer child then undo restores the child list exactly (new id remapped)', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      final b = await _rack(c).add('/k/b.wav');
      final d = await _rack(c).add('/k/d.wav');
      c.read(rackSelectionProvider.notifier).set({a, b, d});
      final l = _rack(c).addLayer();
      c.read(rackSelectionProvider.notifier).set({});
      _rack(c).remove(b);
      expect(_ch(c, l).layerChildren, [a, d]);
      expect(fake.layers[l], [a, d]);
      await _hist(c).undo();
      final nb = _rack(c).resolve(b);
      expect(nb, isNot(b));
      expect(_ch(c, l).layerChildren, [a, nb, d]);
      expect(fake.layers[l], [a, nb, d]);
      expect(_names(c), ['a', 'b', 'd', 'Layer']);
    });
  });

  group('document', () {
    test('round trip: step props, layers, groups, colours, lock', () async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final a = await _rack(c).add('/k/a.wav');
      final b = await _rack(c).add('/k/b.wav');
      _rack(c).setStep(a, 1, true);
      _rack(c).applyStepProps(a, {1: const StepProps(pitch: 61, rep: 3, shift: .25)});
      _rack(c).setColor(b, 3);
      _rack(c).toggleLock(b);
      c.read(rackSelectionProvider.notifier).set({a, b});
      _rack(c).groupTargets();
      _rack(c).addLayer();
      final doc = ProjectDocument.fromJson(jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map);
      final j = jsonEncode(doc.toJson());
      expect(j, contains('"stepProps":{"1":{"pitch":61,"shift":0.25,"rep":3}}'));
      expect(j, isNot(contains('"vel"'))); // only non-default fields

      _rack(c).reset();
      await _rack(c).loadFrom(doc, doc.samples);
      final ids = _rack(c).loadedIds;
      final na = ids[a]!, nb = ids[b]!;
      expect(_ch(c, na).propsAt(1), const StepProps(pitch: 61, rep: 3, shift: .25));
      expect((_ch(c, nb).colorIndex, _ch(c, nb).locked, _ch(c, nb).group), (3, true, 'Grupo 1'));
      final layer = _chs(c).last;
      expect(layer.isLayer, isTrue);
      expect(layer.layerChildren, [na, nb]);
      expect(fake.layers[layer.id], [na, nb]);
    });

    test('old document → defaults', () {
      final m = {
        'id': 1,
        'name': 'k',
        'sample': 's',
      };
      final d = ChannelDoc.fromJson(m);
      expect((d.colorIndex, d.group, d.locked, d.layerChildren.isEmpty, d.isLayer), (0, '', false, true, false));
      final p = PatternChannelDoc.fromJson({'channel': 1, 'steps': [true]});
      expect(p.props, isEmpty);
      expect(p.toJson().containsKey('stepProps'), isFalse);
    });
  });

  group('UI', () {
    testWidgets('Ctrl+K and the channel menu open the Graph Editor; drag sets a bar, one undo', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      await _pump(tester, c);
      final id = await _rack(c).add('/k/kick.wav');
      await tester.pumpAndSettle();
      _rack(c).setStep(id, 0, true);
      await tester.pumpAndSettle();
      // Focus the rack, then Ctrl+K.
      await tester.tap(find.byKey(const Key('channelRack')), warnIfMissed: false);
      await _withKey(tester, LogicalKeyboardKey.controlLeft, () async {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      });
      expect(find.byKey(const Key('graphEditor')), findsOneWidget);
      await _withKey(tester, LogicalKeyboardKey.controlLeft, () async {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      });
      expect(find.byKey(const Key('graphEditor')), findsNothing);

      await tester.tap(find.byKey(const Key('chName0')), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Graph Editor'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('graphEditor')), findsOneWidget);

      await tester.tap(find.byKey(const Key('geLane-Vel')));
      await tester.pumpAndSettle();
      final bars = find.byKey(const Key('geBars'));
      final r = tester.getRect(bars);
      final x0 = r.left + kStepWidth / 2;
      double xs(int i) => r.left + stepLeft(i) + kStepWidth / 2;
      final g = await tester.startGesture(Offset(x0, r.bottom - 2));
      await g.moveTo(Offset(x0, r.top + r.height * .75));
      await g.moveTo(Offset(xs(1), r.top + r.height * .5));
      await g.up();
      await tester.pumpAndSettle();
      final v0 = _ch(c, id).propsAt(0).velocity, v1 = _ch(c, id).propsAt(1).velocity;
      expect(v0, closeTo(.25, .05));
      expect(v1, closeTo(.5, .05));
      expect(_hist(c).lastLabel, 'Graph Editor');
      final depth = _hist(c).depth;
      // Right-drag ramp from step 0 (high) to step 3 (low).
      final rg = await tester.startGesture(Offset(x0, r.top + 2), buttons: kSecondaryButton);
      await rg.moveTo(Offset(xs(3), r.bottom - 2));
      await rg.up();
      await tester.pumpAndSettle();
      expect(_hist(c).depth, depth + 1);
      final ramp = [for (var i = 0; i < 4; i++) _ch(c, id).propsAt(i).velocity];
      expect(ramp[0], greaterThan(ramp[1]));
      expect(ramp[1], greaterThan(ramp[2]));
      expect(ramp[2], greaterThan(ramp[3]));
      // Alt+click resets.
      await _withKey(tester, LogicalKeyboardKey.altLeft, () async {
        await tester.tapAt(Offset(x0, r.top + 5));
      });
      expect(_ch(c, id).propsAt(0).velocity, kStepDefaultVelocity);
      await _hist(c).undo();
      expect(_ch(c, id).propsAt(0).velocity, isNot(kStepDefaultVelocity));
    });

    testWidgets('LED: click mute, right/Ctrl solo, Shift lock, Alt group mute', (tester) async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      await _pump(tester, c);
      final a = await _rack(c).add('/k/a.wav');
      final b = await _rack(c).add('/k/b.wav');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chLed0')));
      await tester.pumpAndSettle();
      expect(_ch(c, a).mute, isTrue);
      await tester.tap(find.byKey(const Key('chLed0')));
      await tester.tap(find.byKey(const Key('chLed1')), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(_ch(c, b).solo, isTrue);
      await _withKey(tester, LogicalKeyboardKey.controlLeft, () => tester.tap(find.byKey(const Key('chLed1'))));
      expect(_ch(c, b).solo, isFalse);
      await _withKey(tester, LogicalKeyboardKey.shiftLeft, () => tester.tap(find.byKey(const Key('chLed1'))));
      expect(_ch(c, b).locked, isTrue);
      expect(_ch(c, b).mute, isFalse);
      await _withKey(tester, LogicalKeyboardKey.altLeft, () => tester.tap(find.byKey(const Key('chLed0'))));
      expect((_ch(c, a).mute, _ch(c, b).mute), (true, false));
    });

    testWidgets('rack menu commands and Alt shortcuts act only when the rack is focused', (tester) async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      await _pump(tester, c);
      final a = await _rack(c).add('/k/a.wav');
      await _rack(c).add('/k/b.wav');
      await tester.pumpAndSettle();
      // Selection light toggles rack selection.
      await tester.tap(find.byKey(const Key('chSel0')));
      await tester.pumpAndSettle();
      expect(c.read(rackSelectionProvider), {a});
      await tester.tap(find.byKey(const Key('channelRack')), warnIfMissed: false);
      await _withKey(tester, LogicalKeyboardKey.altLeft, () => tester.sendKeyEvent(LogicalKeyboardKey.keyC));
      await tester.pumpAndSettle();
      expect(_names(c), ['a', 'a', 'b']);
      await _withKey(tester, LogicalKeyboardKey.altLeft, () => tester.sendKeyEvent(LogicalKeyboardKey.keyG));
      expect(_ch(c, a).group, 'Grupo 1');
      await _withKey(tester, LogicalKeyboardKey.altLeft, () => tester.sendKeyEvent(LogicalKeyboardKey.delete));
      expect(_names(c), ['a', 'b']);

      // Rack menu.
      await tester.tap(find.byKey(const Key('rackMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ordenar por nome'));
      await tester.pumpAndSettle();
      expect(_names(c), ['a', 'b']);
      await tester.tap(find.byKey(const Key('rackMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Selecionar não usados'));
      await tester.pumpAndSettle();
      expect(c.read(rackSelectionProvider).length, 2);

      // Group filter: "Todos" then a group hides the others.
      c.read(rackSelectionProvider.notifier).set({_chs(c).last.id});
      _rack(c).groupTargets();
      await tester.pumpAndSettle();
      c.read(rackGroupFilterProvider.notifier).set('Grupo 1');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chLed1')), findsNothing);
      expect(find.text('b'), findsOneWidget);
      expect(find.text('a'), findsNothing);
    });

    testWidgets('channel menu: clone, rotate, cut itself, color, layer children', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      await _pump(tester, c);
      final a = await _rack(c).add('/k/a.wav');
      _rack(c).setStep(a, 0, true);
      await tester.pumpAndSettle();
      Future<void> menu(int row, String item) async {
        await tester.tap(find.byKey(Key('chName$row')), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text(item).last);
        await tester.pumpAndSettle();
      }

      await menu(0, 'Girar para a direita');
      expect(_ch(c, a).steps[1], isTrue);
      await menu(0, 'Cortar a si mesmo');
      expect(_ch(c, a).samplerParams[SmP.cutGroup], 1);
      await menu(0, 'Clonar');
      expect(_names(c), ['a', 'a']);
      c.read(rackSelectionProvider.notifier).set({a});
      await tester.tap(find.byKey(const Key('rackMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Adicionar Layer'));
      await tester.pumpAndSettle();
      final l = _chs(c).last;
      expect(l.isLayer, isTrue);
      expect(l.layerChildren, [a]);
      expect(find.byKey(const Key('chLayerIcon2')), findsOneWidget);
      c.read(rackSelectionProvider.notifier).set({_chs(c)[1].id});
      await menu(2, 'Filhos: canais selecionados');
      expect(_ch(c, l.id).layerChildren, [_chs(c)[1].id]);
      expect(c.read(automationsProvider), isEmpty);
    });
  });

  group('fix round', () {
    test('menu add sample / add synth are one undo step each', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      expect(await _rack(c).addFromPicker(), isTrue);
      _rack(c).addSynthUndoable();
      expect(_names(c), ['snare', 'Musian Synth']);
      await _hist(c).undo();
      expect(_names(c), ['snare']);
      await _hist(c).undo();
      expect(_names(c), isEmpty);
      _hist(c).redo();
      await pumpEventQueue();
      expect(_names(c), ['snare']);
    });

    testWidgets('Graph Editor bars line up with the step pads; 32 steps, narrow width', (tester) async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      await _pump(tester, c);
      tester.view.physicalSize = const Size(900, 900);
      await tester.pumpAndSettle();
      final id = await _rack(c).add('/k/kick.wav');
      c.read(patternsProvider.notifier).applyLength(c.read(patternsProvider).current, 32);
      c.read(selectedChannelProvider.notifier).select(id);
      c.read(graphEditorProvider.notifier).open();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final i in [0, 3, 4, 31]) {
        await tester.ensureVisible(find.byKey(Key('step0_$i')));
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(Key('geValue$i'))).left,
            closeTo(tester.getRect(find.byKey(Key('step0_$i'))).left, .01));
      }
      await tester.ensureVisible(find.byKey(const Key('step0_20')));
      await tester.pumpAndSettle();
      final r = tester.getRect(find.byKey(const Key('geBars')));
      final x = tester.getCenter(find.byKey(const Key('step0_20'))).dx;
      await tester.tapAt(Offset(x, r.top + r.height * .25));
      await tester.pumpAndSettle();
      expect(_ch(c, id).propsAt(20).velocity, closeTo(.75, .05));
      expect(_ch(c, id).props.keys, [20]);
    });
  });
}

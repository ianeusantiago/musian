import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_groups.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/mixer_view.dart';
import 'package:musian/state/preset_store.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/mixer/delay_button.dart';
import 'package:musian/ui/mixer/meter.dart';
import 'package:musian/ui/mixer/slot_menu.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

/// Presets in memory: widget tests do no real I/O.
class _MemStore extends PresetStore {
  _MemStore() : super(() async => '');
  final files = <String, Preset>{};
  @override
  Future<List<Preset>> list(PresetKind kind, String type) async => [
        for (final x in files.values) if (x.kind == kind && x.type == type) x,
      ]..sort((a, b) => a.name.compareTo(b.name));
  @override
  Future<PresetSave> save(PresetKind kind, String type, String name, Map<String, Object?> data,
      {bool replace = false}) async {
    final path = '$type/$name.musianpreset';
    if (files.containsKey(path) && !replace) return PresetSave.exists;
    files[path] = Preset(path: path, kind: kind, type: type, data: {'params': const <double>[], ...data});
    return PresetSave.saved;
  }

  @override
  Future<bool> delete(String path) async => files.remove(path) != null;
}

class _Env {
  _Env(this.tester);
  final WidgetTester tester;
  final fake = FakeEngine();
  final store = _MemStore();
  late final ProviderContainer c;

  Mixer get mx => c.read(mixerProvider.notifier);
  InsertModel ins(int i) => c.read(mixerProvider)[i];
  int get depth => c.read(historyProvider.notifier).depth;
  Future<void> undo() async {
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
  }

  static Future<_Env> open(WidgetTester tester, {int sel = 0}) async {
    final e = _Env(tester);
    e.c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(e.fake),
      presetStoreProvider.overrideWithValue(e.store),
    ]);
    addTearDown(e.c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: e.c, child: const MusianApp()));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pumpAndSettle();
    if (sel != 0) {
      e.c.read(selectedInsertProvider.notifier).select(sel);
      await tester.pumpAndSettle();
    }
    return e;
  }

  Future<void> right(Finder f) async {
    await tester.tap(f, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
  }

  Future<void> tap(Finder f) async {
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> withKey(LogicalKeyboardKey k, Future<void> Function() f) async {
    await tester.sendKeyDownEvent(k);
    await f();
    await tester.sendKeyUpEvent(k);
    await tester.pumpAndSettle();
  }

  Future<void> wheel(Finder f, double dy) async {
    final p = TestPointer(1, PointerDeviceKind.mouse)..hover(tester.getCenter(f));
    await tester.sendEventToBinding(p.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }
}

Finder _k(String s) => find.byKey(Key(s));

void main() {
  testWidgets('only the strips on screen are built; selecting one far away scrolls to it', (tester) async {
    final e = await _Env.open(tester);
    expect(_k('mixStrip0'), findsOneWidget);
    expect(_k('mixStrip1'), findsOneWidget);
    expect(_k('mixStrip64'), findsNothing);
    e.c.read(selectedInsertProvider.notifier).select(64);
    await tester.pumpAndSettle();
    expect(_k('mixStrip64').hitTestable(), findsOneWidget);
    expect(_k('mixStrip1'), findsNothing);
    expect(_k('mixStrip0'), findsOneWidget); // Master stays
    e.c.read(selectedInsertProvider.notifier).select(1);
    await tester.pumpAndSettle();
    expect(_k('mixStrip1').hitTestable(), findsOneWidget);
  });

  testWidgets('a name being typed survives scrolling away; a fader drag is recorded', (tester) async {
    final e = await _Env.open(tester);
    await tester.tap(_k('mixName2'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(_k('mixName2'));
    await tester.pumpAndSettle();
    await tester.enterText(_k('mixNameField'), 'Voz');
    e.c.read(selectedInsertProvider.notifier).select(60);
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(e.ins(2).name, 'Voz');

    e.c.read(selectedInsertProvider.notifier).select(1);
    await tester.pumpAndSettle();
    final depth = e.depth;
    final g = await tester.startGesture(tester.getCenter(_k('mixFader3')));
    await g.moveBy(const Offset(0, 40));
    final v = e.ins(3).volume;
    expect(v, lessThan(0.8));
    e.c.read(selectedInsertProvider.notifier).select(60);
    await tester.pumpAndSettle();
    expect(_k('mixFader3'), findsNothing);
    await g.moveBy(const Offset(0, 40));
    await g.up();
    await tester.pumpAndSettle();
    expect((e.ins(3).volume, e.depth), (v, depth + 1));
    await e.undo();
    expect(e.ins(3).volume, 0.8);
  });

  testWidgets('wheel and double-click on a strip knob can be undone', (tester) async {
    final e = await _Env.open(tester);
    await e.wheel(_k('mixPan1'), -20);
    await e.wheel(_k('mixPan1'), -20);
    expect([e.ins(1).pan, e.depth], [closeTo(0.08, 1e-9), 1]);
    await tester.tap(_k('mixPan1'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(_k('mixPan1'));
    await tester.pumpAndSettle();
    expect((e.ins(1).pan, e.depth), (0, 2));
    await e.undo();
    await e.undo();
    expect(e.ins(1).pan, 0);
  });

  testWidgets('delay clock: grey and blue, drag, wheel, typed ms', (tester) async {
    final e = await _Env.open(tester);
    Color? color() =>
        tester.widget<Icon>(find.descendant(of: _k('mixDelay1'), matching: find.byIcon(Icons.schedule))).color;
    expect(color(), isNot(kDelayBlue));
    await tester.drag(_k('mixDelay1'), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect((e.fake.insertDelay[1], e.depth, color()), (20, 1, kDelayBlue));
    await e.wheel(_k('mixDelay1'), -20);
    await e.wheel(_k('mixDelay1'), -20);
    expect((e.fake.insertDelay[1], e.depth), (22, 2));
    await tester.tap(_k('mixDelay1'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(_k('mixDelay1'));
    await tester.pumpAndSettle();
    await tester.enterText(_k('promptField'), '12,5 ms');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((e.fake.insertDelay[1], e.depth), (12.5, 3));
    expect(parseDelay('abc'), isNull);
    // Undo in the middle of a drag.
    final g = await tester.startGesture(tester.getCenter(_k('mixDelay1')));
    await g.moveBy(const Offset(0, -50));
    await e.undo();
    await g.moveBy(const Offset(0, -50));
    await g.up();
    await tester.pumpAndSettle();
    expect((e.fake.insertDelay[1], e.depth), (22, 2));
  });

  testWidgets('LED: Shift locks, Alt solos with routing, right button does not open the strip menu', (tester) async {
    final e = await _Env.open(tester);
    await e.withKey(LogicalKeyboardKey.shiftLeft, () => tester.tap(_k('mixLed3')));
    expect((e.ins(3).locked, e.ins(3).mute), (true, false));
    expect(_k('mixLock3'), findsOneWidget);
    e.mx.toggleSolo(5);
    await e.withKey(LogicalKeyboardKey.altLeft, () => tester.tap(_k('mixLed2')));
    expect([for (final m in e.c.read(mixerProvider)) if (m.solo) m.index], [2]);
    await e.right(_k('mixLed4'));
    expect(e.ins(4).solo, isTrue);
    expect(_k('insertLook'), findsNothing);
  });

  testWidgets('EQ: right-drag changes the width, a right-click offers widths', (tester) async {
    final e = await _Env.open(tester, sel: 1);
    e.mx.applyEq(1, 1, const EqBand(1000, 6));
    await tester.pumpAndSettle();
    final g = await tester.startGesture(tester.getCenter(_k('eqHandle1')), buttons: kSecondaryButton);
    await g.moveBy(const Offset(5, -40));
    await g.up();
    await tester.pumpAndSettle();
    expect(e.ins(1).eq[1].q, closeTo(1.4, 1e-9)); // 40 px up: twice the Q
    expect((e.ins(1).eq[1].freq, e.ins(1).eq[1].gain, e.depth), (1000, 6, 1));
    expect(e.fake.insertEqQ[(1, 1)], closeTo(1.4, 1e-9));
    // Frequency, gain and the slider keep it.
    await tester.drag(_k('eqHandle1'), const Offset(20, 10));
    await tester.drag(_k('eqGain1'), const Offset(0, 10));
    await tester.pumpAndSettle();
    expect([e.ins(1).eq[1].q, e.depth], [closeTo(1.4, 1e-9), 3]);
    await e.right(_k('eqHandle1'));
    await e.tap(find.text('Muito estreita (Q 8.0)'));
    expect(e.fake.insertEqQ[(1, 1)], 8);
    await e.wheel(_k('eqHandle1'), 20);
    expect(e.ins(1).eq[1].q, closeTo(8 / 1.1, 1e-9));
    await e.undo();
    await e.undo();
    expect(e.ins(1).eq[1].q, closeTo(1.4, 1e-9));
  });

  testWidgets('send knob menu: pre-fader, automation, sidechain, remove', (tester) async {
    final e = await _Env.open(tester, sel: 1);
    await e.tap(_k('mixSendArrow3'));
    await e.right(_k('mixSendKnob3'));
    await e.tap(_k('sendPre'));
    expect(e.fake.preSends, {(1, 3)});
    expect(_k('mixSendPre3'), findsOneWidget);
    await e.right(_k('mixSendKnob3'));
    await e.tap(_k('sendAutomate'));
    expect(e.c.read(automationsProvider).single.target, const AutoTarget(kAutoSendLevel, 1, 3));
    expect(e.c.read(automationsProvider).single.points.first.v, closeTo(0.8, 1e-9));
    await e.right(_k('mixSendKnob3'));
    await e.tap(_k('sendSc'));
    expect(e.ins(1).sends[3], const SendLink(0, sidechain: true, pre: true));
    await e.right(_k('mixSendArrow3'));
    await e.tap(_k('sendRemove'));
    expect(e.ins(1).sends, isEmpty);
    expect(e.c.read(automationsProvider), isEmpty);
  });

  group('a slot drag cut short', () {
    Future<(_Env, TestGesture)> dragging(WidgetTester tester) async {
      final e = await _Env.open(tester, sel: 1);
      e.mx.setFx(1, 0, 3);
      e.mx.setFx(1, 1, 2);
      e.mx.moveFx(1, 0, 1); // 2, 3
      await tester.pumpAndSettle();
      final g = await tester.startGesture(tester.getCenter(_k('fxSlot0')), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(0, 25));
      await g.moveBy(const Offset(0, 35));
      await tester.pump();
      expect(e.c.read(fxSlotDragProvider), isNotNull);
      return (e, g);
    }

    List<int> types(_Env e) => [for (final s in e.ins(1).slots.take(5)) s.type];

    Future<void> release(WidgetTester tester, _Env e, TestGesture g) async {
      expect(e.c.read(fxSlotDragProvider), isNull); // no highlight, before the release already
      await g.moveBy(const Offset(0, 20));
      await tester.pump();
      expect(e.c.read(fxSlotDragProvider), isNull);
      await g.up();
      await tester.pumpAndSettle();
    }

    testWidgets('by undo: only the undo happens and redo survives', (tester) async {
      final (e, g) = await dragging(tester);
      await e.undo();
      await release(tester, e, g);
      expect(types(e), [3, 2, 0, 0, 0]);
      expect((e.depth, e.c.read(historyProvider).canRedo), (2, true));
      await e.c.read(historyProvider.notifier).redo();
      expect(types(e), [2, 3, 0, 0, 0]);
    });

    testWidgets('by redo', (tester) async {
      final e = await _Env.open(tester, sel: 1);
      e.mx.setFx(1, 0, 3);
      e.mx.moveFx(1, 0, 1);
      await e.undo();
      final g = await tester.startGesture(tester.getCenter(_k('fxSlot0')), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(0, 45));
      await g.moveBy(const Offset(0, 25));
      await e.c.read(historyProvider.notifier).redo();
      await tester.pumpAndSettle();
      await release(tester, e, g);
      expect((types(e), e.depth).toString(), ([0, 3, 0, 0, 0], 2).toString());
    });

    testWidgets('by undo that removes the effect', (tester) async {
      final e = await _Env.open(tester, sel: 1);
      e.mx.setFx(1, 0, 3);
      await tester.pumpAndSettle();
      final g = await tester.startGesture(tester.getCenter(_k('fxSlot0')), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(0, 45));
      await g.moveBy(const Offset(0, 25));
      await e.undo();
      await release(tester, e, g);
      expect((e.depth, e.c.read(historyProvider).canRedo), (0, true));
    });

    testWidgets('by removing the effect', (tester) async {
      final (e, g) = await dragging(tester);
      e.mx.removeFx(1, 0);
      await tester.pumpAndSettle();
      await release(tester, e, g);
      expect((types(e), e.depth).toString(), ([0, 3, 0, 0, 0], 4).toString());
    });

    testWidgets('by closing the window or choosing another insert', (tester) async {
      final (e, g) = await dragging(tester);
      e.c.read(selectedInsertProvider.notifier).select(2);
      await tester.pumpAndSettle();
      await release(tester, e, g);
      e.c.read(selectedInsertProvider.notifier).select(1);
      await tester.pumpAndSettle();
      final g2 = await tester.startGesture(tester.getCenter(_k('fxSlot0')), kind: PointerDeviceKind.mouse);
      await g2.moveBy(const Offset(0, 45));
      await g2.moveBy(const Offset(0, 25));
      e.c.read(windowManagerProvider.notifier).close(WindowKind.mixer);
      await tester.pumpAndSettle();
      await release(tester, e, g2);
      expect((types(e), e.depth).toString(), ([2, 3, 0, 0, 0], 3).toString());
      // Nothing is left behind for the next undo.
      await e.undo();
      expect(types(e), [3, 2, 0, 0, 0]);
    });
  });

  testWidgets('Shift+wheel follows the effect; one undo step per run', (tester) async {
    final e = await _Env.open(tester, sel: 1);
    e.mx.setFx(1, 0, 3);
    e.mx.setFx(1, 1, 2);
    e.c.read(automationsProvider.notifier).createClip(const AutoTarget(kAutoFxParam, 1, 0, 0), 'x', .5);
    await tester.pumpAndSettle();
    final depth = e.depth;
    List<int> types() => [for (final s in e.ins(1).slots.take(5)) s.type];
    AutoTarget auto() => e.c.read(automationsProvider).single.target;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(_k('fxSlot0')));
    addTearDown(mouse.removePointer);
    await tester.pump();
    Future<void> notch(double dy, [String at = 'fxSlot0']) =>
        e.withKey(LogicalKeyboardKey.shiftLeft, () => e.wheel(_k(at), dy));
    await notch(20);
    await notch(20);
    await notch(20);
    expect((types(), e.depth).toString(), ([2, 0, 0, 3, 0], depth + 1).toString());
    expect(auto(), const AutoTarget(kAutoFxParam, 1, 3, 0));
    await notch(-20);
    expect((types(), e.depth).toString(), ([2, 0, 3, 0, 0], depth + 1).toString());
    await e.undo();
    expect((types(), e.depth).toString(), ([3, 2, 0, 0, 0], depth).toString());
    expect(auto(), const AutoTarget(kAutoFxParam, 1, 0, 0));
    await e.c.read(historyProvider.notifier).redo();
    await tester.pumpAndSettle();
    expect(types(), [2, 0, 3, 0, 0]);
    // After undo/redo, or leaving the slot, the next notch takes what is under the mouse.
    await notch(20);
    expect((types(), e.depth).toString(), ([0, 2, 3, 0, 0], depth + 2).toString());
    await mouse.moveTo(tester.getCenter(_k('fxSlot2')));
    await tester.pump();
    await notch(20, 'fxSlot2');
    expect((types(), e.depth).toString(), ([0, 2, 0, 3, 0], depth + 3).toString());
    // Past the end nothing else moves.
    for (var k = 0; k < 12; k++) {
      await notch(20, 'fxSlot2');
    }
    expect((e.ins(1).slots[9].type, e.ins(1).slots[1].type, e.depth), (3, 2, depth + 3));
  });

  testWidgets('preset arrows go through equal presets', (tester) async {
    final e = await _Env.open(tester, sel: 1);
    e.mx.setFx(1, 0, 3);
    for (final (name, v) in [('A', .1), ('B', .1), ('C', .2)]) {
      await e.store.save(PresetKind.effect, 'fx3', name, {'params': [v, v, v, v], 'mix': 1});
    }
    e.c.read(windowManagerProvider.notifier).openEffect(1, 0);
    await tester.pumpAndSettle();
    final seen = <String?>[];
    for (final k in ['Next', 'Next', 'Next', 'Next', 'Prev', 'Prev', 'Prev']) {
      await e.tap(_k('fxPreset$k'));
      seen.add(e.c.read(hintProvider)?.split(' ').last);
    }
    expect(seen, ['A', 'B', 'C', 'A', 'C', 'B', 'A']);
    e.mx.nudgeFxParam(1, 0, 0, .9); // changed by hand: starts over
    await e.tap(_k('fxPresetNext'));
    expect(e.c.read(hintProvider), 'Preset: A');
  });

  testWidgets('saving a preset tells the name of the file', (tester) async {
    final e = await _Env.open(tester, sel: 1);
    e.mx.setFx(1, 0, 3);
    await tester.pumpAndSettle();
    await e.right(_k('fxSlot0'));
    await e.tap(find.text('Presets'));
    await e.tap(_k('presetSave'));
    await tester.enterText(_k('promptField'), 'Sala 1/2.');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(e.c.read(hintProvider), 'Preset salvo: Sala 1_2');
  });

  group('slots', () {
    testWidgets('dragging a slot moves it; cut short it moves nothing', (tester) async {
      final e = await _Env.open(tester, sel: 1);
      e.mx.setFx(1, 0, 3);
      e.mx.setFx(1, 1, 2);
      await tester.pumpAndSettle();
      await tester.drag(_k('fxSlot0'), const Offset(0, 65), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect([for (final s in e.ins(1).slots.take(4)) s.type], [2, 0, 0, 3]);
      expect(e.depth, 3);
      final g = await tester.startGesture(tester.getCenter(_k('fxSlot0')), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(0, 25));
      await g.moveBy(const Offset(0, 25));
      e.c.read(windowManagerProvider.notifier).close(WindowKind.mixer);
      await tester.pumpAndSettle();
      await g.up();
      await tester.pumpAndSettle();
      expect(e.ins(1).slots[0].type, 2);
      expect(e.depth, 3);
    });

    testWidgets('menu: colour, copy, paste, defaults, state B', (tester) async {
      final e = await _Env.open(tester, sel: 1);
      e.mx.setFx(1, 0, 3);
      e.mx.nudgeFxParam(1, 0, 0, 0.9);
      await tester.pumpAndSettle();
      await e.right(_k('fxSlot0'));
      await e.tap(find.text('Cor'));
      await e.tap(_k('fxColor2'));
      expect(e.ins(1).slots[0].colorIndex, 2);
      expect(_k('fxColorBar0'), findsOneWidget);
      await e.right(_k('fxSlot0'));
      await e.tap(find.text('Copiar'));
      await e.right(_k('fxSlot4'));
      await e.tap(find.text('Colar'));
      expect(e.ins(1).slots[4], e.ins(1).slots[0]);
      await e.right(_k('fxSlot0'));
      await e.tap(find.text('Estado B'));
      await e.tap(_k('fxCompare'));
      expect(e.ins(1).slots[0].onB, isTrue);
      expect(_k('fxOnB0'), findsOneWidget);
      await e.right(_k('fxSlot0'));
      await e.tap(find.text('Restaurar padrão'));
      expect(e.fake.fxParams[(1, 0)], fxType(3)!.defaults);
      expect(e.ins(1).slots[0].other!.params[0], 0.9);
    });

    testWidgets('presets: save, replace after asking, arrows in the window header, delete', (tester) async {
      final e = await _Env.open(tester, sel: 1);
      e.mx.setFx(1, 0, 3);
      Future<void> save(String name) async {
        await tester.pumpAndSettle();
        await e.right(_k('fxSlot0'));
        await e.tap(find.text('Presets'));
        await e.tap(_k('presetSave'));
        await tester.enterText(_k('promptField'), name);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }

      e.mx.nudgeFxParam(1, 0, 0, 0.1);
      await save('A');
      e.mx.nudgeFxParam(1, 0, 0, 0.6);
      await save('B');
      e.mx.nudgeFxParam(1, 0, 0, 0.7);
      await save('B');
      expect(e.store.files['fx3/B.musianpreset']!.params[0], 0.6);
      await e.tap(find.text('Substituir'));
      expect(e.store.files['fx3/B.musianpreset']!.params[0], 0.7);

      e.c.read(windowManagerProvider.notifier).openEffect(1, 0);
      await tester.pumpAndSettle();
      final depth = e.depth;
      await e.tap(_k('fxPresetNext')); // from B round to A
      expect((e.ins(1).slots[0].params[0], e.depth), (0.1, depth + 1));
      expect(e.c.read(windowManagerProvider.notifier).effectTarget, (1, 0));
      await e.tap(_k('fxPresetPrev'));
      expect(e.ins(1).slots[0].params[0], 0.7);
      expect(e.c.read(hintProvider), 'Preset: B');
      await e.undo();
      expect(e.ins(1).slots[0].params[0], 0.1);
      e.c.read(windowManagerProvider.notifier).close(WindowKind.effect);
      await tester.pumpAndSettle();

      await e.right(_k('fxSlot0'));
      await e.tap(find.text('Presets'));
      await e.tap(_k('preset-B'));
      expect(e.ins(1).slots[0].params[0], 0.7);
      await e.right(_k('fxSlot0'));
      await e.tap(find.text('Presets'));
      await e.tap(_k('presetDelete'));
      await e.tap(_k('presetDelete-A'));
      expect(e.store.files, hasLength(2)); // asks first
      await e.tap(find.text('Apagar').last);
      expect(e.store.files.keys, ['fx3/B.musianpreset']);
    });

    testWidgets('toggle switches of an effect get the automation menu', (tester) async {
      final e = await _Env.open(tester, sel: 1);
      e.mx.setFx(1, 0, 16);
      e.c.read(windowManagerProvider.notifier).openEffect(1, 0);
      await tester.pumpAndSettle();
      await e.right(_k('fxSwitch3'));
      await e.tap(find.text('Criar clipe de automação'));
      expect(e.c.read(automationsProvider).single.target, const AutoTarget(kAutoFxParam, 1, 0, 3));
      await e.tap(_k('fxSwitch3'));
      expect(e.fake.fxParams[(1, 0)]![3], 1);
    });
  });

  testWidgets('track preset from the strip menu; routing stays', (tester) async {
    final e = await _Env.open(tester, sel: 1);
    e.mx.setFx(1, 0, 3);
    e.mx.setVolume(1, 0.3);
    await tester.pumpAndSettle();
    await e.right(_k('mixName1'));
    await e.tap(find.text('Presets'));
    await e.tap(_k('presetSave'));
    await tester.testTextInput.receiveAction(TextInputAction.done); // suggested name
    await tester.pumpAndSettle();
    await e.right(_k('mixName2'));
    await e.tap(find.text('Presets'));
    await e.tap(_k('preset-Insert 1'));
    expect((e.ins(2).volume, e.ins(2).slots[0].type, e.ins(2).name), (0.3, 3, 'Insert 2'));
  });

  testWidgets('"C" mirrors the selected insert: name and meter', (tester) async {
    final e = await _Env.open(tester);
    Finder inC(Finder f) => find.descendant(of: _k('mixCurrent'), matching: f);
    expect(inC(find.text('Master')), findsOneWidget);
    await e.tap(_k('mixName2'));
    expect(inC(find.text('Insert 2')), findsOneWidget);
    e.c.read(mixerMetersProvider).update(Float32List(kInsertCount * 2)..[4] = 0.5, const Duration(milliseconds: 33));
    await tester.pump();
    expect(tester.widget<MixerMeter>(inC(find.byType(MixerMeter))).left, 0.5);
    expect(inC(find.byType(GestureDetector)), findsNothing); // shows only
  });

  testWidgets('docks: left and right stay while the centre scrolls; many shrink and scroll', (tester) async {
    final e = await _Env.open(tester);
    await e.right(_k('mixName3'));
    await e.tap(_k('insertDock-left'));
    e.mx.setDock(5, InsertDock.right);
    e.c.read(selectedInsertProvider.notifier).select(64);
    await tester.pumpAndSettle();
    expect(find.descendant(of: _k('mixDockLeft'), matching: _k('mixStrip3')), findsOneWidget);
    expect(find.descendant(of: _k('mixDockRight'), matching: _k('mixStrip5')), findsOneWidget);
    expect(find.descendant(of: _k('mixCentre'), matching: _k('mixStrip64')), findsOneWidget);
    for (var i = 10; i < 30; i++) {
      e.mx.setDock(i, i.isEven ? InsertDock.left : InsertDock.right);
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(_k('mixCentre')).width, greaterThan(100));
    for (var i = 1; i < kInsertCount; i++) {
      e.mx.setDock(i, InsertDock.left); // an empty centre
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('layouts and Alt+W; no overflow in any size', (tester) async {
    final e = await _Env.open(tester, sel: 1);
    expect(_k('mixSep1'), findsOneWidget);
    await e.tap(_k('mixLayout'));
    await e.tap(_k('mixLayout-compact'));
    expect(_k('mixSep1'), findsNothing);
    final compact = tester.getSize(_k('mixStrip1')).width;
    await e.tap(_k('mixLayout'));
    await e.tap(_k('mixLayout-extra'));
    expect(tester.getSize(_k('mixStrip1')).width, greaterThan(compact * 2));
    expect(tester.widget<Text>(_k('mixDb1')).data, '−1.9 dB');
    await e.tap(_k('mixName1'));
    await e.withKey(LogicalKeyboardKey.altLeft, () => tester.sendKeyEvent(LogicalKeyboardKey.keyW));
    expect(e.c.read(mixerViewProvider).wave, isTrue);
    final painters = find.descendant(of: _k('mixMeter1'), matching: find.byType(CustomPaint));
    expect(tester.widget<CustomPaint>(painters.first).painter, isA<WaveMeterPainter>());
    e.mx.applyLook(1, (name: 'Nome comprido', colorIndex: 1, icon: 'mic'));
    e.mx.applyLock(1, true);
    e.mx.toggleSend(1, 2);
    e.mx.toggleSendPre(1, 2);
    final wm = e.c.read(windowManagerProvider.notifier);
    for (final l in MixerLayout.values) {
      e.c.read(mixerViewProvider.notifier).setLayout(l);
      for (final w in [1200.0, 700.0, 480.0, 380.0]) {
        wm.resize(WindowKind.mixer, Size(w, 560), const Size(1400, 800));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$l $w');
      }
    }
  });

  testWidgets('F2 and the middle button edit name, colour and icon in one step', (tester) async {
    final e = await _Env.open(tester);
    await e.tap(_k('mixName2'));
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    await tester.enterText(_k('mixNameField'), 'Voz');
    await e.tap(_k('lookColor1'));
    await e.tap(_k('lookIcon-mic'));
    await e.tap(find.text('Aplicar'));
    expect((e.ins(2).look, e.depth), ((name: 'Voz', colorIndex: 1, icon: 'mic'), 1));
    await tester.tap(_k('mixName3'), buttons: kMiddleMouseButton);
    await tester.pumpAndSettle();
    expect(_k('mixNameField'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect((_k('mixNameField').evaluate().length, e.depth), (0, 1));
    await e.undo();
    expect(e.ins(2).look, (name: 'Insert 2', colorIndex: null, icon: null));
  });

  testWidgets('Alt+arrows move the insert and the selection; Ctrl+Shift+L routes channels in a row', (tester) async {
    final e = await _Env.open(tester);
    final rack = e.c.read(channelRackProvider.notifier);
    for (var k = 0; k < 4; k++) {
      rack.addSynthUndoable();
    }
    final ids = [for (final c in e.c.read(channelRackProvider)) c.id];
    await tester.pumpAndSettle();
    await e.tap(_k('mixName2'));
    e.mx.rename(2, 'Voz');
    await e.withKey(LogicalKeyboardKey.altLeft, () => tester.sendKeyEvent(LogicalKeyboardKey.arrowRight));
    expect((e.ins(3).name, e.c.read(selectedInsertProvider)), ('Voz', 3));
    await e.withKey(LogicalKeyboardKey.altLeft, () => tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft));
    expect((e.ins(2).name, e.c.read(selectedInsertProvider)), ('Voz', 2));

    Future<void> route() => e.withKey(LogicalKeyboardKey.controlLeft,
        () => e.withKey(LogicalKeyboardKey.shiftLeft, () => tester.sendKeyEvent(LogicalKeyboardKey.keyL)));
    List<int> inserts() => [for (final c in e.c.read(channelRackProvider)) c.insert];
    e.c.read(selectedChannelProvider.notifier).select(ids[1]);
    final depth = e.depth;
    await route();
    expect((inserts().join(), e.depth), ('0234', depth + 1));
    await e.undo();
    expect(inserts().join(), '0000');
    e.c.read(rackSelectionProvider.notifier).set({ids[3], ids[0]});
    await route();
    expect(inserts().join(), '2003');
    e.c.read(selectedInsertProvider.notifier).select(64);
    await route();
    expect(inserts().join(','), '64,0,0,3');
    expect(e.c.read(hintProvider), contains('1 sem insert livre'));
  });
}

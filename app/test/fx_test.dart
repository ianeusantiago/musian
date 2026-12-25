import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) =>
    ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

/// Opens the Mixer with Insert 2 selected.
Future<void> _mixerOn2(WidgetTester tester, ProviderContainer c) async {
  await _pump(tester, c);
  await tester.sendKeyEvent(LogicalKeyboardKey.f9);
  await tester.pumpAndSettle();
  c.read(selectedInsertProvider.notifier).select(2);
  await tester.pumpAndSettle();
}

Finder _k(String s) => find.byKey(Key(s));

Future<void> _pick(WidgetTester tester, int slot, String name) async {
  await tester.tap(_k('fxSlot$slot'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(name).last);
  await tester.pumpAndSettle();
}

Future<void> _menu(WidgetTester tester, int slot, String item) async {
  await tester.tap(_k('fxSlot$slot'), buttons: kSecondaryButton);
  await tester.pumpAndSettle();
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

Future<void> _undo(WidgetTester tester, ProviderContainer c) async {
  await c.read(historyProvider.notifier).undo();
  await tester.pumpAndSettle();
}

Future<void> _redo(WidgetTester tester, ProviderContainer c) async {
  c.read(historyProvider.notifier).redo();
  await tester.pumpAndSettle();
}

void main() {
  group('catalog formats', () {
    String f(int type, int p, double v) => fxType(type)!.params[p].format(v);

    test('filter', () {
      expect(f(1, 0, 0), 'LP');
      expect(f(1, 0, 0.5), 'HP');
      expect(f(1, 0, 1), 'BP');
      expect(f(1, 1, 1), '20.0 kHz');
      expect(f(1, 1, 0), '20 Hz');
      expect(f(1, 2, 0.0218), 'Q 0.71');
    });

    test('delay note values, %, kHz', () {
      expect([for (var k = 0; k <= 8; k++) f(2, 0, k / 8)], kDelaySteps);
      expect(f(2, 0, 0.5), '1/8.');
      expect(f(2, 1, 0.421), '40 %');
      expect(f(2, 2, 1), 'Ligado');
      expect(f(2, 3, 0.694), '8.00 kHz');
    });

    test('reverb, compressor, limiter, distortion defaults', () {
      expect(f(3, 2, 0.05), '10 ms');
      expect(f(3, 0, 0.6), '60 %');
      expect(f(4, 0, 0.7), '-18.0 dB');
      expect(f(4, 1, 0.1579), '4.0:1');
      expect(f(4, 2, 0.6667), '10 ms');
      expect(f(4, 3, 0.5396), '120 ms');
      expect(f(5, 0, 0.975), '-0.3 dB');
      expect(f(5, 1, 0.6295), '50 ms');
      expect(f(6, 0, 0.3333), '12.0 dB');
      expect(f(6, 1, 0.8295), '12.0 kHz');
      expect(f(6, 2, 0.75), '-6.0 dB');
      expect(formatHz(440), '440 Hz');
      expect(formatMs(2.5), '2.5 ms');
    });

    test('names are Musian\'s own', () {
      expect([for (final t in kFxTypes) t.name],
          ['Filter', 'Delay', 'Reverb', 'Compressor', 'Limiter', 'Distortion', //
            'Parametric EQ', 'Multiband', 'Gate', 'Transient', //
            'Chorus', 'Flanger', 'Phaser', 'Saturation', 'Bitcrusher', 'Utility', 'Visualizador']);
    });
  });

  testWidgets('picker adds Reverb to Insert 2 slot 1 with default params; undo/redo',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _pick(tester, 0, 'Reverb');
    expect(fake.fxCalls, contains('set:2:0:3'));
    expect(fake.fxParams[(2, 0)], [0.6, 0.5, 0.05, 1.0]);
    expect(c.read(mixerProvider)[2].slots[0].type, 3);
    expect(find.text('Reverb'), findsWidgets);
    await _undo(tester, c);
    expect(fake.fxTypeAt(2, 0), 0);
    expect(c.read(mixerProvider)[2].slots[0].isEmpty, isTrue);
    await _redo(tester, c);
    expect(fake.fxTypeAt(2, 0), 3);
  });

  testWidgets('"Nenhum" in the picker clears a loaded slot', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _pick(tester, 0, 'Delay');
    await tester.tap(_k('fxArrow0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nenhum').last);
    await tester.pumpAndSettle();
    expect(fake.fxTypeAt(2, 0), 0);
  });

  testWidgets('LED toggles enable; mix knob drag is one undo step', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _pick(tester, 0, 'Reverb');
    await tester.tap(_k('fxLed0'));
    await tester.pumpAndSettle();
    expect(fake.fxEnabled[(2, 0)], isFalse);
    await _undo(tester, c);
    expect(fake.fxEnabled[(2, 0)], isTrue);

    final depth = c.read(historyProvider.notifier).depth;
    final g = await tester.startGesture(tester.getCenter(_k('fxMix0')));
    await g.moveBy(const Offset(0, 20));
    await g.moveBy(const Offset(0, 20));
    await g.up();
    await tester.pumpAndSettle();
    expect(fake.fxMix[(2, 0)], closeTo(0.8, 1e-6));
    expect(c.read(historyProvider.notifier).depth, depth + 1);
    await _undo(tester, c);
    expect(fake.fxMix[(2, 0)], 1.0);
    await _redo(tester, c);
    expect(fake.fxMix[(2, 0)], closeTo(0.8, 1e-6));
  });

  testWidgets('insert-wide switch; undo', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await tester.tap(_k('fxSlotsOn'));
    await tester.pumpAndSettle();
    expect(fake.fxSlotsOn[2], isFalse);
    expect(c.read(mixerProvider)[2].slotsOn, isFalse);
    await _undo(tester, c);
    expect(fake.fxSlotsOn[2], isTrue);
  });

  testWidgets('right-click menu: Renomear, Mover, Trocar, Apagar (all undoable)',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _pick(tester, 0, 'Reverb');

    await _menu(tester, 0, 'Renomear');
    await tester.enterText(_k('fxNameField0'), 'Sala');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(mixerProvider)[2].slots[0].displayName, 'Sala');
    expect(find.text('Sala'), findsOneWidget);
    await _undo(tester, c);
    expect(c.read(mixerProvider)[2].slots[0].displayName, 'Reverb');

    await _menu(tester, 0, 'Mover para baixo');
    expect(fake.fxCalls.last, 'move:2:0:1');
    expect(c.read(mixerProvider)[2].slots[1].type, 3);
    await _undo(tester, c);
    expect(fake.fxCalls.last, 'move:2:1:0');
    expect(fake.fxTypeAt(2, 0), 3);

    await _menu(tester, 0, 'Trocar');
    await tester.tap(find.text('Delay').last);
    await tester.pumpAndSettle();
    expect(fake.fxTypeAt(2, 0), 2);
    await _undo(tester, c);
    expect(fake.fxTypeAt(2, 0), 3);
    expect(fake.fxParams[(2, 0)], [0.6, 0.5, 0.05, 1.0]);

    await _menu(tester, 0, 'Apagar');
    expect(fake.fxTypeAt(2, 0), 0);
    await _undo(tester, c);
    expect(fake.fxTypeAt(2, 0), 3);
  });

  testWidgets('Shift+wheel reorders (engine fx_move); undo', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _pick(tester, 0, 'Filter');
    await _pick(tester, 1, 'Delay');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final p = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(p.hover(tester.getCenter(_k('fxSlot1'))));
    await tester.sendEventToBinding(p.scroll(const Offset(0, -20)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(fake.fxCalls.last, 'move:2:1:0');
    expect(fake.fxTypeAt(2, 0), 2);
    expect(fake.fxTypeAt(2, 1), 1);
    await _undo(tester, c);
    expect(fake.fxTypeAt(2, 0), 1);
  });

  testWidgets('double-click opens "Reverb — Insert 2"; knob drag commits on mouse-up',
      (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _pick(tester, 0, 'Reverb');
    await tester.tap(_k('fxSlot0'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(_k('fxSlot0'));
    await tester.pumpAndSettle();
    expect(find.text('Reverb — Insert 2'), findsOneWidget);
    expect(find.byKey(const Key('fxParamValue2')), findsOneWidget);
    expect(find.text('10 ms'), findsOneWidget);

    final depth = c.read(historyProvider.notifier).depth;
    final g = await tester.startGesture(tester.getCenter(_k('fxParam2')));
    await g.moveBy(const Offset(0, -10));
    await g.moveBy(const Offset(0, -10));
    await tester.pump();
    expect(c.read(historyProvider.notifier).depth, depth); // live, not yet recorded
    await g.up();
    await tester.pumpAndSettle();
    expect(fake.fxParams[(2, 0)]![2], closeTo(0.15, 1e-6));
    expect(find.text('30 ms'), findsOneWidget);
    expect(c.read(historyProvider.notifier).depth, depth + 1);
    await _undo(tester, c);
    expect(fake.fxParams[(2, 0)]![2], closeTo(0.05, 1e-6));
    await _redo(tester, c);
    expect(fake.fxParams[(2, 0)]![2], closeTo(0.15, 1e-6));
  });

  test('document round trip with fx on two inserts', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final mx = c.read(mixerProvider.notifier);
    mx.setFx(2, 0, 3);
    mx.applyFxParam(2, 0, 1, 0.25);
    mx.renameFx(2, 0, 'Sala');
    mx.setFx(2, 4, 2);
    mx.applyFxMix(2, 4, 0.3);
    mx.toggleFxEnabled(2, 4);
    mx.setFx(0, 9, 5);
    mx.toggleSlotsOn(0);
    final before = c.read(mixerProvider);

    final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
    final doc = ProjectDocument.fromJson(json);

    final fake2 = FakeEngine();
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    c2.read(mixerProvider.notifier)
      ..reset()
      ..loadFrom(doc);
    final after = c2.read(mixerProvider);
    for (final i in [0, 2]) {
      expect(after[i].slots, before[i].slots);
      expect(after[i].slotsOn, before[i].slotsOn);
    }
    expect(fake2.fxTypeAt(2, 0), 3);
    expect(fake2.fxParams[(2, 0)], [0.6, 0.25, 0.05, 1.0]);
    expect(fake2.fxMix[(2, 4)], 0.3);
    expect(fake2.fxEnabled[(2, 4)], isFalse);
    expect(fake2.fxTypeAt(0, 9), 5);
    expect(fake2.fxSlotsOn[0], isFalse);
  });

  test('unknown effect type in a document leaves the slot empty with a hint', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final doc = ProjectDocument.fromJson(jsonDecode(jsonEncode(captureDocument(c).toJson()
      ..['mixer'] = [
        {
          'index': 2,
          'name': 'Insert 2',
          'fx': [
            {'slot': 0, 'type': 99, 'params': []},
            {'slot': 1, 'type': 3, 'params': [0.1, 0.2, 0.3, 0.4]},
          ],
        },
      ])) as Map);
    c.read(mixerProvider.notifier).loadFrom(doc);
    expect(c.read(mixerProvider)[2].slots[0].isEmpty, isTrue);
    expect(fake.fxTypeAt(2, 0), 0);
    expect(fake.fxTypeAt(2, 1), 3);
    expect(c.read(hintProvider), contains('Efeito desconhecido'));
  });

  test('New project clears every slot in the engine', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final mx = c.read(mixerProvider.notifier);
    mx.setFx(1, 0, 1);
    mx.setFx(32, 9, 6);
    mx.setFx(0, 3, 4);
    mx.toggleSlotsOn(5);
    await c.read(projectFileProvider.notifier).newProject();
    expect(fake.fxType.values.every((t) => t == 0), isTrue);
    expect(fake.fxSlotsOn[5], isTrue);
    expect(c.read(mixerProvider).every((m) => m.slots.every((s) => s.isEmpty)), isTrue);
  });

  group('review follow-ups', () {
    (int, int)? target(ProviderContainer c) {
      for (final w in c.read(windowManagerProvider)) {
        if (w.kind == WindowKind.effect) return w.fx;
      }
      return null;
    }

    test('effect window follows its slot on move and undo', () {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final mx = c.read(mixerProvider.notifier);
      mx.setFx(2, 1, 3);
      c.read(windowManagerProvider.notifier).openEffect(2, 1);
      mx.moveFx(2, 1, 4);
      expect(target(c), (2, 4));
      mx.setFx(2, 0, 1);
      mx.moveFx(2, 0, 5); // slots 1..5 shift up
      expect(target(c), (2, 3));
    });

    test('effect window closes on delete, replace and New', () async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      final mx = c.read(mixerProvider.notifier);
      final wm = c.read(windowManagerProvider.notifier);
      mx.setFx(2, 0, 3);
      wm.openEffect(2, 0);
      mx.removeFx(2, 0);
      expect(target(c), isNull);
      mx.setFx(2, 0, 3);
      wm.openEffect(2, 0);
      mx.setFx(2, 0, 2);
      expect(target(c), isNull);
      wm.openEffect(2, 0);
      await c.read(projectFileProvider.notifier).newProject();
      expect(target(c), isNull);
    });

    test('a slot the engine refuses on load is reported in a hint', () {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      final doc = ProjectDocument.fromJson(jsonDecode(jsonEncode(captureDocument(c).toJson()
        ..['mixer'] = [
          {
            'index': 2,
            'name': 'Insert 2',
            'fx': [
              {'slot': 0, 'type': 3, 'params': []},
            ],
          },
        ])) as Map);
      fake.refuseFx = true;
      c.read(mixerProvider.notifier).loadFrom(doc);
      expect(c.read(hintProvider), contains('Insert 2, slot 1'));
    });

    testWidgets('empty slots show no LED or mix knob', (tester) async {
      final c = _container(FakeEngine());
      addTearDown(c.dispose);
      await _mixerOn2(tester, c);
      expect(_k('fxLed0'), findsNothing);
      expect(_k('fxMix0'), findsNothing);
      await _pick(tester, 0, 'Reverb');
      expect(_k('fxLed0'), findsOneWidget);
      expect(_k('fxMix0'), findsOneWidget);
    });
  });
}

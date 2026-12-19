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

/// Opens the Mixer with Insert [sel] selected.
Future<void> _mixerOn(WidgetTester tester, ProviderContainer c, int sel) async {
  await _pump(tester, c);
  await tester.sendKeyEvent(LogicalKeyboardKey.f9);
  await tester.pumpAndSettle();
  c.read(selectedInsertProvider.notifier).select(sel);
  await tester.pumpAndSettle();
}

Finder _k(String s) => find.byKey(Key(s));

Future<void> _undo(WidgetTester tester, ProviderContainer c) async {
  await c.read(historyProvider.notifier).undo();
  await tester.pumpAndSettle();
}

Future<void> _redo(WidgetTester tester, ProviderContainer c) async {
  c.read(historyProvider.notifier).redo();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('send arrow adds a send, knob drag is one undo step, undo/redo', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn(tester, c, 1);
    expect(_k('mixSendKnob3'), findsNothing);
    await tester.tap(_k('mixSendArrow3'));
    await tester.pumpAndSettle();
    expect(c.read(selectedInsertProvider), 1, reason: 'the arrow does not select its strip');
    expect(fake.sendCalls.last, 'send:1:3:1.0:0');
    expect(c.read(mixerProvider)[1].sends[3], const SendLink(1.0));
    expect(_k('mixSendKnob3'), findsOneWidget);

    final g = await tester.startGesture(tester.getCenter(_k('mixSendKnob3')));
    for (var n = 0; n < 10; n++) {
      await g.moveBy(const Offset(0, 10));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    final lvl = c.read(mixerProvider)[1].sends[3]!.level;
    expect(lvl, lessThan(1.0));
    expect(fake.sends[(1, 3)]!.$1, lvl);

    await _undo(tester, c); // the whole drag
    expect(c.read(mixerProvider)[1].sends[3]!.level, 1.0);
    expect(fake.sends[(1, 3)]!.$1, 1.0);
    await _undo(tester, c); // the add
    expect(c.read(mixerProvider)[1].sends.containsKey(3), isFalse);
    expect(fake.sends.containsKey((1, 3)), isFalse);
    expect(_k('mixSendKnob3'), findsNothing);
    await _redo(tester, c);
    expect(fake.sends[(1, 3)], (1.0, false));
  });

  testWidgets('applySendLevel 0.5 then commit is one step', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final mx = c.read(mixerProvider.notifier);
    mx.toggleSend(1, 3);
    mx.applySendLevel(1, 3, 0.5);
    expect(mx.commitSendLevel(1, 3, 1.0), isTrue);
    expect(fake.sends[(1, 3)], (0.5, false));
    await c.read(historyProvider.notifier).undo();
    expect(fake.sends[(1, 3)], (1.0, false));
  });

  testWidgets('right-click: Sidechain para esta faixa, SC label, click removes', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn(tester, c, 1);
    await tester.tap(_k('mixSendArrow3'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sidechain para esta faixa').last);
    await tester.pumpAndSettle();
    expect(fake.sendCalls.last, 'send:1:3:0.0:1');
    expect(c.read(mixerProvider)[1].sends[3], const SendLink(0, sidechain: true));
    expect(_k('mixSendSc3'), findsOneWidget);
    expect(find.text('SC'), findsOneWidget);
    expect(_k('mixSendKnob3'), findsNothing);

    await tester.tap(_k('mixSendArrow3'));
    await tester.pumpAndSettle();
    expect(fake.sendCalls.last.startsWith('send:1:3:-'), isTrue, reason: 'level < 0 removes');
    expect(fake.sends.containsKey((1, 3)), isFalse);
    expect(_k('mixSendSc3'), findsNothing);

    await _undo(tester, c);
    expect(fake.sends[(1, 3)], (0.0, true));
    await _undo(tester, c);
    expect(fake.sends.containsKey((1, 3)), isFalse);
    await _redo(tester, c);
    expect(fake.sends[(1, 3)], (0.0, true));
  });

  testWidgets('a loop (sends + sidechain) is refused without calling the engine', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn(tester, c, 1);
    await tester.tap(_k('mixSendArrow3'));
    await tester.pumpAndSettle();
    final mx = c.read(mixerProvider.notifier);
    expect(mx.toggleSidechain(3, 5), isTrue);
    c.read(selectedInsertProvider.notifier).select(3);
    await tester.pumpAndSettle();
    final calls = fake.sendCalls.length;
    await tester.tap(_k('mixSendArrow1'));
    await tester.pumpAndSettle();
    expect(fake.sendCalls.length, calls);
    expect(c.read(hintProvider), 'Esse envio criaria um loop');
    expect(c.read(mixerProvider)[3].sends.containsKey(1), isFalse);
    // Longer path through a sidechain link: 5 → 1 closes 1→3→5.
    expect(mx.toggleSend(5, 1), isFalse);
    expect(mx.toggleSidechain(5, 1), isFalse);
    expect(fake.sendCalls.length, calls);
    // Removing then adding the reverse works.
    expect(mx.toggleSend(1, 3), isTrue); // removes
    expect(mx.toggleSend(3, 1), isTrue);
    expect(fake.sends[(3, 1)], (1.0, false));
  });

  testWidgets('Master strip toggles toMaster of the selected insert; undo/redo', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn(tester, c, 2);
    expect(c.read(mixerProvider)[2].toMaster, isTrue);
    await tester.tap(_k('mixToMaster'));
    await tester.pumpAndSettle();
    expect(c.read(selectedInsertProvider), 2);
    expect(fake.toMaster[2], isFalse);
    expect(c.read(mixerProvider)[2].toMaster, isFalse);
    await _undo(tester, c);
    expect(fake.toMaster[2], isTrue);
    await _redo(tester, c);
    expect(fake.toMaster[2], isFalse);
    // Master selected: no send controls anywhere.
    c.read(selectedInsertProvider.notifier).select(0);
    await tester.pumpAndSettle();
    expect(_k('mixToMaster'), findsNothing);
    expect(_k('mixSendArrow3'), findsNothing);
  });

  testWidgets('Compressor window shows a Sidechain switch (0/1, undoable)', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn(tester, c, 2);
    expect(fxType(4)!.params.length, 6);
    expect(fxType(4)!.params[5].name, 'Sidechain');
    final mx = c.read(mixerProvider.notifier);
    mx.setFx(2, 0, 4);
    c.read(windowManagerProvider.notifier).openEffect(2, 0);
    await tester.pumpAndSettle();
    expect(_k('fxSwitch5'), findsOneWidget);
    expect(_k('fxParam5'), findsNothing, reason: 'a switch, not a knob');
    await tester.tap(_k('fxSwitch5'));
    await tester.pumpAndSettle();
    expect(fake.fxParams[(2, 0)]![5], 1.0);
    expect(c.read(mixerProvider)[2].slots[0].params[5], 1.0);
    await tester.tap(_k('fxSwitch5'));
    await tester.pumpAndSettle();
    expect(fake.fxParams[(2, 0)]![5], 0.0);
    await _undo(tester, c);
    expect(fake.fxParams[(2, 0)]![5], 1.0);
  });

  test('document round trip keeps sends, sidechain and toMaster', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final mx = c.read(mixerProvider.notifier);
    mx.toggleSend(1, 3);
    mx.applySendLevel(1, 3, 0.5);
    mx.toggleSidechain(1, 4);
    mx.toggleToMaster(1);
    final doc = captureDocument(c);
    final back = ProjectDocument.fromJson(jsonDecode(jsonEncode(doc.toJson())) as Map);
    final d = back.mixer[1];
    expect(d.toMaster, isFalse);
    expect(d.sends.length, 2);
    expect(d.sends.firstWhere((s) => s.to == 3).level, 0.5);
    expect(d.sends.firstWhere((s) => s.to == 4).sidechain, isTrue);

    final fake2 = FakeEngine();
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    c2.read(mixerProvider.notifier).loadFrom(back);
    expect(fake2.sends[(1, 3)], (0.5, false));
    expect(fake2.sends[(1, 4)], (0.0, true));
    expect(fake2.toMaster[1], isFalse);
    expect(c2.read(mixerProvider)[1].sends, {3: const SendLink(0.5), 4: const SendLink(0, sidechain: true)});
  });

  test('cyclic or invalid links in a file are skipped with a hint', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    c.read(mixerProvider.notifier).loadFrom(const ProjectDocument(mixer: [
      InsertDoc(index: 1, name: 'A', sends: [SendDoc(to: 2)]),
      InsertDoc(index: 2, name: 'B', sends: [SendDoc(to: 1), SendDoc(to: 2), SendDoc(to: 40)]),
    ]));
    expect(fake.sends.keys.toList(), [(1, 2)]);
    expect(c.read(mixerProvider)[2].sends, isEmpty);
    expect(c.read(hintProvider), contains('Envio ignorado'));
  });

  test('New clears every route in the engine', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final mx = c.read(mixerProvider.notifier);
    mx.toggleSend(1, 3);
    mx.toggleSidechain(2, 3);
    mx.toggleToMaster(4);
    await c.read(projectFileProvider.notifier).newProject();
    expect(fake.sends, isEmpty);
    expect(fake.toMaster[4], isTrue);
    expect(c.read(mixerProvider).every((m) => m.sends.isEmpty && m.toMaster), isTrue);
  });

  testWidgets('strip output marker: "Sem saída" without Master or audio send', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn(tester, c, 2);
    bool noOut(int i) => find
        .descendant(of: _k('mixOut$i'), matching: find.byWidgetPredicate(
            (w) => w is Tooltip && w.message == 'Sem saída'))
        .evaluate()
        .isNotEmpty;
    expect(_k('mixOut2'), findsOneWidget);
    expect(_k('mixOut0'), findsNothing);
    expect(noOut(2), isFalse);
    await tester.tap(_k('mixToMaster'));
    await tester.pumpAndSettle();
    expect(noOut(2), isTrue);
    final mx = c.read(mixerProvider.notifier);
    mx.toggleSidechain(2, 5);
    await tester.pumpAndSettle();
    expect(noOut(2), isTrue, reason: 'sidechain-only is no output');
    mx.toggleSend(2, 6);
    await tester.pumpAndSettle();
    expect(noOut(2), isFalse);
    await _undo(tester, c);
    expect(noOut(2), isTrue);
    await _undo(tester, c);
    await _undo(tester, c);
    expect(noOut(2), isFalse);
  });
}

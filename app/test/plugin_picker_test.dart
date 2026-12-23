import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/browser/plugin_picker.dart';
import 'package:musian/ui/windows/window_manager.dart';
import 'package:material_ui/material_ui.dart' show Key, SizedBox;

import 'fake_engine.dart';

/// The tree goes before the container; tap and hint timers run out.
void ui(String name, Future<void> Function(WidgetTester) body) => testWidgets(name, (tester) async {
      await body(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });

void main() {
  final picker = find.byKey(const Key('pluginPicker'));

  Future<ProviderContainer> start(WidgetTester tester, {FakeEngine? fake, String? picked}) async {
    final c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake ?? FakeEngine()),
      audioPickerProvider.overrideWithValue(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50)); // the picker is gone by then
        return picked;
      }),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    return c;
  }

  Future<void> f8(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.f8);
    await tester.pumpAndSettle();
  }

  int depth(ProviderContainer c) => c.read(historyProvider.notifier).depth;

  ui('F8 opens, F8, Esc and a click outside close', (tester) async {
    final c = await start(tester);
    await f8(tester);
    expect(picker, findsOneWidget);
    await f8(tester);
    expect(picker, findsNothing);
    await f8(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(picker, findsNothing);
    await f8(tester);
    await tester.tapAt(const Offset(20, 880));
    await tester.pump();
    expect(picker, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space); // the shell has the keyboard back
    await tester.pump();
    expect(c.read(projectProvider).isPlaying, isTrue);
    c.read(projectProvider.notifier).stopToStart();
  });

  ui('types at once; Enter adds the first; the shell gets no keys', (tester) async {
    final c = await start(tester);
    c.read(selectedInsertProvider.notifier).select(3);
    await f8(tester);
    tester.testTextInput.enterText('flang'); // no tap: the field has the focus
    await tester.pump();
    expect(find.byKey(const Key('pick-fx.12')), findsOneWidget);
    expect(find.byKey(const Key('pick-fx.3')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(c.read(projectProvider).isPlaying, isFalse);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(c.read(mixerProvider)[3].slots[0].type, 12);
    expect(depth(c), 1);
    expect(picker, findsNothing);
  });

  ui('a click adds: instrument to the rack, effect to the next free slot', (tester) async {
    final c = await start(tester);
    await f8(tester);
    await tester.tap(find.byKey(const Key('pick-inst.synth')));
    await tester.pumpAndSettle();
    expect(c.read(channelRackProvider).single.isSynth, isTrue);
    expect(c.read(windowManagerProvider).last.kind, WindowKind.channelRack);
    await f8(tester);
    await tester.tap(find.byKey(const Key('pick-fx.3')));
    await tester.pumpAndSettle();
    expect(c.read(mixerProvider)[0].slots[0].type, 3);
    expect(depth(c), 2);
  });

  ui('drag: the picker makes way; the slot takes the effect; closes after', (tester) async {
    final c = await start(tester);
    c.read(selectedInsertProvider.notifier).select(2);
    c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
    await f8(tester);
    final slot = tester.getCenter(find.byKey(const Key('fxDrop4')));
    final g = await tester.startGesture(tester.getCenter(find.byKey(const Key('pick-fx.2'))),
        kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(20, 0));
    await tester.pump();
    await g.moveTo(slot);
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();
    expect(c.read(mixerProvider)[2].slots[4].type, 2);
    expect(depth(c), 1);
    expect(picker, findsNothing);
    // Dropped nowhere: closed, nothing added.
    await f8(tester);
    await tester.drag(find.byKey(const Key('pick-fx.2')), const Offset(0, -400), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(picker, findsNothing);
    expect(depth(c), 1);
  });

  ui('a Sampler whose file does not open says so', (tester) async {
    final fake = FakeEngine()..failures['/bad.wav'] = -3;
    final c = await start(tester, fake: fake, picked: '/bad.wav');
    await f8(tester);
    await tester.tap(find.byKey(const Key('pick-inst.sampler')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(c.read(hintProvider), 'Não foi possível abrir este arquivo');
  });

  ui('not over the export window', (tester) async {
    final c = await start(tester);
    c.read(windowManagerProvider.notifier).open(WindowKind.export);
    await tester.pump();
    await f8(tester);
    expect(c.read(pluginPickerProvider), isFalse);
  });
}

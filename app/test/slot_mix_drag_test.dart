// The small Mix knob of the Mixer's slot list: interrupted drags, like the
// effect window's knobs (fx_part1_test.dart).
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

Finder _k(String s) => find.byKey(Key(s));

void main() {
  /// Mixer open on Insert 2, with a Reverb in slot 1.
  Future<ProviderContainer> open(WidgetTester tester) async {
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(FakeEngine())]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pumpAndSettle();
    c.read(selectedInsertProvider.notifier).select(2);
    c.read(mixerProvider.notifier).setFx(2, 0, 3);
    await tester.pumpAndSettle();
    return c;
  }

  FxSlot slot(ProviderContainer c, [int k = 0]) => c.read(mixerProvider)[2].slots[k];
  int depth(ProviderContainer c) => c.read(historyProvider.notifier).depth;
  Future<void> undo(WidgetTester tester, ProviderContainer c) async {
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
  }

  Future<TestGesture> drag(WidgetTester tester) async {
    final g = await tester.startGesture(tester.getCenter(_k('fxMix0')), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(0, 20));
    await tester.pump();
    return g;
  }

  Future<void> release(WidgetTester tester, TestGesture g) async {
    await g.moveBy(const Offset(0, 20));
    await g.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('another insert selected mid-drag: one step, later moves do nothing', (tester) async {
    final c = await open(tester);
    final d = depth(c);
    final g = await drag(tester);
    final reached = slot(c).mix;
    expect(reached, lessThan(1));
    c.read(selectedInsertProvider.notifier).select(3);
    await tester.pumpAndSettle();
    expect(depth(c), d + 1);
    await release(tester, g);
    expect(slot(c).mix, reached);
    expect(depth(c), d + 1);
    await undo(tester, c);
    expect(slot(c).mix, 1);
  });

  testWidgets('undo mid-drag cancels the drag and keeps redo', (tester) async {
    final c = await open(tester);
    c.read(mixerProvider.notifier).setVolume(5, 0.3);
    final g = await drag(tester);
    await undo(tester, c);
    expect(slot(c).mix, 1);
    await release(tester, g);
    expect(slot(c).mix, 1);
    expect(c.read(historyProvider).canRedo, isTrue);
  });

  testWidgets('effect replaced mid-drag: undo gives the mix before the drag', (tester) async {
    final c = await open(tester);
    final before = slot(c);
    final g = await drag(tester);
    c.read(mixerProvider.notifier).setFx(2, 0, 2);
    await tester.pumpAndSettle();
    await release(tester, g);
    expect(slot(c), FxSlot.fresh(2));
    await undo(tester, c);
    expect(slot(c), before);
  });

  testWidgets('slot moved mid-drag keeps the drag as a step', (tester) async {
    final c = await open(tester);
    final before = slot(c);
    final g = await drag(tester);
    final reached = slot(c);
    c.read(mixerProvider.notifier).moveFx(2, 0, 3);
    await tester.pumpAndSettle();
    await release(tester, g);
    expect(slot(c, 3), reached);
    await undo(tester, c);
    await undo(tester, c);
    expect(slot(c), before);
  });

  for (final (name, i, k) in [('slot', 2, 1), ('insert', 4, 0)]) {
    testWidgets('an effect set in another $name mid-drag: the drag is recorded', (tester) async {
      final c = await open(tester);
      final d = depth(c);
      final g = await drag(tester);
      final reached = slot(c).mix;
      c.read(mixerProvider.notifier).setFx(i, k, 2);
      await tester.pumpAndSettle();
      expect(slot(c).mix, reached);
      expect(depth(c), d + 2);
      await release(tester, g);
      expect(slot(c).mix, reached);
      await undo(tester, c); // the effect
      expect(slot(c).mix, reached);
      await undo(tester, c); // the drag
      expect(slot(c).mix, 1);
    });
  }

  testWidgets('a wheel run is one undo step', (tester) async {
    final c = await open(tester);
    final d = depth(c);
    final m = TestPointer(9, PointerDeviceKind.mouse)..hover(tester.getCenter(_k('fxMix0')));
    for (var n = 0; n < 3; n++) {
      await tester.sendEventToBinding(m.scroll(const Offset(0, 20)));
      await tester.pump();
    }
    expect(slot(c).mix, lessThan(1));
    expect(depth(c), d + 1);
    await undo(tester, c);
    expect(slot(c).mix, 1);
  });
}

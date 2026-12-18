import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

Future<(FakeEngine, ProviderContainer)> _setup(WidgetTester tester) async {
  final fake = FakeEngine();
  final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
  addTearDown(c.dispose);
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await c.read(projectProvider.notifier).addFile('/a.wav');
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  return (fake, c);
}

TrackModel _t(ProviderContainer c) => c.read(projectProvider).tracks.first;
Finder get _name => find.byKey(const Key('trackName0'));
Finder get _led => find.byKey(const Key('trackLed0'));

Future<void> _rename(WidgetTester tester) async {
  await tester.tap(_name);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(_name);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('tap outside commits the rename', (tester) async {
    final (_, c) = await _setup(tester);
    await _rename(tester);
    await tester.enterText(find.byKey(const Key('trackNameField0')), 'Kick');
    await tester.tapAt(const Offset(700, 600));
    await tester.pumpAndSettle();
    expect(_t(c).name, 'Kick');
    expect(find.byKey(const Key('trackNameField0')), findsNothing);
  });

  testWidgets('double-click rename, Enter commits; undo restores', (tester) async {
    final (_, c) = await _setup(tester);
    final old = _t(c).name;
    await _rename(tester);
    expect(find.byKey(const Key('trackNameField0')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('trackNameField0')), 'Lead pad');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(_t(c).name, 'Lead pad');
    await c.read(historyProvider.notifier).undo();
    await tester.pump();
    expect(_t(c).name, old);
  });

  testWidgets('typing L, P and space in the name does not trigger shortcuts', (tester) async {
    final (fake, c) = await _setup(tester);
    await _rename(tester);
    await tester.enterText(find.byKey(const Key('trackNameField0')), 'L P');
    final tool = c.read(playlistViewProvider).tool;
    final song = c.read(projectProvider).songMode;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(c.read(projectProvider).isPlaying, isFalse);
    expect(c.read(projectProvider).songMode, song);
    expect(c.read(playlistViewProvider).tool, tool);
    expect(fake.calls.where((e) => e.startsWith('play')), isEmpty);
    expect(find.byKey(const Key('trackNameField0')), findsOneWidget);
  });

  testWidgets('Esc cancels rename', (tester) async {
    final (_, c) = await _setup(tester);
    final old = _t(c).name;
    await _rename(tester);
    await tester.enterText(find.byKey(const Key('trackNameField0')), 'Nope');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(_t(c).name, old);
    expect(find.byKey(const Key('trackNameField0')), findsNothing);
  });

  testWidgets('LED click mutes via engine; undo unmutes', (tester) async {
    final (fake, c) = await _setup(tester);
    final id = _t(c).id;
    await tester.tap(_led);
    await tester.pump();
    expect(_t(c).mute, isTrue);
    expect(fake.calls, contains('mute:$id:true'));
    await c.read(historyProvider.notifier).undo();
    await tester.pump();
    expect(_t(c).mute, isFalse);
    expect(fake.calls.last, 'mute:$id:false');
  });

  testWidgets('Ctrl+click and right-click on the LED solo; undo restores', (tester) async {
    final (fake, c) = await _setup(tester);
    final id = _t(c).id;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_led);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(_t(c).solo, isTrue);
    expect(_t(c).mute, isFalse);
    expect(fake.calls, contains('solo:$id:true'));
    await c.read(historyProvider.notifier).undo();
    expect(_t(c).solo, isFalse);
    await tester.tap(_led, buttons: kSecondaryButton);
    await tester.pump();
    expect(_t(c).solo, isTrue);
  });
}

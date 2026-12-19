import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/shell/browser_panel.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake, {AudioPicker? picker}) => ProviderContainer(
      overrides: [
        engineProvider.overrideWithValue(fake),
        audioPickerProvider.overrideWithValue(picker ?? () async => '/k/kick.wav'),
      ],
    );

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Future<void> _openRack(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.f6);
  await tester.pumpAndSettle();
}

/// Opens the rack and adds one channel (kick.wav); returns its engine id.
Future<int> _rackWithKick(WidgetTester tester, ProviderContainer c) async {
  await _pump(tester, c);
  await _openRack(tester);
  final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
  await tester.pumpAndSettle();
  return id;
}

Future<void> _ctrl(WidgetTester tester, Future<void> Function() f) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await f();
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('F6 opens the rack; empty rack shows the add row', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await _openRack(tester);
    expect(find.byKey(const Key('channelRack')), findsOneWidget);
    expect(find.text('Adicionar canal…'), findsOneWidget);
    await tester.tap(find.text('Adicionar canal…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sample de áudio…').last);
    await tester.pumpAndSettle();
    expect(fake.calls, contains('addChannel:/k/kick.wav'));
    expect(find.text('kick'), findsOneWidget);
    expect(c.read(channelRackProvider).single.name, 'kick');
  });

  testWidgets('clicking a step turns it on; right-click turns it off', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await tester.tap(find.byKey(const Key('step0_4')));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'step:$id:4:true');
    expect(c.read(channelRackProvider).single.steps[4], isTrue);
    await tester.tap(find.byKey(const Key('step0_4')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'step:$id:4:false');
  });

  testWidgets('dragging across 4 steps turns them all on', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    final g = await tester.startGesture(tester.getCenter(find.byKey(const Key('step0_0'))));
    for (var i = 1; i < 4; i++) {
      await g.moveTo(tester.getCenter(find.byKey(Key('step0_$i'))));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i++) {
      expect(fake.calls, contains('step:$id:$i:true'));
    }
    expect(c.read(channelRackProvider).single.steps.take(5), [true, true, true, true, false]);
  });

  testWidgets('LED click mutes, Ctrl+click solos', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await tester.tap(find.byKey(const Key('chLed0')));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'chMute:$id:true');
    await _ctrl(tester, () => tester.tap(find.byKey(const Key('chLed0'))));
    expect(fake.calls.last, 'chSolo:$id:true');
  });

  testWidgets('menu "Preencher a cada 4 passos" sets steps 0,4,8,12', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _rackWithKick(tester, c);
    await tester.tap(find.byKey(const Key('chName0')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Preencher a cada 4 passos'));
    await tester.pumpAndSettle();
    final steps = c.read(channelRackProvider).single.steps;
    expect([for (var i = 0; i < 16; i++) if (steps[i]) i], [0, 4, 8, 12]);
  });

  testWidgets('Ctrl+click on the channel button previews it', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await _ctrl(tester, () => tester.tap(find.byKey(const Key('chName0'))));
    expect(fake.calls, contains('preview:$id'));
  });

  testWidgets('SWING knob drag calls setSwing', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.drag(find.byKey(const Key('swingKnob')), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(fake.calls.any((s) => s.startsWith('swing:')), isTrue);
    expect(fake.swing, greaterThan(0));
  });

  testWidgets('PAT/SONG pill and L key call setSongMode', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    expect(fake.calls, contains('songMode:false')); // sent at init
    await tester.tap(find.byKey(const Key('patSong')));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'songMode:true');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'songMode:false');
  });

  testWidgets('Ctrl+Z restores a toggled step in the engine', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await tester.tap(find.byKey(const Key('step0_2')));
    await tester.pumpAndSettle();
    await _ctrl(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.keyZ));
    expect(fake.calls.last, 'step:$id:2:false');
    expect(c.read(channelRackProvider).single.steps[2], isFalse);
  });

  testWidgets('"Apagar canal" removes the channel from the engine', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await tester.tap(find.byKey(const Key('chName0')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar canal'));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('removeChannel:$id'));
    expect(c.read(channelRackProvider), isEmpty);
  });

  test('volume/pan/mute edits are undoable', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/snare.wav');
    rack.setVolume(id, 0.5);
    rack.setPan(id, -0.25);
    rack.toggleMute(id);
    final h = c.read(historyProvider.notifier);
    await h.undo();
    await h.undo();
    await h.undo();
    final ch = c.read(channelRackProvider).single;
    expect((ch.volume, ch.pan, ch.mute), (0.78, 0.0, false));
    expect(fake.calls.last, 'chVol:$id:0.78');
  });

  test('delete channel is undoable and earlier edits follow the restored id', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/snare.wav');
    rack.setStep(id, 2, true);
    rack.setVolume(id, 0.5);
    rack.toggleMute(id);
    rack.rename(id, 'Caixa');
    expect(rack.remove(id), isTrue);
    expect(c.read(channelRackProvider), isEmpty);
    final h = c.read(historyProvider.notifier);
    await h.undo();
    final ch = c.read(channelRackProvider).single;
    expect(ch.id, isNot(id));
    expect((ch.name, ch.volume, ch.mute, ch.steps[2]), ('Caixa', 0.5, true, true));
    expect(fake.calls, containsAll(['chVol:${ch.id}:0.5', 'chMute:${ch.id}:true', 'step:${ch.id}:2:true']));
    await h.undo(); // rename
    expect(c.read(channelRackProvider).single.name, 'snare');
    await h.undo(); // mute, on the restored id
    expect(c.read(channelRackProvider).single.mute, isFalse);
    expect(fake.calls.last, 'chMute:${ch.id}:false');
    h.redo();
    h.redo();
    h.redo(); // delete again
    expect(c.read(channelRackProvider), isEmpty);
    expect(fake.calls.last, 'removeChannel:${ch.id}');
  });

  test('rename is undoable', () async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final rack = c.read(channelRackProvider.notifier);
    final id = await rack.add('/k/snare.wav');
    rack.rename(id, 'Caixa');
    expect(rack.byId(id)!.name, 'Caixa');
    await c.read(historyProvider.notifier).undo();
    expect(rack.byId(id)!.name, 'snare');
  });

  testWidgets('middle-button press does not paint steps', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    final id = await _rackWithKick(tester, c);
    await tester.tap(find.byKey(const Key('step0_4')), buttons: kMiddleMouseButton);
    await tester.pumpAndSettle();
    expect(fake.calls.where((x) => x.startsWith('step:$id')), isEmpty);
    expect(c.read(channelRackProvider).single.steps[4], isFalse);
  });

  testWidgets('channel rack hints are in Portuguese', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _rackWithKick(tester, c);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byKey(const Key('chLed0'))));
    await tester.pump();
    expect(c.read(hintProvider), contains('Clique'));
    expect(c.read(hintProvider), isNot(contains('click')));
    await mouse.moveTo(tester.getCenter(find.byKey(const Key('chName0'))));
    await tester.pump();
    expect(c.read(hintProvider), isNot(contains('click')));
  });

  testWidgets('browser: single click adds a lane at once; right-click adds a channel',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('musian_browser');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}${Platform.pathSeparator}hat.wav')..writeAsBytesSync([0]);
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    c.read(packsFolderProvider.notifier).set(dir.path);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('hat.wav'));
    await tester.pump(); // no double-tap wait
    expect(fake.clips, hasLength(1));
    expect(fake.calls.where((x) => x.startsWith('addChannel')), isEmpty);
    await tester.tap(find.textContaining('hat.wav'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(fake.calls, contains('addChannel:${wav.path}'));
  });
}

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/controls/knob.dart';
import 'package:musian/ui/windows/internal_window.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake, {AudioPicker? picker}) => ProviderContainer(
  overrides: [
    engineProvider.overrideWithValue(fake),
    audioPickerProvider.overrideWithValue(picker ?? () async => '/a.wav'),
  ],
);

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

void main() {
  test('importAddsTrack', () async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await c.read(projectProvider.notifier).importAudio();
    expect(c.read(projectProvider).tracks.single.name, 'a');
  });

  test('addFile places clip at playhead on a new lane', () async {
    final fake = FakeEngine()..pos = 4800;
    final c = _container(fake);
    addTearDown(c.dispose);
    c.read(projectProvider.notifier).tick();
    await c.read(projectProvider.notifier).addFile('/k/kick.wav');
    final t = c.read(projectProvider).tracks.single;
    expect(t.name, 'kick');
    expect(t.clips.single.info.startFrame, 4800);
  });

  test('bpmRejectsZero', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    expect(c.read(projectProvider.notifier).setBpm(0), isFalse);
  });

  testWidgets('renders menu labels and knobs', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    for (final m in [
      'MUSIAN',
      'Arquivo',
      'Editar',
      'Adicionar',
      'Patterns',
      'Ver',
      'Opções',
      'Ferramentas',
      'Ajuda',
    ]) {
      expect(find.text(m), findsOneWidget, reason: m);
    }
    for (final k in ['VOL', 'PITCH', 'SWING']) {
      expect(find.text(k), findsOneWidget, reason: k);
    }
    expect(find.byType(Knob), findsNWidgets(3));
  });

  testWidgets('F6 toggles Channel Rack', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InternalWindow, 'Channel Rack'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InternalWindow, 'Channel Rack'), findsNothing);
  });

  testWidgets('F7 and F9 open Piano Roll and Mixer', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.f7);
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InternalWindow, 'Piano Roll'), findsOneWidget);
    expect(find.widgetWithText(InternalWindow, 'Mixer'), findsOneWidget);
  });

  testWidgets('Space plays then stops', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(fake.playing, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(fake.playing, isFalse);
  });

  testWidgets('Smoke theme changes scaffold background', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    Color bg() => Theme.of(tester.element(find.byType(Scaffold).first)).scaffoldBackgroundColor;
    expect(bg(), const Color(0xFFF4F4F6));
    await tester.tap(find.text('Opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Smoke'));
    await tester.pumpAndSettle();
    expect(bg(), const Color(0xFF16161C));
  });

  testWidgets('Ctrl+O imports audio', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump();
    expect(c.read(projectProvider).tracks, hasLength(1));
  });

  testWidgets('import error shows snackbar', (tester) async {
    final c = _container(FakeEngine(), picker: () async => throw MusianLoadException(-1, 'x.wav'));
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump();
    expect(find.text('Não foi possível abrir este arquivo'), findsOneWidget);
  });

  testWidgets('audio banner retries device', (tester) async {
    final fake = FakeEngine()..deviceOn = false;
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    expect(find.byKey(const Key('audioBanner')), findsOneWidget);
    await tester.tap(find.byKey(const Key('audioBanner')));
    await tester.pump();
    expect(fake.startAttempts, 1);
    expect(find.byKey(const Key('audioBanner')), findsNothing);
  });

  testWidgets('pause stops device and resume restarts', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(fake.playing, isFalse);
    expect(fake.deviceOn, isFalse);
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(fake.deviceOn, isTrue);
  });

  testWidgets('Windows: minimize keeps playing and device open', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(fake.playing, isTrue);
    expect(fake.deviceOn, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('device death while playing shows banner; retry reopens', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _pump(tester, c);
    expect(find.byKey(const Key('audioBanner')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    fake.killDevice();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump();
    expect(find.byKey(const Key('audioBanner')), findsOneWidget);
    await tester.tap(find.byKey(const Key('audioBanner')));
    await tester.pump();
    expect(fake.startAttempts, 1);
    expect(fake.deviceOn, isTrue);
    expect(find.byKey(const Key('audioBanner')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
  });

  test('tick flags a dead device', () {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    expect(c.read(projectProvider).audioOk, isTrue);
    fake.killDevice();
    c.read(projectProvider.notifier).tick();
    expect(c.read(projectProvider).audioOk, isFalse);
  });
}

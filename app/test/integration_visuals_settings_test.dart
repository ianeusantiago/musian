import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/audio_output.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/edit_commands.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/controls/knob.dart';
import 'package:musian/ui/fx/fx_knob.dart';
import 'package:musian/ui/shell/menu_bar.dart' show ShellMenuBar;
import 'package:musian/ui/windows/internal_window.dart';
import 'package:musian/ui/windows/layouts.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

/// Plan 31 (views, clock, monitor, Cenas) together with plan 29 (audio output,
/// interface scale, layouts, shortcuts).

Finder _k(String s) => find.byKey(Key(s));

Float32List _tone(int frames) {
  final x = Float32List(frames * 2);
  for (var f = 0; f < frames; f++) {
    x[f * 2] = x[f * 2 + 1] = .5 * math.sin(f * .1);
  }
  return x;
}

const _loud = (
  live: true, momentary: -14.0, shortTerm: -14.0, integrated: -14.0, truePeak: -1.0, //
  peakL: -2.0, peakR: -2.0, rmsL: -12.0, rmsR: -12.0,
);

final _engineNow = Provider<EngineApi>((ref) => throw UnimplementedError());

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  WindowManager wm() => c.read(windowManagerProvider.notifier);

  Future<void> start(WidgetTester t, {Size size = const Size(2400, 1200)}) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await t.pumpAndSettle();
  }

  Future<void> levels(WidgetTester t) async {
    c.read(mixerProvider.notifier).setFx(2, 3, 17);
    c.read(mixerProvider.notifier).applyFxParam(2, 3, kVisView, 1);
    wm().openEffect(2, 3, size: fxType(17)!.windowSize);
    await t.pumpAndSettle();
    expect(_k('visScreen4'), findsOneWidget);
  }

  OutputStatus status(OutputState s, [String name = 'Alto-falantes']) {
    final o = fake.outputStatus;
    return (
      state: s,
      error: s == OutputState.running ? null : OutputError.missing,
      mode: o.mode,
      deviceId: o.deviceId,
      deviceName: name,
      sampleRate: o.sampleRate,
      bufferFrames: o.bufferFrames,
      latencyFrames: o.latencyFrames,
    );
  }

  testWidgets('the output is lost and comes back under open views and Cenas', (t) async {
    await start(t);
    await levels(t);
    wm().open(WindowKind.performance);
    c.read(scenesProvider.notifier).open(0);
    await t.pumpAndSettle();
    final starts = [...fake.scopeStarts];
    final output = c.read(audioOutputProvider.notifier);
    fake.nextOutputStatus = status(OutputState.substitute, 'Placa USB');
    output.poll();
    await t.pump();
    expect(find.descendant(of: _k('sceneHint'), matching: find.textContaining('Placa USB')), findsOneWidget);
    expect(_k('sceneAudio'), findsNothing);
    fake.nextOutputStatus = status(OutputState.lost);
    output.poll();
    await t.pump();
    expect(_k('sceneAudio'), findsOneWidget);
    await t.pump(const Duration(seconds: 9));
    fake.nextOutputStatus = status(OutputState.running);
    output.poll();
    await t.pump();
    expect(_k('sceneAudio'), findsNothing);
    expect(_k('sceneHint'), findsOneWidget);
    c.read(scenesProvider.notifier).close();
    await t.pumpAndSettle();
    // The measure of Níveis never stopped.
    expect(fake.scopeStarts.where((p) => p.$2 >= 0), starts.where((p) => p.$2 >= 0));
    expect(fake.scopeWatchers[(2, 3)], 1);
    await t.pump(const Duration(seconds: 9));
  });

  testWidgets('a new engine at another rate: the views watch it, at its rate', (t) async {
    fake = FakeEngine();
    fake.setFx(2, 3, 17);
    final next = FakeEngine();
    await next.init(sampleRate: 96000);
    next.setFx(2, 3, 17);
    EngineApi now = fake;
    c = ProviderContainer(overrides: [
      _engineNow.overrideWith((ref) => now),
      engineProvider.overrideWith((ref) => ref.watch(_engineNow)),
    ]);
    addTearDown(c.dispose);
    await t.pumpWidget(const SizedBox());
    final hub = c.read(visualHubProvider), m = _Probe((2, 3));
    hub
      ..add(m)
      ..hold((2, 3));
    fake.feedScope(_tone(800));
    await t.pump(const Duration(milliseconds: 100));
    expect(m.last!.sampleRate, 48000);
    now = next;
    c.invalidate(_engineNow);
    c.read(engineProvider);
    next
      ..feedScope(_tone(1600))
      ..loudnessValue = _loud;
    for (var k = 0; k < 4; k++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(next.scopeWatchers, {(2, 3): 1});
    expect(m.last!.sampleRate, 96000);
    expect(m.last!.loudness.integrated, -14);
    hub
      ..remove(m)
      ..hold(null);
    expect(next.scopeWatchers, isEmpty);
    c.dispose();
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('every size of the interface: windows, views, Cenas and what lies over them', (t) async {
    await start(t, size: const Size(1600, 900));
    await levels(t);
    for (final k in const [.8, 1.0, 1.25, 1.5]) {
      c.read(settingsProvider.notifier).setUiScale(k);
      await t.pumpAndSettle();
      wm()
        ..open(WindowKind.clock)
        ..open(WindowKind.performance)
        ..openEffect(2, 3, size: fxType(17)!.windowSize);
      fake.cpuLoadValue = (average: .9, peak: 1.3, lateBlocks: 1234);
      for (var v = 0; v < 5; v++) {
        c.read(mixerProvider.notifier).applyFxParam(2, 3, kVisView, v / 4);
        fake.feedScope(_tone(800));
        for (var n = 0; n < 4; n++) {
          await t.pump(const Duration(milliseconds: 150));
        }
        expect(t.takeException(), isNull, reason: '$k view $v');
      }
      // The tabs take clicks where they are drawn.
      await t.tap(_k('visView1'));
      await t.pump(const Duration(milliseconds: 100));
      expect(visViewOf(c.read(mixerProvider)[2].slots[3].params[kVisView]), 1, reason: '$k');
      for (var s = 0; s < 3; s++) {
        c.read(scenesProvider.notifier).open(s);
        c.read(hintProvider.notifier).show('Gravação perdeu áudio');
        fake.deviceOn = false;
        c.read(projectProvider.notifier).audioIs(false);
        if (!c.read(recordingProvider).record) c.read(recordingProvider.notifier).toggleRecord();
        await t.pump(const Duration(milliseconds: 100));
        expect(t.takeException(), isNull, reason: '$k scene $s');
        final all = t.getRect(_k('scenes'));
        expect((all.width.round(), all.height.round()), (1600, 900), reason: '$k');
        final marks = [for (final x in ['sceneHint', 'sceneAudio', 'sceneRecord']) t.getRect(_k(x)).deflate(.5)];
        for (final (i, a) in marks.indexed) {
          for (final b in marks.skip(i + 1)) {
            expect(a.overlaps(b), isFalse, reason: '$k $a $b');
          }
        }
        c.read(projectProvider.notifier).audioIs(true);
        fake.deviceOn = true;
      }
      c.read(scenesProvider.notifier).close();
      await t.pump(const Duration(milliseconds: 100));
    }
    fake.scopeSignal = null;
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
  });

  testWidgets('shortcuts, layouts and "Fechar todas" know the new windows', (t) async {
    await start(t);
    Future<void> key(LogicalKeyboardKey k, {bool alt = false}) async {
      if (alt) await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await t.sendKeyEvent(k);
      if (alt) await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await t.pumpAndSettle();
    }

    Set<WindowKind> open() => {for (final w in c.read(windowManagerProvider)) w.kind};
    await key(LogicalKeyboardKey.f5, alt: true);
    await key(LogicalKeyboardKey.f6, alt: true);
    expect(open(), {WindowKind.clock, WindowKind.performance});
    expect(fake.cpuDetail, isTrue);
    await key(LogicalKeyboardKey.f7, alt: true);
    expect(c.read(scenesProvider), isNotNull);
    await key(LogicalKeyboardKey.f12); // nothing below is touched
    expect(open(), {WindowKind.clock, WindowKind.performance});
    await key(LogicalKeyboardKey.f7, alt: true);
    expect(c.read(scenesProvider), isNull);
    await levels(t);
    expect(canKeepLayout(c.read(windowManagerProvider)), isFalse); // they show no project
    wm().arrange();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await key(LogicalKeyboardKey.f12);
    expect(open(), isEmpty);
    expect(fake.cpuDetail, isFalse);
    expect(fake.scopeWatchers, {kMasterPoint: 1}); // the toolbar's
    // A layout takes their place too.
    wm()
      ..open(WindowKind.clock)
      ..open(WindowKind.performance);
    c.read(channelRackProvider.notifier).addSynthUndoable();
    showLayout(wm(), kLayouts['Mixagem']!);
    await t.pumpAndSettle();
    expect(open(), {WindowKind.mixer});
    expect(fake.cpuDetail, isFalse);
  });

  testWidgets('the toolbar on narrow windows, with everything on it', (t) async {
    for (final w in const [1920.0, 1366.0, 1024.0, 800.0, 640.0]) {
      for (final k in const [.8, 1.0, 1.5]) {
        await start(t, size: Size(w, 800));
        c.read(settingsProvider.notifier).setUiScale(k);
        fake
          ..cpuLoadValue = (average: .97, peak: 2.0, lateBlocks: 123456)
          ..peak = (1.5, 1.5);
        c.read(recordingProvider.notifier).toggleRecord();
        c.read(hintProvider.notifier).show('Saída escolhida indisponível: usando Alto-falantes (Realtek High Definition)');
        c.read(projectProvider.notifier).togglePlay();
        await t.pump(const Duration(milliseconds: 600));
        await t.pump(const Duration(milliseconds: 100));
        expect(t.takeException(), isNull, reason: '$w $k');
        // All of it can be reached by scrolling.
        await t.ensureVisible(_k('cpuText'));
        await t.pump();
        final r = t.getRect(_k('cpuText'));
        expect(r.left >= 0 && r.right <= w, isTrue, reason: '$w $k $r');
        expect(_k('masterClip'), findsOneWidget);
        c.read(projectProvider.notifier).togglePlay();
        await t.pump(const Duration(seconds: 9));
        await t.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('a click on the new windows takes the keyboard from the Playlist', (t) async {
    await start(t);
    final id = await c.read(projectProvider.notifier).addFileAt('/abc.wav', lane: 0, frame: 0);
    await levels(t);
    wm()
      ..open(WindowKind.clock)
      ..open(WindowKind.performance);
    await t.pumpAndSettle();
    final kinds = [for (final w in c.read(windowManagerProvider)) w.kind];
    expect(kinds, hasLength(3));
    for (final kind in kinds) {
      c.read(playlistViewProvider.notifier).select({id});
      FocusManager.instance.rootScope.descendants.lastWhere((n) => n.debugLabel == 'playlist').requestFocus();
      await t.pump();
      expect(c.read(editFocusProvider).target, EditTarget.playlist);
      wm().focus(kind);
      await t.pumpAndSettle();
      final window = find.byWidgetPredicate((w) => w is InternalWindow && w.kind == kind);
      await t.tap(find.descendant(of: window, matching: _k('window-title')));
      await t.pumpAndSettle();
      expect(c.read(editFocusProvider).target, EditTarget.none, reason: '$kind');
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pumpAndSettle();
      expect(c.read(projectProvider.notifier).allClips, hasLength(1), reason: '$kind');
    }
  });

  testWidgets('Cenas give the keyboard back to what had it', (t) async {
    await start(t);
    final id = await c.read(projectProvider.notifier).addFileAt('/abc.wav', lane: 0, frame: 0);
    c.read(playlistViewProvider.notifier).select({id});
    wm().open(WindowKind.mixer);
    await t.pumpAndSettle();
    void mixer() => FocusManager.instance.rootScope.descendants.lastWhere((n) => n.debugLabel == 'mixer').requestFocus();
    for (final menu in [false, true]) {
      mixer();
      await t.pumpAndSettle();
      expect(c.read(editFocusProvider).target, EditTarget.none);
      if (menu) {
        await t.tap(find.descendant(of: find.byType(ShellMenuBar), matching: find.text('Ver')));
        await t.pumpAndSettle();
        final entry = find.ancestor(of: find.text('Cenas'), matching: find.byType(MenuItemButton));
        await t.ensureVisible(entry);
        await t.tap(entry);
      } else {
        await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.f7);
        await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      }
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'scenes');
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(c.read(scenesProvider), isNull);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'mixer', reason: 'menu: $menu');
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pumpAndSettle();
      expect(c.read(projectProvider.notifier).allClips, hasLength(1), reason: 'menu: $menu');
    }
    // What had it is gone: the shell takes it, and its keys work.
    mixer();
    await t.pump();
    c.read(scenesProvider.notifier).open();
    await t.pumpAndSettle();
    wm().closeAll();
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.f9);
    await t.pumpAndSettle();
    expect(c.read(windowManagerProvider).map((w) => w.kind), [WindowKind.mixer]);
  });

  testWidgets('the knobs of the Visualizador move as much for what is seen, at any scale', (t) async {
    final got = <double>[];
    for (final k in const [1.0, .8, 1.5]) {
      await start(t);
      c.read(settingsProvider.notifier).setUiScale(k);
      await levels(t);
      c.read(mixerProvider.notifier).applyFxParam(2, 3, kVisView, 0);
      await t.pumpAndSettle();
      final knob = find.descendant(of: find.byType(InternalWindow), matching: find.byType(FxParamKnob)).first;
      final param = t.widget<FxParamKnob>(knob).param;
      final before = c.read(mixerProvider)[2].slots[3].params[param];
      final g = await t.startGesture(t.getCenter(find.descendant(of: knob, matching: find.byType(Knob))));
      for (var i = 0; i < 4; i++) {
        await g.moveBy(Offset(0, (before > .5 ? 5 : -5) * k));
        await t.pump();
      }
      await g.up();
      await t.pumpAndSettle();
      got.add(c.read(mixerProvider)[2].slots[3].params[param] - before);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
    }
    expect(got.first, isNot(0));
    expect(got[1], closeTo(got.first, 1e-6));
    expect(got[2], closeTo(got.first, 1e-6));
  });

  testWidgets('clock and monitor stay inside a small window and go back to their place', (t) async {
    await start(t);
    wm()
      ..open(WindowKind.clock)
      ..open(WindowKind.performance);
    await t.pumpAndSettle();
    Rect at(WindowKind k) => c.read(windowManagerProvider).firstWhere((w) => w.kind == k).rect;
    for (final kind in [WindowKind.clock, WindowKind.performance]) {
      wm().move(kind, const Offset(900, 300), const Size(2200, 1000));
    }
    await t.pumpAndSettle();
    final places = [at(WindowKind.clock), at(WindowKind.performance)];
    t.view.physicalSize = const Size(1000, 700);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    for (final kind in [WindowKind.clock, WindowKind.performance]) {
      expect(at(kind).left, lessThan(1000), reason: '$kind');
      final title = find.descendant(
          of: find.byWidgetPredicate((w) => w is InternalWindow && w.kind == kind), matching: _k('window-title'));
      expect(t.getRect(title).left, lessThan(960), reason: '$kind');
    }
    t.view.physicalSize = const Size(2400, 1200);
    await t.pumpAndSettle();
    expect([at(WindowKind.clock), at(WindowKind.performance)], places);
  });
}

class _Probe extends VisualModel {
  _Probe(super.point);
  VisualFrame? last;
  @override
  bool get wantsLoudness => true;
  @override
  bool onFrame(VisualFrame f, double dt) {
    last = f;
    return false;
  }

  @override
  void clear() {}
}

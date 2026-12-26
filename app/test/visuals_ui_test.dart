import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/preset_store.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/visuals/clock_window.dart';
import 'package:musian/ui/visuals/levels.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

Finder _k(String s) => find.byKey(Key(s));
String _text(WidgetTester t, String key) => t.widget<Text>(_k(key)).data!;

Float32List _tone(int frames, [double amp = .5]) {
  final x = Float32List(frames * 2);
  for (var f = 0; f < frames; f++) {
    x[f * 2] = x[f * 2 + 1] = amp * math.sin(f * .1);
  }
  return x;
}

void main() {
  late FakeEngine fake;
  late ProviderContainer c;

  Future<void> start(WidgetTester t, {Size size = const Size(2400, 900)}) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await t.pumpAndSettle();
  }

  Future<void> openFx(WidgetTester t) async {
    c.read(mixerProvider.notifier).setFx(2, 3, 17);
    c.read(windowManagerProvider.notifier).openEffect(2, 3, size: fxType(17)!.windowSize);
    await t.pumpAndSettle();
  }

  List<double> params() => c.read(mixerProvider)[2].slots[3].params;

  group('effect window', () {
    testWidgets('each view, in both themes, at the default and the smallest size', (t) async {
      await start(t);
      await openFx(t);
      final wm = c.read(windowManagerProvider.notifier);
      for (final theme in MusianThemeId.values) {
        c.read(settingsProvider.notifier).setTheme(theme);
        for (final size in [fxType(17)!.windowSize, kMinWindowSize]) {
          wm.resize(WindowKind.effect, size, const Size(1600, 800));
          for (var v = 0; v < 5; v++) {
            c.read(mixerProvider.notifier).applyFxParam(2, 3, kVisView, v / 4);
            fake.feedScope(_tone(800));
            for (var k = 0; k < 4; k++) {
              await t.pump(const Duration(milliseconds: 50));
            }
            expect(t.takeException(), isNull, reason: '$theme $size $v');
            expect(_k('visScreen$v'), findsOneWidget);
          }
        }
      }
      fake.scopeSignal = null;
      await t.pumpAndSettle();
    });

    testWidgets('the view and its options are the effect\'s: one undo step each', (t) async {
      await start(t);
      await openFx(t);
      final h = c.read(historyProvider.notifier);
      await t.tap(_k('visView1'));
      await t.pumpAndSettle();
      expect(params()[kVisView], .25);
      expect(fake.fxParams[(2, 3)]![kVisView], .25);
      expect(c.read(projectFileProvider).dirty, isTrue);
      await t.tap(_k('visSlope2'));
      await t.tap(_k('visFft0'));
      await t.ensureVisible(_k('visHold')); // the test font is wide
      await t.pumpAndSettle();
      await t.tap(_k('visHold'));
      await t.pumpAndSettle();
      expect([params()[kVisSlope], params()[kVisFft], params()[kVisHold]], [1, 0, 0]);
      h.undo();
      expect(params()[kVisHold], 1);
      h
        ..undo()
        ..undo()
        ..undo();
      expect(params(), fxType(17)!.defaults);
      await t.pumpAndSettle();
      expect(_k('visScreen0'), findsOneWidget);
    });

    testWidgets('Níveis: Reiniciar starts the measures over', (t) async {
      await start(t);
      await openFx(t);
      await t.tap(_k('visView4'));
      await t.pumpAndSettle();
      final steps = c.read(historyProvider).revision;
      fake.loudnessResets.clear();
      await t.tap(_k('visReset'));
      await t.pumpAndSettle();
      expect(fake.loudnessResets, [(2, 3)]);
      expect(c.read(historyProvider).revision, steps); // no edit of the project
    });

    testWidgets('watches its slot only while it is seen, also after moves and a new project', (t) async {
      await start(t);
      await openFx(t);
      int? on((int, int) p) => fake.scopeWatchers[p];
      expect(on((2, 3)), 1);
      final wm = c.read(windowManagerProvider.notifier);
      wm.minimize(WindowKind.effect);
      await t.pumpAndSettle();
      expect(on((2, 3)), isNull);
      wm.openEffect(2, 3);
      await t.pumpAndSettle();
      expect(on((2, 3)), 1);
      expect(c.read(mixerProvider.notifier).moveFx(2, 3, 0), isTrue);
      await t.pumpAndSettle();
      expect(fake.scopeWatchers.keys.where((k) => k.$2 >= 0), [(2, 0)]);
      wm.close(WindowKind.effect);
      await t.pumpAndSettle();
      expect(fake.scopeWatchers.keys.where((k) => k.$2 >= 0), isEmpty);
    });
  });

  group('the measure of Níveis', () {
    int starts() => fake.scopeStarts.where((p) => p.$2 >= 0).length;
    int? on((int, int) p) => fake.scopeWatchers[p];
    /// Until a minimised window is gone: its panel goes with it.
    Future<void> settle(WidgetTester t) async {
      for (var k = 0; k < 25; k++) {
        await t.pump(const Duration(milliseconds: 40));
      }
    }

    testWidgets('goes on whatever hides it, while the window is open', (t) async {
      await start(t);
      await openFx(t);
      await t.tap(_k('visView4'));
      await settle(t);
      final before = starts();
      final wm = c.read(windowManagerProvider.notifier);
      // Another view and back.
      await t.tap(_k('visView1'));
      await settle(t);
      expect(on((2, 3)), 1);
      await t.tap(_k('visView4'));
      await settle(t);
      // The scenes.
      c.read(scenesProvider.notifier).open(0);
      await settle(t);
      expect(on((2, 3)), 1);
      c.read(scenesProvider.notifier).close();
      await settle(t);
      // Covered, minimised.
      wm
        ..open(WindowKind.mixer)
        ..toggleMaximize(WindowKind.mixer, const Size(2400, 800));
      await settle(t);
      expect(c.read(visualShownProvider(WindowKind.effect)), isFalse);
      expect(on((2, 3)), 1);
      fake.scopeReads = fake.loudnessCalls = 0;
      c.read(appSettingsProvider.notifier).set(kVisualSettings, 'output', 'off');
      await t.pump();
      fake.scopeReads = 0;
      for (var k = 0; k < 30; k++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect((fake.scopeReads, fake.loudnessCalls), (0, 3));
      wm.minimize(WindowKind.effect);
      await settle(t);
      expect(on((2, 3)), 1);
      wm.openEffect(2, 3, size: fxType(17)!.windowSize);
      await settle(t);
      // The effect moves, in the insert and with it.
      c.read(mixerProvider.notifier).moveFx(2, 3, 0);
      await settle(t);
      expect(on((2, 0)), 1);
      expect(starts(), before);
      wm.close(WindowKind.effect);
      await t.pumpAndSettle();
      expect(on((2, 0)), isNull);
    });

    LevelsModel shown(WidgetTester t) => t
        .widgetList<CustomPaint>(find.descendant(of: _k('visScreen4'), matching: find.byType(CustomPaint)))
        .map((x) => x.painter)
        .whereType<LevelsPainter>()
        .single
        .model;

    Loudness level(double v) => (
          live: true, momentary: v, shortTerm: v, integrated: v, truePeak: v, //
          peakL: v, peakR: v, rmsL: v, rmsR: v,
        );

    /// Plays [seconds], every frame with sound.
    Future<void> play(WidgetTester t, double seconds) async {
      for (var k = 0; k < seconds * 60; k++) {
        fake
          ..pos += 800
          ..feedScope(_tone(800));
        await t.pump(const Duration(milliseconds: 16));
      }
    }

    testWidgets('"desde" stays when the effect moves while it plays', (t) async {
      await start(t);
      await openFx(t);
      c.read(projectProvider.notifier).seek(48000 * 5);
      await t.tap(_k('visView4'));
      await settle(t);
      c.read(projectProvider.notifier).togglePlay();
      fake.loudnessValue = level(-14);
      await play(t, 1);
      expect(shown(t).since, 48000 * 5);
      for (final (from, to) in [(3, 0), (0, 6), (6, 3)]) {
        c.read(mixerProvider.notifier).moveFx(2, from, to);
        await play(t, .5);
        expect(shown(t).since, 48000 * 5, reason: '$from to $to');
      }
      fake.loudnessValue = null;
      fake.scopeSignal = null;
      c.read(projectProvider.notifier).togglePlay();
      await t.pumpAndSettle();
    });

    testWidgets('"desde" is where it played from, also after a jump unseen', (t) async {
      await start(t);
      await openFx(t);
      final project = c.read(projectProvider.notifier), wm = c.read(windowManagerProvider.notifier);
      await t.tap(_k('visView4'));
      await settle(t);
      wm.minimize(WindowKind.effect);
      await settle(t);
      // Moved and played at once, before the next look.
      project.seek(48000 * 20);
      project.togglePlay();
      fake.loudnessValue = level(-14);
      await play(t, 2);
      wm.openEffect(2, 3, size: fxType(17)!.windowSize);
      await play(t, .5);
      expect(shown(t).since, 48000 * 20);
      // Another start, in silence; the jump comes while it plays.
      fake.loudnessValue = null;
      await t.tap(_k('visReset'));
      await play(t, .5);
      wm.minimize(WindowKind.effect);
      await play(t, .3);
      fake.pos = 48000 * 60;
      await t.pump(const Duration(milliseconds: 16));
      fake.loudnessValue = level(-14);
      await play(t, 1.5);
      wm.openEffect(2, 3, size: fxType(17)!.windowSize);
      await play(t, .3);
      expect(shown(t).since, closeTo(48000 * 60, 1600));
      fake.loudnessValue = null;
      fake.scopeSignal = null;
      project.togglePlay();
      await t.pumpAndSettle();
    });

    testWidgets('ends with the effect and with the project', (t) async {
      await start(t);
      await openFx(t);
      await t.tap(_k('visView4'));
      await settle(t);
      c.read(windowManagerProvider.notifier).minimize(WindowKind.effect);
      await settle(t);
      c.read(mixerProvider.notifier).setFx(2, 3, 0);
      await t.pumpAndSettle();
      expect(fake.scopeWatchers.keys.where((p) => p.$2 >= 0), isEmpty);
      await openFx(t);
      await t.tap(_k('visView4'));
      await settle(t);
      await t.runAsync(() => c.read(projectFileProvider.notifier).newProject());
      await t.pumpAndSettle();
      expect(fake.scopeWatchers.keys.where((p) => p.$2 >= 0), isEmpty);
      fake.loudnessCalls = 0;
      await t.pump(const Duration(seconds: 3));
      expect(fake.loudnessCalls, 0);
    });

    testWidgets('without Níveis nothing is held', (t) async {
      await start(t);
      await openFx(t);
      c.read(windowManagerProvider.notifier).minimize(WindowKind.effect);
      await t.pumpAndSettle();
      expect(on((2, 3)), isNull);
    });
  });

  group('what was stored', () {
    testWidgets('an old project and an old preset: what they lack is the default', (t) async {
      final old = slotFromDoc(FxDoc.fromJson({
        'slot': 3, 'type': 17, 'params': [.25, .5], 'mix': 1, //
      }))!;
      final d = fxType(17)!.defaults;
      expect(old.params, [.25, .5, ...d.skip(2)]);
      final longer = slotFromDoc(FxDoc.fromJson({
        'slot': 3, 'type': 17, 'params': [1, for (var k = 0; k < 20; k++) .5], //
      }))!;
      expect(longer.params, hasLength(d.length));
      final preset = Preset(path: 'x', kind: PresetKind.effect, type: 'fx17', data: const {'params': [.5], 'mix': 1});
      expect(fxStateOf(preset, 17)!.params, [.5, ...d.skip(1)]);

      await start(t);
      final m = c.read(mixerProvider.notifier)..setFx(2, 3, 17);
      m.applyFxParam(2, 3, kVisView, .5);
      m.applyFxParam(2, 3, kVisFft, 1);
      final doc = captureDocument(c);
      final json = (jsonDecode(jsonEncode(doc.toJson())) as Map).cast<String, Object?>();
      final back = slotFromDoc(ProjectDocument.fromJson(json).mixer.expand((i) => i.fx).single)!;
      expect((visViewOf(back.params[kVisView]), visFftOf(back.params[kVisFft])), (2, 8192));
      await t.pumpAndSettle();
    });

    testWidgets('an automated Vista shows as it plays, and the stored one after', (t) async {
      await start(t);
      await openFx(t);
      c.read(automationsProvider.notifier).createClip(const AutoTarget(kAutoFxParam, 2, 3, kVisView), 'Vista', 0);
      fake.autoValues[(kAutoFxParam, 2, 3, kVisView)] = .5;
      final project = c.read(projectProvider.notifier);
      if (!c.read(projectProvider).songMode) project.toggleSongMode();
      expect(_k('visScreen0'), findsOneWidget);
      project.togglePlay();
      for (var k = 0; k < 3; k++) {
        fake.pos += 800;
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(_k('visScreen2'), findsOneWidget);
      expect(params()[kVisView], 0); // the clip changes nothing in the project
      project.togglePlay();
      await t.pumpAndSettle();
      expect(_k('visScreen0'), findsOneWidget);
    });
  });

  group('toolbar', () {
    testWidgets('output: a click goes through wave, spectrum and off; the menu too; kept', (t) async {
      await start(t);
      String mode() => c.read(appSettingsProvider).get(kVisualSettings, 'output', 'wave');
      expect(fake.scopeWatchers, {kMasterPoint: 1});
      await t.tap(_k('outputPanel'));
      await t.pumpAndSettle();
      expect(mode(), 'spectrum');
      await t.tap(_k('outputPanel'));
      await t.pumpAndSettle();
      expect(mode(), 'off');
      expect(fake.scopeWatchers, isEmpty); // off costs nothing
      await t.tap(_k('outputPanel'), buttons: kSecondaryButton);
      await t.pumpAndSettle();
      await t.tap(_k('output-wave'));
      await t.pumpAndSettle();
      expect(mode(), 'wave');
      expect(fake.scopeWatchers, {kMasterPoint: 1});
    });

    testWidgets('clipping stays red until clicked', (t) async {
      await start(t);
      fake.peak = (.99, .5);
      c.read(projectProvider.notifier).togglePlay();
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      expect(_k('masterClip'), findsNothing);
      fake.peak = (.5, 1.01);
      await t.pump(const Duration(milliseconds: 16));
      fake.peak = (.1, .1);
      await t.pump(const Duration(milliseconds: 16));
      expect(_k('masterClip'), findsOneWidget);
      c.read(projectProvider.notifier).togglePlay();
      await t.pumpAndSettle();
      expect(_k('masterClip'), findsOneWidget);
      await t.tap(_k('masterMeterBox'));
      await t.pumpAndSettle();
      expect(_k('masterClip'), findsNothing);
      // Another project has not clipped yet.
      fake.peak = (1.2, 0);
      c.read(projectProvider.notifier).togglePlay();
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      fake.peak = (0, 0);
      c.read(projectProvider.notifier).togglePlay();
      await t.pumpAndSettle();
      expect(_k('masterClip'), findsOneWidget);
      await t.runAsync(() => c.read(projectFileProvider.notifier).newProject());
      await t.pumpAndSettle();
      expect(_k('masterClip'), findsNothing);
    });

    testWidgets('CPU: percent, red over 85, late blocks; double click opens the monitor', (t) async {
      await start(t);
      fake.cpuLoadValue = (average: .123, peak: .3, lateBlocks: 0);
      await t.pump(const Duration(milliseconds: 500));
      expect(_text(t, 'cpuText'), 'CPU 12 %');
      expect(_k('cpuLate'), findsNothing);
      fake.cpuLoadValue = (average: .9, peak: 1.2, lateBlocks: 3);
      await t.pump(const Duration(milliseconds: 500));
      await t.pump();
      expect(_text(t, 'cpuText'), 'CPU 90 %');
      expect(t.widget<Text>(_k('cpuText')).style!.color, isNot(Colors.white));
      expect(_text(t, 'cpuLate'), '3 falhas');
      await t.tap(_k('cpuText'));
      await t.pump(const Duration(milliseconds: 50));
      await t.tap(_k('cpuText'));
      await t.pumpAndSettle();
      expect(c.read(windowManagerProvider).single.kind, WindowKind.performance);
    });

    testWidgets('a click on the time changes between time and bars; kept', (t) async {
      await start(t);
      fake.pos = 48000 * 3; // 3 s at 120: bar 2, beat 3
      c.read(projectProvider.notifier).tick();
      await t.pump();
      expect(_text(t, 'visor'), '0:03:00');
      await t.tap(_k('visor'));
      await t.pumpAndSettle();
      expect(_text(t, 'visor'), '2:3:00');
      expect(c.read(appSettingsProvider).get(kVisualSettings, 'toolbarBars', false), isTrue);
    });
  });

  group('clock', () {
    test('bars, beats and ticks follow the signature', () {
      String at(int tick, [BarMap? b]) => barsText(tick.toDouble(), b ?? BarMap.fourFour);
      expect([at(0), at(95), at(96), at(383), at(384), at(384 * 9)], //
          ['1:1:00', '1:1:95', '1:2:00', '1:4:95', '2:1:00', '10:1:00']);
      final b = BarMap([(tick: 0, num: 7, den: 8), (tick: 336, num: 3, den: 4)]);
      expect([at(47, b), at(48, b), at(335, b), at(336, b), at(336 + 288, b)],
          ['1:1:47', '1:2:00', '1:7:47', '2:1:00', '3:1:00']);
      expect(timeText(48000 * 61 + 24000, 48000), '1:01:50');
    });

    testWidgets('the big one: its own choice, as large as its window', (t) async {
      await start(t);
      c.read(windowManagerProvider.notifier).open(WindowKind.clock);
      await t.pumpAndSettle();
      expect(_text(t, 'bigClock'), '1:1:00');
      final small = t.getRect(_k('bigClock')).width; // as scaled
      c.read(windowManagerProvider.notifier).resize(WindowKind.clock, const Size(900, 420), const Size(1600, 800));
      await t.pumpAndSettle();
      expect(t.getRect(_k('bigClock')).width, greaterThan(small * 1.5));
      await t.tap(_k('bigClock'));
      await t.pumpAndSettle();
      expect(_text(t, 'bigClock'), '0:00:00');
      expect(_text(t, 'visor'), '0:00:00');
      expect(c.read(appSettingsProvider).get(kVisualSettings, 'clockBars', true), isFalse);
    });
  });

  testWidgets('monitor: costliest first, by name, measured only while it is seen', (t) async {
    await start(t);
    c.read(channelRackProvider.notifier).addSynthUndoable();
    final id = c.read(channelRackProvider).last.id;
    c.read(mixerProvider.notifier)
      ..rename(2, 'Baixo')
      ..setFx(2, 3, 3);
    fake
      ..cpuLoadValue = (average: .40, peak: .55, lateBlocks: 2)
      ..cpuItemsValue = [
        (kind: LoadKind.insert, id: 2, slot: -1, load: .20),
        (kind: LoadKind.effect, id: 2, slot: 3, load: .15),
        (kind: LoadKind.channel, id: id, slot: -1, load: .10),
        (kind: LoadKind.insert, id: 0, slot: -1, load: .05),
      ];
    expect(fake.cpuDetail, isFalse);
    c.read(windowManagerProvider.notifier).open(WindowKind.performance);
    await t.pumpAndSettle();
    expect(fake.cpuDetail, isTrue);
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
    expect([for (var k = 0; k < 5; k++) '${_text(t, 'loadName$k')}|${_text(t, 'loadValue$k')}'], [
      'Baixo|20.0 %',
      'Reverb — Baixo|15.0 %',
      '${c.read(channelRackProvider).last.name}|10.0 %',
      'Master|5.0 %',
      'Outros|5.0 %', // what the average has and no channel or insert
    ]);
    expect(find.text('2 falhas'), findsWidgets);
    c.read(windowManagerProvider.notifier).minimize(WindowKind.performance);
    await t.pumpAndSettle();
    expect(fake.cpuDetail, isFalse);
  });

  group('Cenas', () {
    testWidgets('from the menu; the views below rest; Esc closes', (t) async {
      await start(t);
      await openFx(t);
      await t.tap(find.text('Ver'));
      await t.pumpAndSettle();
      expect([for (final s in ['Relógio grande', 'Monitor de desempenho']) find.text(s).evaluate().length], [1, 1]);
      await t.tap(find.text('Cenas'));
      await t.pumpAndSettle();
      expect(_k('scenes'), findsOneWidget);
      expect(t.getSize(_k('scenes')), const Size(2400, 900));
      expect(fake.scopeWatchers, {kMasterPoint: 1}); // the scene's own
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(c.read(scenesProvider), 1);
      await t.sendKeyEvent(LogicalKeyboardKey.digit3);
      expect(c.read(scenesProvider), 2);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(_k('scenes'), findsNothing);
      expect(fake.scopeWatchers, {kMasterPoint: 1, (2, 3): 1});
      c.read(scenesProvider.notifier).open();
      expect(c.read(scenesProvider), 2); // the one shown last
    });

    testWidgets('messages, the lost device and the recording show over them', (t) async {
      await start(t);
      c.read(scenesProvider.notifier).open(0);
      await t.pump(const Duration(seconds: 4)); // the bar has gone
      expect(_k('sceneHint'), findsNothing);
      expect(_k('sceneRecord'), findsNothing);
      c.read(hintProvider.notifier).show('Erro ao gravar — disco cheio');
      await t.pump();
      expect(find.descendant(of: _k('sceneHint'), matching: find.text('Erro ao gravar — disco cheio')), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      expect(_k('sceneHint'), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.keyR);
      await t.pump();
      expect(c.read(recordingProvider).record, isTrue);
      expect(_k('sceneRecord'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.keyR);
      await t.pump();
      expect(_k('sceneRecord'), findsNothing);
      fake.deviceOn = false;
      c.read(projectProvider.notifier).tick();
      await t.pump();
      expect(_k('sceneAudio'), findsOneWidget);
      fake.deviceOn = true;
      await t.tap(_k('sceneAudio'));
      await t.pump();
      expect(c.read(projectProvider).audioOk, isTrue);
      expect(_k('sceneAudio'), findsNothing);
      await t.pump(const Duration(seconds: 5));
      c.read(scenesProvider.notifier).close();
      await t.pumpAndSettle();
    });

    testWidgets('nothing of it overlaps on narrow windows', (t) async {
      for (final w in [1280.0, 800.0, 640.0, 480.0, 360.0]) {
        await start(t, size: Size(w, 480));
        t.takeException(); // the shell itself is not made for the smallest
        c.read(scenesProvider.notifier).open(0);
        c.read(recordingProvider.notifier).toggleRecord();
        fake.deviceOn = false;
        c.read(projectProvider.notifier).tick();
        c.read(hintProvider.notifier).show('Não foi possível abrir este arquivo: ele não existe mais ou está em uso');
        await t.pump();
        final all = [for (final k in ['sceneAudio', 'sceneHint', 'sceneRecord']) t.getRect(_k(k)).deflate(.5)];
        for (final (i, a) in all.indexed) {
          expect((Offset.zero & Size(w, 480)).expandToInclude(a), Offset.zero & Size(w, 480), reason: '$w $a');
          for (final b in all.skip(i + 1)) {
            expect(a.overlaps(b), isFalse, reason: '$w $a $b');
          }
        }
        expect(t.takeException(), isNull);
        await t.pump(const Duration(seconds: 5));
        c.read(scenesProvider.notifier).close();
        await t.pump();
        t.takeException();
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('they close when the app needs an answer', (t) async {
      await start(t);
      c.read(channelRackProvider.notifier).addSynthUndoable();
      await t.pumpAndSettle();
      c.read(scenesProvider.notifier).open(0);
      await t.pumpAndSettle();
      final exit = t.binding.handleRequestAppExit();
      await t.pumpAndSettle();
      expect(c.read(scenesProvider), isNull);
      expect(find.text('Cancelar'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape); // the question has the keyboard
      await t.pumpAndSettle();
      expect(find.text('Cancelar'), findsNothing);
      expect(await exit, AppExitResponse.cancel);
    });

    testWidgets('play works, nothing is edited unseen', (t) async {
      await start(t);
      await c.read(projectProvider.notifier).addFile('/k/kick.wav');
      await t.pumpAndSettle();
      final song = c.read(projectProvider).songMode, edits = c.read(historyProvider).revision;
      c.read(scenesProvider.notifier).open(0);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      expect(c.read(projectProvider).isPlaying, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      expect(c.read(projectProvider).isPlaying, isFalse);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyEvent(LogicalKeyboardKey.keyN);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      for (final k in [LogicalKeyboardKey.keyL, LogicalKeyboardKey.delete, LogicalKeyboardKey.f9, LogicalKeyboardKey.f4]) {
        await t.sendKeyEvent(k);
      }
      await t.pumpAndSettle();
      expect(c.read(projectProvider).songMode, song);
      expect(c.read(historyProvider).revision, edits);
      expect(c.read(windowManagerProvider), isEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.f9); // the shell has the keyboard again
      expect(c.read(windowManagerProvider), hasLength(1));
      await t.pumpAndSettle();
    });
  });

  testWidgets('nothing sounds: no frames are asked for', (t) async {
    await start(t);
    await openFx(t);
    await t.pump(const Duration(seconds: 1));
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
  });
}

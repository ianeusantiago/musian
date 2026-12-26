import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/visuals/levels.dart';
import 'package:musian/ui/visuals/look.dart';
import 'package:musian/ui/visuals/scenes.dart';
import 'package:musian/ui/visuals/scope.dart';
import 'package:musian/ui/visuals/spectrogram.dart';
import 'package:musian/ui/visuals/spectrum.dart';
import 'package:musian/ui/visuals/stereo.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';
import 'visuals_signal.dart';

/// Pictures of every view and scene in both themes, from a fixed signal. They
/// are written to the folder VISUAL_SHOTS names, to be looked at. Without it a
/// short signal has to do, and only that none is blank is checked.
void main() {
  final dir = Platform.environment['VISUAL_SHOTS'];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestFonts();
    await loadLiquid(); // here: a test's own clock would never finish it
  });

  Future<void> shootKey(WidgetTester t, String name, MusianThemeId theme, GlobalKey key) async {
    await t.runAsync(() async {
      final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await box.toImage();
      final raw = (await image.toByteData())!;
      final seen = <int>{for (var i = 0; i < raw.lengthInBytes; i += 4 * 97) raw.getUint32(i)};
      expect(seen.length, greaterThan(12), reason: '$name is blank');
      if (dir != null) {
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        File('$dir/$name-${theme.name}.png')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(png.buffer.asUint8List());
      }
      image.dispose();
    });
  }

  Future<void> shoot(WidgetTester t, String name, MusianThemeId theme, Widget child, Size size) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final key = GlobalKey();
    await t.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: musianTheme(theme),
        home: RepaintBoundary(key: key, child: child)));
    await t.pump();
    await t.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50)); // images and shader
    });
    await t.pump();
    await shootKey(t, name, theme, key);
  }

  /// With the shadows as on screen (tests draw them as hard bands).
  void pictures(String name, Future<void> Function(WidgetTester) body) => testWidgets(name, (t) async {
        debugDisableShadows = false;
        try {
          await body(t);
        } finally {
          debugDisableShadows = true;
        }
      });

  final models = <String, (VisualModel, CustomPainter Function(VisualLook))>{};
  void add<M extends VisualModel>(String name, M m, CustomPainter Function(M, VisualLook) painter) =>
      models[name] = (m, (l) => painter(m, l));

  for (final theme in MusianThemeId.values) {
    pictures('views, ${theme.name}', (t) async {
      models.clear();
      add('onda', ScopeModel(kMasterPoint), (m, l) => ScopePainter(m, l));
      add('onda-2s', ScopeModel(kMasterPoint, timeMs: 2000), (m, l) => ScopePainter(m, l));
      add('espectro', SpectrumModel(kMasterPoint, slope: 3), (m, l) => SpectrumPainter(m, l));
      add('espectrograma', SpectrogramModel(kMasterPoint), (m, l) => SpectrogramPainter(m, l));
      add('estereo', StereoModel(kMasterPoint), (m, l) => StereoPainter(m, l));
      add('niveis', LevelsModel(kMasterPoint), (m, l) => LevelsPainter(m, l));
      playSong([for (final v in models.values) v.$1], seconds: dir == null ? .5 : 9);
      for (final MapEntry(:key, :value) in models.entries) {
        await shoot(
            t,
            key,
            theme,
            Builder(
                builder: (c) => ColoredBox(
                    color: Theme.of(c).extension<MusianPalette>()!.panel,
                    child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: GlassScreen(child: CustomPaint(painter: value.$2(VisualLook.of(c))))))),
            const Size(640, 340));
      }
      // The panes of a window of 240x140 and of 420x220, and a late start.
      (models['niveis']!.$1 as LevelsModel).since = 48000 * 83;
      for (final (tag, pane) in const [('min', Size(220, 60)), ('pequeno', Size(400, 120)), ('desde', Size(620, 274))]) {
        for (final name in ['niveis', 'estereo', 'espectro', 'espectrograma']) {
          final (_, painter) = models[name]!;
          await shoot(
              t,
              '$name-$tag',
              theme,
              Builder(
                  builder: (c) => ColoredBox(
                      color: Theme.of(c).extension<MusianPalette>()!.panel,
                      child: GlassScreen(child: CustomPaint(painter: painter(VisualLook.of(c)))))),
              pane);
        }
      }
    });

    pictures('the app, ${theme.name}', (t) async {
      final fake = FakeEngine();
      final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
      addTearDown(c.dispose);
      const size = Size(1680, 960);
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final key = GlobalKey();
      await t.pumpWidget(
          RepaintBoundary(key: key, child: UncontrolledProviderScope(container: c, child: const MusianApp())));
      c.read(settingsProvider.notifier).setTheme(theme);
      c.read(channelRackProvider.notifier).addSynthUndoable();
      c.read(mixerProvider.notifier)
        ..setFx(2, 3, 17)
        ..setFx(2, 1, 3);
      c.read(windowManagerProvider.notifier)
        ..openEffect(2, 3, size: const Size(640, 400))
        ..open(WindowKind.clock)
        ..open(WindowKind.performance)
        ..move(WindowKind.effect, const Offset(-360, -140), size)
        ..move(WindowKind.clock, const Offset(370, -60), size)
        ..move(WindowKind.performance, const Offset(350, 130), size);
      fake
        ..pos = 48000 * 7 + 11000
        ..loudnessValue = (
          live: true, momentary: -13.8, shortTerm: -14.6, integrated: -14.9, truePeak: -.7, //
          peakL: -1.1, peakR: -1.4, rmsL: -15.2, rmsR: -15.6,
        )
        ..cpuLoadValue = (average: .31, peak: .47, lateBlocks: 2)
        ..cpuItemsValue = [
          (kind: LoadKind.insert, id: 2, slot: -1, load: .142),
          (kind: LoadKind.effect, id: 2, slot: 1, load: .104),
          (kind: LoadKind.channel, id: c.read(channelRackProvider).last.id, slot: -1, load: .081),
          (kind: LoadKind.insert, id: 0, slot: -1, load: .022),
          (kind: LoadKind.effect, id: 2, slot: 3, load: .004),
        ];
      c.read(projectProvider.notifier).tick();
      await t.pump(const Duration(milliseconds: 500));
      for (var v = 0; v < 5; v++) {
        c.read(mixerProvider.notifier).applyFxParam(2, 3, 0, v / 4);
        final heard = StereoHistory(48000);
        for (var k = 0; k < (dir == null ? 6 : 40); k++) {
          final x = song(k * 800, 800);
          fake.feedScope(x);
          heard.add(x);
          if (k % 4 == 0) fake.spectrumValue = (live: true, db: spectrumOf(heard, 4096));
          await t.pump(const Duration(milliseconds: 16));
        }
        // The images of the spectrogram are made outside the test's clock.
        for (var k = 0; k < 4; k++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          await t.pump(const Duration(milliseconds: 16));
        }
        await shootKey(t, 'app-$v', theme, key);
      }
      c.read(scenesProvider.notifier).open(0);
      c.read(recordingProvider.notifier).toggleRecord();
      c.read(hintProvider.notifier).show('Dispositivo de entrada não encontrado');
      fake.deviceOn = false;
      c.read(projectProvider.notifier).tick();
      for (var k = 0; k < 12; k++) {
        fake.feedScope(song(k * 800, 800));
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await t.pump(const Duration(milliseconds: 16));
      await shootKey(t, 'cenas-avisos', theme, key);
      c.read(scenesProvider.notifier).close();
      fake
        ..scopeSignal = null
        ..spectrumValue = null
        ..loudnessValue = null;
      await t.pumpAndSettle();
    });

    pictures('scenes, ${theme.name}', (t) async {
      final m = SceneModel();
      playSong([m], seconds: dir == null ? .5 : 6.02);
      for (final (i, name) in const ['liquido', 'placa', 'aneis'].indexed) {
        await shoot(t, 'cena-$name', theme, SceneView(scene: i, model: m), const Size(1280, 720));
      }
    });
  }
}

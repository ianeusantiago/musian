@Tags(['shots'])
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/visuals/levels.dart';
import 'package:musian/ui/visuals/look.dart';
import 'package:musian/ui/visuals/scenes.dart';
import 'package:musian/ui/visuals/scope.dart';
import 'package:musian/ui/visuals/spectrogram.dart';
import 'package:musian/ui/visuals/spectrum.dart';
import 'package:musian/ui/visuals/stereo.dart';

import 'visuals_signal.dart';

/// Pictures of every view and scene in both themes, from a fixed signal. They
/// are written where VISUAL_SHOTS points (nothing is compared); without it the
/// test only checks that everything paints something.
void main() {
  final dir = Platform.environment['VISUAL_SHOTS'];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestFonts();
  });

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
    await t.runAsync(() async {
      final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await box.toImage();
      final raw = (await image.toByteData())!;
      final seen = <int>{for (var i = 0; i < raw.lengthInBytes; i += 4 * 97) raw.getUint32(i)};
      expect(seen.length, greaterThan(40), reason: '$name is blank');
      if (dir != null) {
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        File('$dir/$name-${theme.name}.png')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(png.buffer.asUint8List());
      }
      image.dispose();
    });
  }

  final models = <String, (VisualModel, CustomPainter Function(VisualLook))>{};
  void add<M extends VisualModel>(String name, M m, CustomPainter Function(M, VisualLook) painter) =>
      models[name] = (m, (l) => painter(m, l));

  for (final theme in MusianThemeId.values) {
    testWidgets('views, ${theme.name}', (t) async {
      models.clear();
      add('onda', ScopeModel(kMasterPoint), (m, l) => ScopePainter(m, l));
      add('onda-2s', ScopeModel(kMasterPoint, timeMs: 2000), (m, l) => ScopePainter(m, l));
      add('espectro', SpectrumModel(kMasterPoint, slope: 3), (m, l) => SpectrumPainter(m, l));
      add('espectrograma', SpectrogramModel(kMasterPoint), (m, l) => SpectrogramPainter(m, l));
      add('estereo', StereoModel(kMasterPoint), (m, l) => StereoPainter(m, l));
      add('niveis', LevelsModel(kMasterPoint), (m, l) => LevelsPainter(m, l));
      playSong([for (final v in models.values) v.$1], seconds: 9);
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
    });

    testWidgets('scenes, ${theme.name}', (t) async {
      await t.runAsync(loadLiquid);
      final m = SceneModel();
      playSong([m], seconds: 6.02);
      for (final (i, name) in const ['liquido', 'placa', 'aneis'].indexed) {
        await shoot(t, 'cena-$name', theme, SceneView(scene: i, model: m), const Size(1280, 720));
      }
    });
  }
}

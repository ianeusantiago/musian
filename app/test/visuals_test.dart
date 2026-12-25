import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/plugin_catalog.dart';

void main() {
  group('catalog', () {
    test('Visualizador mirrors engine/src/fx/visualizer', () {
      final t = fxType(17)!;
      expect(t.name, 'Visualizador');
      expect(t.defaults, [0.0, closeTo(math.log(4) / math.log(400), 1e-7), 1.0, 0.5, 0.0, 1.0, 0.5, 0.0]);
      String f(int p, double v) => t.params[p].format(v);
      expect([for (var k = 0; k < 5; k++) f(0, k / 4)], ['Onda', 'Espectro', 'Espectrograma', 'Estéreo', 'Níveis']);
      expect([f(1, 0), f(1, t.defaults[1]), f(1, 1)], ['5.0 ms', '20 ms', '2.00 s']);
      expect([f(2, 0), f(2, 1)], ['Desligado', 'Ligado']);
      expect([f(3, 0), f(3, .5), f(3, 1)], ['2048', '4096', '8192']);
      expect([f(4, 0), f(4, .5), f(4, 1)], ['0 dB/oit', '3 dB/oit', '4.5 dB/oit']);
      expect([f(6, 0), f(6, .5), f(6, 1)], ['-120 dB', '-90 dB', '-60 dB']);
      expect([f(7, 0), f(7, 1)], ['0.0 dB', '24.0 dB']);
    });

    test('it is under Análise in the Plugin Picker', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final e = c.read(pluginCatalogProvider).singleWhere((e) => e.id == 'fx.17');
      expect((e.name, e.category, e.fxType), ('Visualizador', 'Análise', 17));
    });
  });
}

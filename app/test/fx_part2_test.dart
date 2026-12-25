import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/controls/knob.dart';
import 'package:musian/ui/fx/effect_window.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

const _ids = [11, 12, 13, 14, 15, 16];

ProviderContainer _container(FakeEngine fake) =>
    ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);

Finder _k(String s) => find.byKey(Key(s));

Future<void> _mixerOn2(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.f9);
  await tester.pumpAndSettle();
  c.read(selectedInsertProvider.notifier).select(2);
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, ProviderContainer c, int type) async {
  c.read(mixerProvider.notifier).setFx(2, 0, type);
  c.read(windowManagerProvider.notifier).openEffect(2, 0);
  await tester.pumpAndSettle();
}

double _log(double x, double lo, double hi) => math.log(x / lo) / math.log(hi / lo);

void main() {
  group('specs mirror the engine', () {
    String f(int type, int p, double v) => fxType(type)!.params[p].format(v);

    test('ids, names and parameter counts', () {
      expect([for (final id in _ids) fxType(id)?.name],
          ['Chorus', 'Flanger', 'Phaser', 'Saturation', 'Bitcrusher', 'Utility']);
      final src = File('../engine/src/fx/fx_factory.cpp').readAsStringSync();
      final counts = [
        for (final m in RegExp(r'-?\d+').allMatches(
            RegExp(r'kCounts\[kFxTypes\] = \{([^}]*)\}').firstMatch(src)!.group(1)!))
          int.parse(m.group(0)!),
      ];
      for (final t in kFxTypes) {
        expect(t.params.length, counts[t.id], reason: t.name);
      }
    });

    test('normalised defaults', () {
      final want = {
        11: [_log(0.8, 0.05, 8), 0.5, 10 / 35, 1 / 3, 1.0, 0.5],
        12: [_log(0.3, 0.05, 8), 0.6, 0.5, 1.45 / 1.9, 0.5],
        13: [_log(0.5, 0.05, 8), 0.5, _log(800, 100, 4000), 0.2, 0.4 / 0.95, 0.5],
        14: [1 / 3, 0.0, 0.5, 0.375],
        15: [7 / 15, _log(4, 1, 50), 0.0, 0.5],
        16: [0.5, 0.5, 0.5, 0.0, 0.0, 0.0, 0.0],
      };
      for (final id in _ids) {
        final d = fxType(id)!.defaults;
        for (var k = 0; k < d.length; k++) {
          expect(d[k], closeTo(want[id]![k], 1e-9), reason: '$id/$k');
        }
      }
    });

    test('units at the ends and at the default', () {
      final want = {
        11: [
          ['0.05 Hz', '0.80 Hz', '8.00 Hz'],
          ['0 %', '50 %', '100 %'],
          ['5.0 ms', '15 ms', '40 ms'],
          ['1', '2', '4'],
          ['0 %', '100 %', '100 %'],
          ['0 %', '50 %', '100 %'],
        ],
        12: [
          ['0.05 Hz', '0.30 Hz', '8.00 Hz'],
          ['0 %', '60 %', '100 %'],
          ['0.1 ms', '1.0 ms', '10 ms'],
          ['-95 %', '50 %', '95 %'],
          ['0°', '90°', '180°'],
        ],
        13: [
          ['0.05 Hz', '0.50 Hz', '8.00 Hz'],
          ['0 %', '50 %', '100 %'],
          ['100 Hz', '800 Hz', '4.00 kHz'],
          ['2', '4', '12'],
          ['0 %', '40 %', '95 %'],
          ['0°', '90°', '180°'],
        ],
        14: [
          ['0.0 dB', '12.0 dB', '36.0 dB'],
          ['Fita', 'Fita', 'Corte duro'],
          ['-6.0 dB', '0.0 dB', '6.0 dB'],
          ['-24.0 dB', '-6.0 dB', '24.0 dB'],
        ],
        15: [
          ['1 bit', '8 bits', '16 bits'],
          ['1.0x', '4.0x', '50.0x'],
          ['Desligado', 'Desligado', 'Ligado'],
          ['-24.0 dB', '0.0 dB', '24.0 dB'],
        ],
        16: [
          ['-24.0 dB', '0.0 dB', '24.0 dB'],
          ['100 % E', 'Centro', '100 % D'],
          ['0 %', '100 %', '200 %'],
          for (var k = 0; k < 4; k++) ['Desligado', 'Desligado', 'Ligado'],
        ],
      };
      for (final id in _ids) {
        final ps = fxType(id)!.params;
        expect([for (final p in ps) [p.format(0), p.format(p.defaultValue), p.format(1)]], want[id],
            reason: '$id');
      }
    });

    test('stepped parameters', () {
      expect([for (var k = 0; k < 4; k++) f(11, 3, k / 3)], ['1', '2', '3', '4']);
      expect([for (var k = 0; k < 6; k++) f(13, 3, k / 5)], ['2', '4', '6', '8', '10', '12']);
      expect([for (var k = 0; k < 4; k++) f(14, 1, k / 3)],
          ['Fita', 'Válvula', 'Corte suave', 'Corte duro']);
      expect([for (final k in [0, 1, 15]) f(15, 0, k / 15)], ['1 bit', '2 bits', '16 bits']);
      expect([for (final (t, k) in [(11, 3), (13, 3), (14, 1), (15, 0)]) fxType(t)!.params[k].steps],
          [4, 6, 4, 16]);
    });

    test('no "-0" just under the middle', () {
      expect(f(12, 3, 0.499), '0 %');
      expect(f(14, 2, 0.4999), '0.0 dB');
      expect(f(16, 0, 0.4999), '0.0 dB');
      expect(f(16, 1, 0.499), 'Centro');
      expect(f(16, 1, 0.25), '50 % E');
    });
  });

  group('categories', () {
    test('every id 1..17 has exactly one', () {
      for (var id = 1; id <= 17; id++) {
        expect(kFxCategories.where((c) => c.ids.contains(id)).length, 1, reason: '$id');
      }
      expect([for (final c in kFxCategories) c.name],
          ['Filtro e EQ', 'Dinâmica', 'Tempo e espaço', 'Modulação', 'Cor', 'Utilitários', 'Análise']);
    });

    testWidgets('the picker lists effects under their category', (tester) async {
      final fake = FakeEngine();
      final c = _container(fake);
      addTearDown(c.dispose);
      await _mixerOn2(tester, c);
      await tester.tap(_k('fxSlot0'));
      await tester.pumpAndSettle();
      double y(Finder f) => tester.getTopLeft(f).dy;
      var last = y(_k('fxPick0-0'));
      for (var i = 0; i < kFxCategories.length; i++) {
        final cat = kFxCategories[i];
        expect(find.text(cat.name), findsOneWidget);
        expect(y(_k('fxCat$i-0')), greaterThan(last), reason: cat.name);
        last = y(_k('fxCat$i-0'));
        for (final t in kFxTypes.where((t) => cat.ids.contains(t.id))) {
          expect(y(_k('fxPick${t.id}-0')), greaterThan(last), reason: t.name);
          last = y(_k('fxPick${t.id}-0'));
        }
      }
      expect(last, lessThan(900));
      await tester.tap(find.text('Modulação')); // a heading picks nothing
      await tester.pumpAndSettle();
      expect(fake.fxTypeAt(2, 0), 0);
      await tester.tap(_k('fxPick13-0'));
      await tester.pumpAndSettle();
      expect(fake.fxTypeAt(2, 0), 13);
      expect(fake.fxParams[(2, 0)], fxType(13)!.defaults);
    });
  });

  testWidgets('every control of each window is visible at the default size', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    for (final id in _ids) {
      await _open(tester, c, id);
      final body = tester.getRect(find.byType(EffectWindowBody));
      final spec = fxType(id)!;
      expect(find.text('${spec.name} — Insert 2'), findsOneWidget);
      for (var n = 0; n < spec.params.length; n++) {
        final v = tester.getRect(_k('fxParamValue$n'));
        expect(body.contains(v.topLeft) && body.contains(v.bottomRight), isTrue, reason: '$id/$n $v $body');
      }
      final mix = tester.getRect(_k('fxWinMixValue'));
      expect(body.contains(mix.bottomRight), isTrue, reason: '$id mix $mix $body');
    }
  });

  testWidgets('toggles are switches with one undo step; the rest are purple knobs', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    const toggles = {15: [2], 16: [3, 4, 5, 6]};
    for (final id in _ids) {
      await _open(tester, c, id);
      for (var n = 0; n < fxType(id)!.params.length; n++) {
        final sw = toggles[id]?.contains(n) ?? false;
        expect(_k('fxSwitch$n'), sw ? findsOneWidget : findsNothing, reason: '$id/$n');
        expect(_k('fxParam$n'), sw ? findsNothing : findsOneWidget, reason: '$id/$n');
        if (!sw) expect(tester.widget<Knob>(_k('fxParam$n')).color, KnobColor.purple);
      }
    }
    final depth = c.read(historyProvider.notifier).depth; // Utility is open
    await tester.tap(_k('fxSwitch4'));
    await tester.pumpAndSettle();
    expect(fake.fxParams[(2, 0)]![4], 1);
    expect(tester.widget<Text>(_k('fxParamValue4')).data, 'Ligado');
    expect(c.read(historyProvider.notifier).depth, depth + 1);
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(fake.fxParams[(2, 0)]![4], 0);
  });

  testWidgets('a stepped knob shows the name of the step', (tester) async {
    final fake = FakeEngine();
    final c = _container(fake);
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _open(tester, c, 14);
    expect(tester.widget<Text>(_k('fxParamValue1')).data, 'Fita');
    c.read(mixerProvider.notifier).applyFxParam(2, 0, 1, 1 / 3);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(_k('fxParamValue1')).data, 'Válvula');
  });

  testWidgets('Bitcrusher hints explain muted quiet signals and clipping', (tester) async {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    await _mixerOn2(tester, c);
    await _open(tester, c, 15);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final (key, text) in [
      ('fxParam0', 'silenciam sinais fracos'),
      ('fxSwitch2', 'sinais fracos audíveis'),
      ('fxParam3', 'entrada acima de 0 dB'),
    ]) {
      await mouse.moveTo(tester.getCenter(_k(key)));
      await tester.pumpAndSettle();
      expect(c.read(hintProvider), contains(text), reason: key);
    }
    await mouse.moveTo(tester.getCenter(_k('fxParam1')));
    await tester.pumpAndSettle();
    expect(c.read(hintProvider), isNot(contains('0 dB')));
  });

  test('.musian round trip', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final mx = c.read(mixerProvider.notifier);
    for (final (slot, id) in _ids.indexed) {
      mx.setFx(2, slot, id);
      final n = fxType(id)!.params.length;
      for (var k = 0; k < n; k++) {
        mx.applyFxParam(2, slot, k, (k + 1) / 10);
      }
    }
    final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
    final fake2 = FakeEngine();
    final c2 = _container(fake2);
    addTearDown(c2.dispose);
    c2.read(mixerProvider.notifier)
      ..reset()
      ..loadFrom(ProjectDocument.fromJson(json));
    expect(c2.read(mixerProvider)[2].slots, c.read(mixerProvider)[2].slots);
    for (final (slot, id) in _ids.indexed) {
      expect(fake2.fxTypeAt(2, slot), id);
      expect(fake2.fxParams[(2, slot)], [for (var k = 0; k < fxType(id)!.params.length; k++) (k + 1) / 10]);
    }
  });
}

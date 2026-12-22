// Plan 25: windows of the parametric EQ (7), multiband (8), gate (9) and
// transient shaper (10). Values mirror engine/src/fx.
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/fx/effect_window.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

ProviderContainer _container(FakeEngine fake) =>
    ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);

Finder _k(String s) => find.byKey(Key(s));

/// App with effect [type] in Insert 2, slot 1, and its window open.
Future<(ProviderContainer, FakeEngine)> _open(WidgetTester tester, int type) async {
  final fake = FakeEngine();
  final c = _container(fake);
  addTearDown(c.dispose);
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
  expect(c.read(mixerProvider.notifier).setFx(2, 0, type), isTrue);
  c.read(windowManagerProvider.notifier).openEffect(2, 0, size: fxType(type)!.windowSize);
  await tester.pumpAndSettle();
  return (c, fake);
}

List<double> _params(ProviderContainer c) => c.read(mixerProvider)[2].slots[0].params;
int _depth(ProviderContainer c) => c.read(historyProvider.notifier).depth;
Future<void> _undo(WidgetTester tester, ProviderContainer c) async {
  await c.read(historyProvider.notifier).undo();
  await tester.pumpAndSettle();
}

Future<void> _wheel(WidgetTester tester, Finder f, double dy, {int times = 1}) async {
  final m = TestPointer(9, PointerDeviceKind.mouse);
  m.hover(tester.getCenter(f));
  for (var n = 0; n < times; n++) {
    await tester.sendEventToBinding(m.scroll(Offset(0, dy)));
    await tester.pump();
  }
}

double _log01(double v, double lo, double hi) => math.log(v / lo) / math.log(hi / lo);

/// Analog prototype under the bilinear transform: an independent route to the
/// digital response the engine's filters have.
double _prototypeDb(int type, double hz, double gain, double q, double at, double rate) {
  final w = math.tan(math.pi * at / rate) / math.tan(math.pi * hz / rate);
  final a = math.pow(10, gain / 40).toDouble(), sa = math.sqrt(a), w2 = w * w;
  double mag2(double re, double im) => re * re + im * im;
  final den = mag2(1 - w2, w / q);
  final h2 = switch (type) {
    1 => 1 / den,
    2 => w2 * w2 / den,
    3 => mag2(0, w / q) / den,
    4 => mag2(1 - w2, 0) / den,
    5 => a * a * mag2(a - w2, sa * w / q) / mag2(1 - a * w2, sa * w / q),
    6 => a * a * mag2(1 - a * w2, sa * w / q) / mag2(a - w2, sa * w / q),
    7 => mag2(1 - w2, a * w / q) / mag2(1 - w2, w / (a * q)),
    _ => 1.0,
  };
  return 10 * math.log(h2) / math.ln10;
}

void main() {
  group('catalog mirrors the engine', () {
    String f(int type, int p, double v) => fxType(type)!.params[p].format(v);
    String d(int type, int p) => f(type, p, fxType(type)!.params[p].defaultValue);

    test('names and counts', () {
      expect([for (final t in kFxTypes) t.id], [for (var id = 1; id <= 16; id++) id]);
      expect([for (var t = 7; t <= 10; t++) fxType(t)!.name],
          ['Parametric EQ', 'Multiband', 'Gate', 'Transient']);
      expect([for (var t = 7; t <= 10; t++) fxType(t)!.params.length], [29, 14, 6, 3]);
    });

    test('parametric EQ', () {
      final p = fxType(7)!.params;
      const hz = [60.0, 150.0, 400.0, 1000.0, 2500.0, 6000.0, 12000.0];
      for (var b = 0; b < 7; b++) {
        expect(p[b * 4].defaultValue, closeTo((b == 0 ? 5 : b == 6 ? 6 : 7) / 7, 1e-9));
        expect(p[b * 4 + 1].defaultValue, closeTo(_log01(hz[b], 20, 20000), 1e-9));
        expect(p[b * 4 + 2].defaultValue, 0.5);
        expect(p[b * 4 + 3].defaultValue, closeTo(0.376666, 1e-6));
        expect(p[b * 4].steps, 8);
        expect(p[b * 4 + 1].fullName, 'Freq. – Banda ${b + 1}');
      }
      expect([for (var t = 0; t < 8; t++) f(7, 0, t / 7)], kEqTypes);
      expect(kEqTypes, [
        'Desligado', 'Passa-baixa', 'Passa-alta', 'Passa-banda', //
        'Rejeita-banda', 'Shelf grave', 'Shelf agudo', 'Sino',
      ]);
      expect((f(7, 1, 0), f(7, 1, 1)), ('20 Hz', '20.0 kHz'));
      expect(d(7, 13), '1.00 kHz');
      expect((f(7, 2, 0), d(7, 2), f(7, 2, 1)), ('-18.0 dB', '0.0 dB', '18.0 dB'));
      expect((f(7, 3, 0), d(7, 3), f(7, 3, 1)), ('Q 0.10', 'Q 0.71', 'Q 18.00'));
      expect((f(7, 28, 0), d(7, 28), f(7, 28, 1)), ('-18.0 dB', '0.0 dB', '18.0 dB'));
    });

    test('multiband', () {
      expect([for (var p = 0; p < 14; p++) d(8, p)], [
        '200 Hz', '2.00 kHz', //
        '-18.0 dB', '2.0:1', '0.0 dB',
        '-18.0 dB', '2.0:1', '0.0 dB',
        '-18.0 dB', '2.0:1', '0.0 dB',
        '10 ms', '120 ms', '0.0 dB',
      ]);
      expect([for (var p = 0; p < 14; p++) f(8, p, 0)].join(' '),
          '20 Hz 20 Hz ${'-60.0 dB 1.0:1 -18.0 dB ' * 3}0.1 ms 10 ms -12.0 dB');
      expect([for (var p = 0; p < 14; p++) f(8, p, 1)].join(' '),
          '20.0 kHz 20.0 kHz ${'0.0 dB 20.0:1 18.0 dB ' * 3}100 ms 1000 ms 0.0 dB');
    });

    test('gate and transient', () {
      expect([for (var p = 0; p < 6; p++) d(9, p)],
          ['-40.0 dB', '80.0 dB', '1.0 ms', '60 ms', '100 ms', 'Desligado']);
      expect([for (var p = 0; p < 6; p++) f(9, p, 0)],
          ['-80.0 dB', '0.0 dB', '0.1 ms', '10 ms', '10 ms', 'Desligado']);
      expect([for (var p = 0; p < 6; p++) f(9, p, 1)],
          ['0.0 dB', '80.0 dB', '100 ms', '510 ms', '1000 ms', 'Ligado']);
      expect(fxType(9)!.params[5].toggle, isTrue);
      expect([for (var p = 0; p < 3; p++) d(10, p)], ['0 %', '0 %', '0.0 dB']);
      expect([for (var p = 0; p < 3; p++) f(10, p, 0)], ['-100 %', '-100 %', '-18.0 dB']);
      expect([for (var p = 0; p < 3; p++) f(10, p, 1)], ['100 %', '100 %', '18.0 dB']);
    });
  });

  group('EQ response', () {
    test('every type matches the analog prototype', () {
      for (final rate in [44100.0, 48000.0, 96000.0]) {
        for (var type = 0; type < 8; type++) {
          for (final (hz, gain, q) in [(1000.0, 12.0, 0.7071), (120.0, -18.0, 6.0), (300.0, 18.0, 18.0), (15000.0, 9.0, 1.0)]) {
            final v = fxType(7)!.defaults;
            v[12] = type / 7;
            v[13] = _log01(hz, 20, 20000);
            v[14] = (gain + 18) / 36;
            v[15] = _log01(q, 0.1, 18);
            final r = EqResponse(v, rate);
            for (final at in [30.0, 119.0, 500.0, 990.0, 3000.0, 14000.0, 19000.0]) {
              // The engine caps the Q of shelves at 2.
              final eff = type == 5 || type == 6 ? math.min(q, 2.0) : q;
              final want = _prototypeDb(type, hz, gain, eff, at, rate);
              if (want < -80) continue;
              expect(r.bandDb(3, at), closeTo(want, 0.01), reason: 'type $type f $hz at $at sr $rate');
              expect(r.totalDb(at), closeTo(want, 0.01));
            }
          }
        }
      }
    });

    test('output gain shifts the total; a filter floor stays finite', () {
      final v = fxType(7)!.defaults..[28] = 0.75;
      expect(EqResponse(v, 48000).totalDb(1000), closeTo(9, 1e-9));
      v[12] = 4 / 7; // notch exactly on its centre
      expect(EqResponse(v, 48000).totalDb(1000).isFinite, isTrue);
    });
  });

  group('EQ window', () {
    testWidgets('dragging a point sets freq (x) and gain (y), one undo step', (tester) async {
      final (c, fake) = await _open(tester, 7);
      final graph = tester.getRect(_k('paramEqGraph'));
      final before = _params(c), depth = _depth(c);
      expect(tester.getCenter(_k('eqPoint3')).dx,
          closeTo(graph.left + before[13] * graph.width, 0.6));
      expect(tester.getCenter(_k('eqPoint3')).dy, closeTo(graph.center.dy, 0.6));
      final g = await tester.startGesture(tester.getCenter(_k('eqPoint3')), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(40, 0));
      await tester.pump();
      await g.moveBy(Offset(0, -graph.height / 8)); // 48 dB high: 6 dB up
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(_params(c)[13], closeTo(before[13] + 40 / graph.width, 1e-5));
      expect(-18 + 36 * _params(c)[14], closeTo(6, 1e-3));
      expect(fake.fxParams[(2, 0)], _params(c));
      expect(_depth(c), depth + 1);
      await _undo(tester, c);
      expect(_params(c), before);
      expect(fake.fxParams[(2, 0)], before);
      c.read(historyProvider.notifier).redo();
      await tester.pumpAndSettle();
      expect(-18 + 36 * _params(c)[14], closeTo(6, 1e-3));
    });

    testWidgets('gain clamps at the edges; filters ignore vertical drag', (tester) async {
      final (c, _) = await _open(tester, 7);
      await tester.dragFrom(tester.getCenter(_k('eqPoint2')), const Offset(0, -600), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(_params(c)[10], 1.0);
      final mx = c.read(mixerProvider.notifier);
      mx.applyFxParam(2, 0, 16, 1 / 7); // band 5 low-pass
      await tester.pumpAndSettle();
      final gain = _params(c)[18];
      await tester.dragFrom(tester.getCenter(_k('eqPoint4')), const Offset(30, 50), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(_params(c)[18], gain);
      expect(_params(c)[17], greaterThan(fxType(7)!.params[17].defaultValue));
    });

    testWidgets('wheel changes Q; a run of notches is one undo step', (tester) async {
      final (c, _) = await _open(tester, 7);
      final q = _params(c)[15], depth = _depth(c);
      await _wheel(tester, _k('eqPoint3'), -20, times: 3);
      expect(_params(c)[15], closeTo(q + 0.06, 1e-9));
      expect(_depth(c), depth + 1);
      final rev = c.read(historyProvider).revision;
      await _wheel(tester, _k('eqPoint3'), 20);
      expect(_params(c)[15], closeTo(q + 0.04, 1e-9));
      expect(c.read(historyProvider).revision, greaterThan(rev), reason: 'marks the project dirty again');
      await _undo(tester, c);
      expect(_params(c)[15], q);
      await _wheel(tester, _k('eqPoint3'), -20); // after an undo: a new step
      expect(_depth(c), depth + 1);
      await _undo(tester, c);
      expect(_params(c)[15], q);
    });

    testWidgets('right-click picks the band type; double-click resets the band', (tester) async {
      final (c, _) = await _open(tester, 7);
      final before = _params(c), depth = _depth(c);
      await tester.tap(_k('eqPoint3'), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Passa-alta').last);
      await tester.pumpAndSettle();
      expect(_params(c)[12], closeTo(2 / 7, 1e-9));
      expect(_depth(c), depth + 1);
      c.read(mixerProvider.notifier).applyFxParam(2, 0, 15, 0.9);
      await tester.pumpAndSettle();
      final changed = _params(c);
      await tester.tap(_k('eqPoint3'), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(_k('eqPoint3'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(_params(c), before);
      expect(_depth(c), depth + 2);
      await _undo(tester, c);
      expect(_params(c), changed);
    });

    testWidgets('band row: type button, knobs, output and mix', (tester) async {
      final (c, _) = await _open(tester, 7);
      for (var n = 0; n < 29; n++) {
        if (n == 28 || n % 4 != 0) expect(_k('fxParam$n'), findsOneWidget, reason: '$n');
      }
      expect(_k('fxWinMix'), findsOneWidget);
      await tester.tap(_k('eqTypeButton1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Desligado').last);
      await tester.pumpAndSettle();
      expect(_params(c)[4], 0);
      final depth = _depth(c);
      await tester.dragFrom(tester.getCenter(_k('fxParam28')), const Offset(0, -50), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(_params(c)[28], closeTo(0.75, 1e-6));
      expect(_depth(c), depth + 1);
    });

    testWidgets('knob right-click automates param 27 (> 7)', (tester) async {
      final (c, _) = await _open(tester, 7);
      await tester.tap(_k('fxParam27'), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Criar clipe de automação').last);
      await tester.pumpAndSettle();
      final a = c.read(automationsProvider).single;
      expect(a.target, const AutoTarget(kAutoFxParam, 2, 0, 27));
      expect(a.name, 'Q – Banda 7 (Parametric EQ)');
    });

    testWidgets('fits its default window and survives the smallest one, both themes', (tester) async {
      for (final theme in MusianThemeId.values) {
        final (c, _) = await _open(tester, 7);
        c.read(settingsProvider.notifier).setTheme(theme);
        await tester.pumpAndSettle();
        final win = c.read(windowManagerProvider).firstWhere((w) => w.kind == WindowKind.effect).rect;
        expect(win.size, fxType(7)!.windowSize);
        final body = tester.getRect(_k('paramEqView'));
        for (final k in ['fxParam27', 'fxParamValue27', 'fxWinMix', 'fxWinMixValue', 'eqTypeButton6']) {
          final r = tester.getRect(_k(k));
          expect(body.inflate(0.5).contains(r.topLeft) && body.inflate(0.5).contains(r.bottomRight), isTrue, reason: '$k $r in $body');
        }
        expect(tester.getRect(_k('paramEqGraph')).height, greaterThan(230));
        c.read(windowManagerProvider.notifier).resize(WindowKind.effect, Size.zero, const Size(1440, 800));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  });

  testWidgets('multiband: knobs grouped by band', (tester) async {
    final (c, _) = await _open(tester, 8);
    Finder inGroup(String g, int n) =>
        find.descendant(of: _k('fxGroup$g'), matching: _k('fxParam$n'));
    for (final (g, ps) in [
      ('Divisão', [0, 1]),
      ('Graves', [2, 3, 4]),
      ('Médios', [5, 6, 7]),
      ('Agudos', [8, 9, 10]),
      ('Geral', [11, 12, 13]),
    ]) {
      for (final n in ps) {
        expect(inGroup(g, n), findsOneWidget, reason: '$g $n');
      }
    }
    final body = tester.getRect(find.byType(EffectWindowBody));
    // Two frames per row (heights depend on the test font, which wraps labels).
    final mid = tester.getRect(_k('fxGroupMédios')), high = tester.getRect(_k('fxGroupAgudos'));
    expect(high.top, mid.top);
    expect(high.right, lessThanOrEqualTo(body.right - 12));
    expect(tester.takeException(), isNull);
    final m = TestPointer(9, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(m.hover(tester.getCenter(_k('fxParam13'))));
    await tester.pump();
    expect(c.read(hintProvider), contains('Limitador sempre ativo'));
  });

  testWidgets('gate has a Sidechain switch, transient three knobs', (tester) async {
    final (c, fake) = await _open(tester, 9);
    await tester.tap(_k('fxSwitch5'));
    await tester.pumpAndSettle();
    expect(fake.fxParams[(2, 0)]![5], 1.0);
    expect(c.read(mixerProvider.notifier).setFx(2, 0, 10), isTrue);
    c.read(windowManagerProvider.notifier).openEffect(2, 0);
    await tester.pumpAndSettle();
    expect(_k('fxParam2'), findsOneWidget);
    expect(_k('fxParam3'), findsNothing);
  });

  testWidgets('knob wheel and double-click are undoable', (tester) async {
    final (c, _) = await _open(tester, 10);
    final depth = _depth(c);
    await _wheel(tester, _k('fxParam0'), -20, times: 2);
    expect(_params(c)[0], closeTo(0.54, 1e-9));
    expect(_depth(c), depth + 1);
    await tester.tap(_k('fxParam0'), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(_k('fxParam0'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(_params(c)[0], 0.5);
    expect(_depth(c), depth + 2);
    await _undo(tester, c);
    expect(_params(c)[0], closeTo(0.54, 1e-9));
  });

  group('interrupted drags', () {
    // (effect, dragged control, parameter): an EQ point, knobs of a new and of
    // an old effect, and the Mix knob (parameter -1).
    for (final (type, key, param) in [
      (7, 'eqPoint3', 14),
      (10, 'fxParam0', 0),
      (6, 'fxParam0', 0),
      (3, 'fxWinMix', -1),
    ]) {
      double value(ProviderContainer c) {
        final s = c.read(mixerProvider)[2].slots[0];
        return param < 0 ? s.mix : s.params[param];
      }

      /// Mouse down on the control, dragged down 20 px.
      Future<TestGesture> drag(WidgetTester tester) async {
        final g = await tester.startGesture(tester.getCenter(_k(key)), kind: PointerDeviceKind.mouse);
        await g.moveBy(const Offset(0, 20));
        await tester.pump();
        return g;
      }

      testWidgets('$type $key: window closed mid-drag keeps one step', (tester) async {
        final (c, _) = await _open(tester, type);
        final before = value(c), depth = _depth(c), rev = c.read(historyProvider).revision;
        final g = await drag(tester);
        final reached = value(c);
        expect(reached, lessThan(before));
        c.read(windowManagerProvider.notifier).close(WindowKind.effect);
        await tester.pumpAndSettle();
        expect(_depth(c), depth + 1, reason: 'recorded without waiting for the release');
        expect(c.read(historyProvider).revision, greaterThan(rev), reason: 'dirty');
        await g.moveBy(const Offset(0, 20));
        await g.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(value(c), reached);
        expect(_depth(c), depth + 1);
        await _undo(tester, c);
        expect(value(c), before);
      });

      testWidgets('$type $key: undo mid-drag cancels the drag, redo survives', (tester) async {
        final (c, _) = await _open(tester, type);
        final start = value(c);
        await (await drag(tester)).up(); // an earlier step on the same parameter
        await tester.pumpAndSettle();
        final stepped = value(c);
        final depth = _depth(c);
        for (final moveOn in [false, true]) {
          final g = await drag(tester);
          expect(value(c), isNot(stepped));
          await _undo(tester, c);
          expect(value(c), start);
          if (moveOn) await g.moveBy(const Offset(0, 20));
          await g.up();
          await tester.pumpAndSettle();
          expect(value(c), start);
          expect(_depth(c), depth - 1);
          expect(c.read(historyProvider).canRedo, isTrue);
          c.read(historyProvider.notifier).redo();
          await tester.pumpAndSettle();
          expect(value(c), stepped);
          expect(_depth(c), depth);
        }
      });

      testWidgets('$type $key: undo of another edit also takes the drag back', (tester) async {
        final (c, _) = await _open(tester, type);
        c.read(mixerProvider.notifier).setVolume(5, 0.3);
        final start = value(c);
        final g = await drag(tester);
        await _undo(tester, c);
        await g.up();
        await tester.pumpAndSettle();
        expect(value(c), start);
        expect(c.read(historyProvider).canRedo, isTrue);
      });

      for (final to in [0, 2]) {
        testWidgets('$type $key: slot set to $to mid-drag, undo gives the value before', (tester) async {
          final (c, fake) = await _open(tester, type);
          final before = c.read(mixerProvider)[2].slots[0], depth = _depth(c);
          final g = await drag(tester);
          expect(c.read(mixerProvider.notifier).setFx(2, 0, to), isTrue);
          await tester.pumpAndSettle();
          await g.moveBy(const Offset(0, 20));
          await g.up();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(_depth(c), depth + 1);
          expect(c.read(mixerProvider)[2].slots[0], FxSlot.fresh(to));
          await _undo(tester, c);
          expect(c.read(mixerProvider)[2].slots[0], before);
          expect(fake.fxParams[(2, 0)], before.params);
        });
      }

      testWidgets('$type $key: slot moved mid-drag keeps the drag as a step', (tester) async {
        final (c, _) = await _open(tester, type);
        final before = c.read(mixerProvider)[2].slots[0];
        final g = await drag(tester);
        final reached = c.read(mixerProvider)[2].slots[0];
        c.read(mixerProvider.notifier).moveFx(2, 0, 3);
        await tester.pumpAndSettle();
        await g.moveBy(const Offset(0, 20));
        await g.up();
        await tester.pumpAndSettle();
        expect(c.read(mixerProvider)[2].slots[3], reached);
        await _undo(tester, c);
        await _undo(tester, c);
        expect(c.read(mixerProvider)[2].slots[0], before);
      });
    }
  });

  testWidgets('Mix wheel is undoable; a notch after a reset is its own step', (tester) async {
    final (c, _) = await _open(tester, 10);
    final depth = _depth(c);
    await _wheel(tester, _k('fxWinMix'), 20, times: 2);
    expect(c.read(mixerProvider)[2].slots[0].mix, closeTo(0.96, 1e-9));
    expect(_depth(c), depth + 1);
    await _undo(tester, c);
    expect(c.read(mixerProvider)[2].slots[0].mix, 1);
    await _wheel(tester, _k('fxParam0'), -20);
    await tester.tap(_k('fxParam0'), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(_k('fxParam0'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await _wheel(tester, _k('fxParam0'), -20);
    expect(_depth(c), depth + 3);
    await _undo(tester, c);
    expect(_params(c)[0], 0.5);
  });

  testWidgets('a point at 20 Hz can be grabbed by its outer half', (tester) async {
    final (c, _) = await _open(tester, 7);
    c.read(mixerProvider.notifier).applyFxParam(2, 0, 13, 0);
    await tester.pumpAndSettle();
    final at = tester.getCenter(_k('eqPoint3')) - const Offset(5, 0);
    await tester.dragFrom(at, const Offset(60, 0), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(_params(c)[13], greaterThan(0.05));
  });

  test('window takes the size of the effect it opens; same size keeps the user\'s', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final wm = c.read(windowManagerProvider.notifier);
    Size size() => c.read(windowManagerProvider).last.rect.size;
    wm.openEffect(2, 0);
    expect(size(), const Size(420, 220));
    wm.openEffect(2, 1, size: fxType(7)!.windowSize);
    expect(size(), fxType(7)!.windowSize);
    wm.resize(WindowKind.effect, const Size(900, 600), const Size(1440, 800));
    wm.openEffect(2, 2, size: fxType(7)!.windowSize);
    expect(size(), const Size(900, 600));
    wm.openEffect(2, 0);
    expect(size(), const Size(420, 220));
  });

  test('.musian round trip keeps every parameter of the four effects', () {
    final c = _container(FakeEngine());
    addTearDown(c.dispose);
    final mx = c.read(mixerProvider.notifier);
    for (var t = 7; t <= 10; t++) {
      expect(mx.setFx(3, t - 7, t), isTrue);
      for (var p = 0; p < fxType(t)!.params.length; p++) {
        expect(mx.applyFxParam(3, t - 7, p, (p + 1) / 40), isTrue, reason: '$t/$p');
      }
    }
    final json = jsonDecode(jsonEncode(captureDocument(c).toJson())) as Map;
    final fake = FakeEngine();
    final d = _container(fake);
    addTearDown(d.dispose);
    d.read(mixerProvider.notifier).loadFrom(ProjectDocument.fromJson(json));
    for (var k = 0; k < 4; k++) {
      expect(d.read(mixerProvider)[3].slots[k], c.read(mixerProvider)[3].slots[k]);
      expect(fake.fxParams[(3, k)], c.read(mixerProvider)[3].slots[k].params);
    }
    expect(fake.fxParams[(3, 0)]!.length, 29);
  });
}

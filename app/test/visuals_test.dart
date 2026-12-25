import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/plugin_catalog.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

const _rate = 48000;

/// A stereo sine; [right] scales the right side.
Float32List _sine(int frames, {double hz = 1000, double amp = .5, double right = 1, int from = 0}) {
  final x = Float32List(frames * 2);
  for (var f = 0; f < frames; f++) {
    final v = amp * math.sin(2 * math.pi * hz * (from + f) / _rate);
    x[f * 2] = v;
    x[f * 2 + 1] = v * right;
  }
  return x;
}

class _Probe extends VisualModel {
  _Probe(super.point, {this.fftSize = 0, this.wantsLoudness = false});
  @override
  final int fftSize;
  @override
  final bool wantsLoudness;
  int frames = 0, clears = 0;
  VisualFrame? last;
  bool moving = false;

  @override
  bool onFrame(VisualFrame f, double dt) {
    frames++;
    last = f;
    return moving;
  }

  @override
  void clear() => clears++;
}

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

  group('hub', () {
    late FakeEngine fake;
    late ProviderContainer c;
    late VisualHub hub;
    void setUpHub() {
      fake = FakeEngine();
      c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
      hub = c.read(visualHubProvider);
    }

    /// One screen frame, 16 ms on.
    Future<void> frame(WidgetTester t, [int n = 1]) async {
      for (var k = 0; k < n; k++) {
        await t.pump(const Duration(milliseconds: 16));
      }
    }

    Future<void> done(WidgetTester t) async {
      c.dispose();
      await t.pump(const Duration(seconds: 1));
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    }

    testWidgets('one read per point and frame, shared by its views; nothing without views', (t) async {
      setUpHub();
      await t.pump(const Duration(seconds: 1));
      expect(fake.scopeReads, 0);
      expect(fake.scopeWatchers, isEmpty);
      final a = _Probe(kMasterPoint, fftSize: 4096), b = _Probe(kMasterPoint, wantsLoudness: true);
      hub
        ..add(a)
        ..add(b);
      expect(fake.scopeWatchers, {kMasterPoint: 1});
      fake.feedScope(_sine(800));
      await t.pump(const Duration(milliseconds: 100)); // at rest it looks ten times a second
      expect(a.last!.peak, closeTo(.5, .01));
      expect(SchedulerBinding.instance.hasScheduledFrame, isTrue); // sound: every frame now
      fake.scopeReads = fake.spectrumCalls = 0;
      final n = a.frames;
      for (var k = 0; k < 10; k++) {
        fake.feedScope(_sine(800, from: 800 * (k + 1)));
        await frame(t);
      }
      expect((a.frames - n, fake.scopeReads, fake.spectrumCalls), (10, 10, 10));
      expect(b.frames, a.frames);
      hub.remove(a);
      expect(fake.scopeWatchers, {kMasterPoint: 1});
      hub.remove(b);
      expect(fake.scopeWatchers, isEmpty);
      fake.scopeReads = 0;
      await frame(t, 30);
      expect(fake.scopeReads, 0);
      await done(t);
    });

    testWidgets('the history holds the newest frames in order', (t) async {
      setUpHub();
      final a = _Probe(kMasterPoint);
      hub.add(a);
      fake.feedScope(_sine(5000));
      await t.pump(const Duration(milliseconds: 100));
      await frame(t);
      final h = a.last!.history;
      expect(h.end, 5000);
      final want = _sine(5000);
      for (final f in [4999, 4000, 0]) {
        expect((h.left(f), h.right(f)), (want[f * 2], want[f * 2 + 1]));
      }
      await done(t);
    });

    testWidgets('silence and a stopped device: no more frames once the views settled', (t) async {
      setUpHub();
      final a = _Probe(kMasterPoint, fftSize: 2048)..moving = true;
      hub.add(a);
      fake.feedScope(_sine(800));
      await t.pump(const Duration(milliseconds: 100));
      await frame(t, 5); // nothing new comes: the views fall back on their own
      expect(a.last!.peak, 0);
      expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
      a.moving = false;
      await frame(t, 20);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      fake.spectrumCalls = 0;
      fake.feedScope(Float32List(800 * 200)); // the device runs, playing nothing
      await frame(t, 100);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      expect(fake.spectrumCalls, 0);
      fake.feedScope(_sine(800));
      await t.pump(const Duration(milliseconds: 100));
      expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
      await done(t);
    });

    testWidgets('watches again after a null, and starts over', (t) async {
      setUpHub();
      fake.setFx(2, 3, 17);
      final a = _Probe((2, 3), wantsLoudness: true);
      hub.add(a);
      fake.feedScope(_sine(800));
      await t.pump(const Duration(milliseconds: 100));
      fake.setFx(2, 3, 17); // the project was loaded again
      expect(fake.scopeWatchers, isEmpty);
      await frame(t, 2);
      expect(fake.scopeWatchers, {(2, 3): 1});
      expect(a.clears, greaterThan(0));
      // Removed for good: quiet, looked at now and then.
      fake.setFx(2, 3, 0);
      await frame(t, 40);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      fake.setFx(2, 3, 17); // undone
      await t.pump(const Duration(milliseconds: 100));
      expect(fake.scopeWatchers, {(2, 3): 1});
      await done(t);
    });

    testWidgets('a moved effect keeps one watcher, however often it moved', (t) async {
      setUpHub();
      fake.setFx(2, 3, 17);
      final a = _Probe((2, 3));
      hub.add(a);
      for (final (from, to) in [(3, 5), (5, 0), (0, 3)]) {
        fake.moveFx(2, from, to);
        hub.move(a, (2, to));
        expect(fake.scopeWatchers, {(2, to): 1});
      }
      hub.remove(a);
      expect(fake.scopeWatchers, isEmpty);
      await done(t);
    });

    testWidgets('another project starts the measures over', (t) async {
      setUpHub();
      final a = _Probe(kMasterPoint, wantsLoudness: true);
      hub.add(a);
      fake.feedScope(_sine(800));
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => c.read(projectFileProvider.notifier).newProject());
      final clears = a.clears;
      await t.pump(const Duration(milliseconds: 100));
      expect(a.clears, clears + 1);
      expect(fake.loudnessResets, [kMasterPoint]);
      await done(t);
    });

    testWidgets('loudness is asked for at least twice a second, also at rest', (t) async {
      setUpHub();
      hub.add(_Probe(kMasterPoint, wantsLoudness: true));
      await t.pump(const Duration(milliseconds: 100));
      fake.loudnessCalls = 0;
      for (var k = 0; k < 10; k++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(fake.loudnessCalls, greaterThanOrEqualTo(5));
      for (var k = 0; k < 60; k++) {
        fake.feedScope(_sine(800));
        await frame(t);
      }
      expect(fake.loudnessCalls, inInclusiveRange(10, 40)); // not on every frame
      await done(t);
    });

    testWidgets('a minimised app watches nothing', (t) async {
      setUpHub();
      hub.add(_Probe(kMasterPoint));
      void to(AppLifecycleState s) => t.binding.handleAppLifecycleStateChanged(s);
      to(AppLifecycleState.inactive);
      to(AppLifecycleState.hidden);
      expect(fake.scopeWatchers, isEmpty);
      fake.scopeReads = 0;
      await t.pump(const Duration(seconds: 1));
      expect(fake.scopeReads, 0);
      to(AppLifecycleState.inactive);
      to(AppLifecycleState.resumed);
      expect(fake.scopeWatchers, {kMasterPoint: 1});
      c.dispose(); // the app itself asks for a frame when it comes back
    });

    testWidgets('the load is read twice a second while someone shows it', (t) async {
      setUpHub();
      var n = 0;
      void seen() => n++;
      hub.addSlow(seen);
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 500));
      expect(n, 3); // once at once
      hub.removeSlow(seen);
      await t.pump(const Duration(seconds: 2));
      expect(n, 3);
      await done(t);
    });
  });

  group('a window shows its view', () {
    test('only while it is open, not minimised and not covered', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final wm = c.read(windowManagerProvider.notifier);
      bool shown(WindowKind? k) => c.read(visualShownProvider(k));
      expect((shown(null), shown(WindowKind.effect)), (true, false));
      wm.openEffect(1, 0);
      expect(shown(WindowKind.effect), isTrue);
      wm.minimize(WindowKind.effect);
      expect(shown(WindowKind.effect), isFalse);
      wm.openEffect(1, 0);
      wm.open(WindowKind.channelRack); // partly over it
      expect(shown(WindowKind.effect), isTrue);
      wm.toggleMaximize(WindowKind.channelRack, const Size(1400, 800));
      expect(shown(WindowKind.effect), isFalse);
      wm.minimize(WindowKind.channelRack);
      expect(shown(WindowKind.effect), isTrue);
      c.read(scenesProvider.notifier).open();
      expect((shown(null), shown(WindowKind.effect)), (false, false));
      c.read(scenesProvider.notifier).close();
      wm.close(WindowKind.effect);
      expect((shown(null), shown(WindowKind.effect)), (true, false));
    });
  });
}

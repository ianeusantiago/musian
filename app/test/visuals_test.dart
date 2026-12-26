import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PictureRecorder;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/plugin_catalog.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/visuals.dart';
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
      await frame(t, 40);
      expect(a.last!.alive, 0);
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
      var a = _Probe((2, 3));
      hub
        ..add(a)
        ..hold((2, 3));
      for (final (from, to) in [(3, 5), (5, 0), (0, 3)]) {
        fake.moveFx(2, from, to);
        hub
          ..holdMoved((2, from), (2, to))
          ..remove(a)
          ..add(a = _Probe((2, to)));
        expect(fake.scopeStarts, [(2, 3)]); // the measure moved along
        expect(fake.scopeWatchers, {(2, to): 1});
      }
      expect(fake.loudnessResets, [(2, 3)]); // as the measure began
      hub
        ..remove(a)
        ..hold(null);
      expect(fake.scopeWatchers, isEmpty);
      await done(t);
    });

    testWidgets('held: the loudness goes on unseen, about once a second, and nothing else', (t) async {
      setUpHub();
      fake.setFx(2, 3, 17);
      const p = (2, 3);
      final a = _Probe(p, wantsLoudness: true);
      hub
        ..add(a)
        ..hold(p)
        ..remove(a);
      Future<void> unseen() async {
        fake.feedScope(_sine(800));
        fake.scopeReads = fake.loudnessCalls = 0;
        for (var k = 0; k < 50; k++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(fake.scopeReads, 0);
        expect(fake.loudnessCalls, inInclusiveRange(4, 6));
        expect(fake.scopeWatchers, {p: 1});
      }

      // One look as it goes out of sight: up to a second had passed since the last.
      hub.add(a);
      fake.loudnessCalls = 0;
      hub.remove(a);
      expect(fake.loudnessCalls, 1);
      await unseen();
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      void to(AppLifecycleState s) => t.binding.handleAppLifecycleStateChanged(s);
      to(AppLifecycleState.inactive);
      to(AppLifecycleState.hidden);
      await unseen();
      to(AppLifecycleState.inactive);
      to(AppLifecycleState.resumed);
      hub.add(a);
      // Another view of the point: slower, but not forgotten.
      final b = _Probe(p);
      hub
        ..add(b)
        ..remove(a);
      fake.loudnessCalls = 0;
      for (var k = 0; k < 50; k++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(fake.loudnessCalls, inInclusiveRange(4, 6));
      expect(fake.scopeStarts, [p]); // one tap all the way
      hub
        ..remove(b)
        ..hold(null);
      expect(fake.scopeWatchers, isEmpty);
      fake.loudnessCalls = 0;
      await t.pump(const Duration(seconds: 3));
      expect(fake.loudnessCalls, 0);
      c.dispose();
    });

    testWidgets('a measure says since where it runs; a new one starts there', (t) async {
      setUpHub();
      fake.setFx(2, 3, 17);
      final a = _Probe((2, 3), wantsLoudness: true);
      hub.add(a);
      Future<void> at(int frames, double level) async {
        fake
          ..pos = frames
          ..loudnessValue = (
            live: true, momentary: level, shortTerm: level, integrated: level, truePeak: level, //
            peakL: level, peakR: level, rmsL: level, rmsR: level,
          );
        c.read(projectProvider.notifier).tick();
        await t.pump(const Duration(milliseconds: 100));
      }

      await at(0, kFloorDb);
      await at(48000, -14);
      await at(96000, -14);
      expect(a.last!.since, 0);
      hub.resetLoudness((2, 3));
      await at(100000, kFloorDb);
      await at(144000, -14);
      expect(a.last!.since, 100000);
      fake.setFx(2, 3, 17); // the tap is gone
      await at(200000, kFloorDb);
      await at(200000, kFloorDb);
      await at(240000, -14);
      expect(a.last!.since, 200000);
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

    testWidgets('the cost of each effect is measured only while the app is on screen', (t) async {
      setUpHub();
      hub.addSlow(() {});
      hub.detail = true;
      expect(fake.cpuDetail, isTrue);
      void to(AppLifecycleState s) => t.binding.handleAppLifecycleStateChanged(s);
      to(AppLifecycleState.inactive);
      to(AppLifecycleState.hidden);
      expect(fake.cpuDetail, isFalse);
      to(AppLifecycleState.inactive);
      to(AppLifecycleState.resumed);
      expect(fake.cpuDetail, isTrue);
      c.dispose();
      expect(fake.cpuDetail, isFalse);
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

  group('models', () {
    /// A frame as the hub gives it after [lr] came in.
    VisualFrame feed(VisualFrame f, Float32List lr) {
      f
        ..fresh = lr.length ~/ 2
        ..peak = f.history.add(lr);
      if (!f.silent) f.loudEnd = f.history.end;
      return f;
    }

    Float32List flat(double db) => Float32List(kSpectrumBins)..fillRange(0, kSpectrumBins, db);

    /// Runs [m] without sound until it settles; the seconds it took.
    double settle(VisualModel m, VisualFrame f) {
      f
        ..fresh = 0
        ..peak = 0
        ..alive = 0;
      var n = 0;
      while (m.onFrame(f, .1)) {
        expect(++n, lessThan(200));
      }
      return n * .1;
    }

    test('the trigger starts on the same rising zero, whatever the phase', () {
      for (final cut in [0, 7, 100, 333, 471]) {
        final h = StereoHistory(_rate)..add(_sine(20000 + cut, hz: 100));
        final at = scopeStart(h, 960, trigger: true);
        expect(at + 960, lessThanOrEqualTo(h.end));
        expect(h.left(at - 1), lessThanOrEqualTo(0));
        expect(h.left(at + 2), greaterThan(0));
        expect(at % 480, anyOf(lessThan(2), greaterThan(478)));
        expect(h.end - at, lessThan(960 + 2 * 480)); // the newest one
      }
      // Two rises per cycle: always the one with the high swing.
      for (final cut in [0, 100, 200, 300, 400]) {
        final n = 20000 + cut, x = Float32List(n * 2);
        for (var f = 0; f < n; f++) {
          final t = 2 * math.pi * 100 * f / _rate;
          x[f * 2] = x[f * 2 + 1] = .5 * math.sin(t) + .5 * math.sin(2 * t);
        }
        final h = StereoHistory(_rate)..add(x);
        expect(scopeStart(h, 960, trigger: true) % 480, anyOf(lessThan(2), greaterThan(478)), reason: '$cut');
      }
      final h = StereoHistory(_rate)..add(_sine(20011));
      expect(scopeStart(h, 960, trigger: false), h.end - 960);
      // Opposite phase cancels in the middle, not in the trigger.
      final o = StereoHistory(_rate)..add(_sine(20011, hz: 100, right: -1));
      expect(scopeStart(o, 960, trigger: true) % 480, anyOf(lessThan(2), greaterThan(478)));
    });

    test('spectrum: reads the level, tilts around 1 kHz, holds and lets go of peaks', () {
      final m = SpectrumModel(kMasterPoint);
      final f = feed(VisualFrame(_rate), _sine(800))..spectra[4096] = flat(-40);
      expect(m.onFrame(f, .016), isTrue);
      final k = binOfHz(1000).round(), k4 = binOfHz(4000).round();
      expect(m.level(k), closeTo(-40, .01));
      m.slope = 3;
      m.onFrame(f, .016);
      expect(m.level(k), closeTo(-40, .1));
      expect(m.level(k4), closeTo(-34, .1));
      m
        ..slope = 0
        ..clear();
      f.spectra[4096] = flat(-20);
      m.onFrame(f, .016);
      expect(m.level(k), closeTo(-20, .01)); // up at once
      f.spectra[4096] = null;
      m.onFrame(f, .1);
      expect(m.level(k), inExclusiveRange(-30, -20)); // down smoothly
      expect(m.held(k), closeTo(-20, .01));
      settle(m, f);
      expect(m.level(k), lessThanOrEqualTo(m.floorDb));
      expect(m.held(k), lessThanOrEqualTo(m.floorDb));
    });

    test('spectrum readout: the loudest note', () {
      final m = SpectrumModel(kMasterPoint);
      final db = flat(-90)..[128] = -6;
      m.onFrame(feed(VisualFrame(_rate), _sine(800))..spectra[4096] = db, .016);
      expect(m.top!.hz, closeTo(hzOfBin(128), .01));
      expect(m.top!.db, closeTo(-6, .01));
    });

    test('spectrogram: a column per 1/60 s, blank again after the sound left', () {
      final m = SpectrogramModel(kMasterPoint);
      final f = feed(VisualFrame(_rate), _sine(1600))..spectra[4096] = flat(0);
      expect(m.onFrame(f, .034), isTrue);
      expect(m.columns, 2);
      expect((m.levelAt(0, 10), m.levelAt(1, 10), m.levelAt(2, 10)), (255, 255, 0));
      f.spectra[4096] = null;
      expect(settle(m, f), closeTo(kSpectrogramColumns / 60, .5)); // it scrolls out
      expect([for (var c = m.columns - kSpectrogramColumns; c < m.columns; c++) m.levelAt(c, 10)], everyElement(0));
    });

    test('stereo: correlation of mono, opposite phase, one side and silence', () {
      double corr(Float32List x) {
        final m = StereoModel(kMasterPoint), f = VisualFrame(_rate);
        for (var k = 0; k < 60; k++) {
          m.onFrame(feed(f, x), .05);
        }
        return m.correlation;
      }

      expect(corr(_sine(2400)), closeTo(1, .01));
      expect(corr(_sine(2400, right: -1)), closeTo(-1, .01));
      expect(corr(_sine(2400, right: 0)), closeTo(0, .01));
      expect(corr(Float32List(4800)), 0);
    });

    test('stereo: the picture grows to fill the diamond, slowly, and shrinks fast', () {
      final m = StereoModel(kMasterPoint), f = VisualFrame(_rate);
      void play(double amp, double seconds) {
        for (var k = 0; k < seconds * 60; k++) {
          m.onFrame(feed(f, _sine(800, amp: amp)), 1 / 60);
        }
      }

      play(.1, .5);
      expect(m.zoom, greaterThan(6)); // a view just opened need not wait
      play(.8, .5);
      expect(m.zoom, closeTo(.9 / .8, .02)); // fills it, never outside
      play(.1, .5);
      expect(m.zoom, lessThan(4)); // no jump with every gap in the music
      play(.1, 20);
      expect(m.zoom, closeTo(9, .5));
      play(1, .3);
      expect(m.zoom, lessThan(1.1));
      play(.0005, 60);
      expect(m.zoom, StereoModel.maxZoom); // noise stays small
      settle(m, f);
    });

    test('levels: peak and hold per side, LUFS from the engine', () {
      final m = LevelsModel(kMasterPoint), f = VisualFrame(_rate);
      f.loudness = (
        live: true, momentary: -14.2, shortTerm: -15, integrated: -16.04, truePeak: -.96, //
        peakL: -6, peakR: -12, rmsL: -9, rmsR: -15,
      );
      m.onFrame(feed(f, _sine(800, amp: math.pow(10, -6 / 20).toDouble(), right: .5)), .016);
      expect(m.peak(0), closeTo(-6, .05));
      expect(m.peak(1), closeTo(-12.02, .05));
      expect(m.rms(0), -9);
      expect([for (final v in [-14.2, -16.04, -.04, kFloorDb]) levelText(v)], ['-14.2', '-16.0', '0.0', '-∞']);
      f
        ..peak = 0
        ..fresh = 0
        ..loudness = kNoLoudness;
      m.onFrame(f, .5);
      expect(m.peak(0), closeTo(-16, .5)); // 20 dB per second
      expect(m.held(0), closeTo(-6, .05));
      settle(m, f);
      expect(m.held(0), kFloorDb);
    });

    test('scenes: another project puts them at rest at once', () {
      final m = SceneModel();
      m.onFrame(feed(VisualFrame(_rate), _sine(800, hz: 60))..spectra[2048] = flat(-6), .1);
      expect((m.bass > 0, m.mid > 0, m.high > 0), (true, true, true));
      m.clear();
      expect([m.bass, m.mid, m.high, m.beat, ...m.bands], everyElement(0));
    });

    test('scenes: every band moves its own part, and all come to rest', () {
      final m = SceneModel();
      final low = flat(-120);
      for (var b = 0; b < binOfHz(100); b++) {
        low[b] = -6;
      }
      final f = feed(VisualFrame(_rate), _sine(800, hz: 60))..spectra[2048] = low;
      for (var k = 0; k < 20; k++) {
        m.onFrame(f, .016);
      }
      expect(m.bass, greaterThan(.7));
      expect(m.high, lessThan(.05));
      final t = m.time;
      m.onFrame(f, .016);
      expect(m.time, greaterThan(t));
      f.spectra[2048] = null;
      settle(m, f);
      expect(m.bass, 0);
    });
  });

  testWidgets('Placa: resizing the window makes one new board, not one per step', (t) async {
    final m = SceneModel();
    Future<void> at(double w) => t.pumpWidget(MaterialApp(
        theme: musianTheme(MusianThemeId.labWhite),
        home: Align(child: SizedBox(width: w, height: 300, child: SceneView(scene: 1, model: m)))));
    await at(400);
    final n = debugBoardsMade;
    for (var k = 1; k <= 20; k++) {
      await at(400 + k * 10);
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(debugBoardsMade, n);
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 300));
    expect(debugBoardsMade, n + 1);
  });

  group('text in the glass', () {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await loadTestFonts();
    });

    double contrast(Color a, Color b) {
      final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
      return x > y ? x / y : y / x;
    }

    test('labels are readable on the lightest and the deepest glass', () {
      for (final l in [VisualLook.light, VisualLook.smoke]) {
        for (final glass in [l.top, l.bottom, Color.alphaBlend(l.pool, l.bottom), Color.alphaBlend(l.chip, l.bottom)]) {
          expect(contrast(l.label, glass), greaterThanOrEqualTo(4.5), reason: '${l.dark} $glass');
          expect(contrast(l.line, glass), greaterThanOrEqualTo(4.5), reason: '${l.dark} $glass');
        }
      }
    });

    /// What [p] writes into a pane of [size].
    List<({String text, Rect box})> texts(CustomPainter p, Size size) {
      final out = LiveText.painted = [];
      final r = PictureRecorder();
      p.paint(Canvas(r), size);
      r.endRecording().dispose();
      LiveText.painted = null;
      return out;
    }

    test('nothing overlaps or leaves the pane, whatever its size', () {
      const look = VisualLook.light;
      final f = feedOf(_sine(9600, hz: 100, right: -1));
      f
        ..since = 48000 * 3725
        ..loudness = (
          live: true, momentary: -13.8, shortTerm: -114.6, integrated: -14.9, truePeak: -10.7, //
          peakL: -1.1, peakR: -1.4, rmsL: -15.2, rmsR: -15.6,
        )
        ..spectra[4096] = (Float32List(kSpectrumBins)..fillRange(0, kSpectrumBins, -20));
      final levels = LevelsModel(kMasterPoint), stereo = StereoModel(kMasterPoint);
      final spectrum = SpectrumModel(kMasterPoint), gram = SpectrogramModel(kMasterPoint);
      for (final VisualModel m in [levels, stereo, spectrum, gram]) {
        m.onFrame(f, 1);
      }
      // The panes of windows of 240x140, 420x220, 480x300, 640x400 and full.
      for (final size in const [
        Size(220, 60), Size(220, 300), Size(400, 120), Size(400, 140), Size(460, 190), //
        Size(620, 274), Size(620, 60), Size(1900, 900),
      ]) {
        for (final (name, p) in [
          ('niveis', LevelsPainter(levels, look)),
          ('estereo', StereoPainter(stereo, look)),
          ('espectro', SpectrumPainter(spectrum, look)),
          ('espectrograma', SpectrogramPainter(gram, look)),
        ]) {
          final all = texts(p, size);
          for (final (i, a) in all.indexed) {
            expect((Offset.zero & size).expandToInclude(a.box.deflate(.5)), Offset.zero & size,
                reason: '$name $size "${a.text}" ${a.box}');
            for (final b in all.skip(i + 1)) {
              expect(a.box.deflate(.5).overlaps(b.box.deflate(.5)), isFalse,
                  reason: '$name $size "${a.text}" ${a.box} over "${b.text}" ${b.box}');
            }
          }
          bool has(String s) => all.any((x) => x.text == s);
          if (name == 'niveis') {
            expect(has('-14.9') && has('Integrado') && has('desde 62:05:00'), isTrue, reason: '$size $all');
            final v = all.firstWhere((x) => x.text == '-14.9').box;
            expect(v.height, greaterThan(18)); // to be read
          }
          if (name == 'estereo') expect(has('-1.00'), isTrue, reason: '$size');
        }
      }
      final n = [for (final s in const [Size(220, 60), Size(620, 274)]) texts(LevelsPainter(levels, look), s).length];
      expect(n[0], lessThan(n[1]));
      expect(texts(LevelsPainter(levels, look), const Size(620, 274)).where((x) => x.text == 'LUFS'), hasLength(3));
      f.since = 0;
      levels.onFrame(f, .01);
      expect(texts(LevelsPainter(levels, look), const Size(620, 274)).where((x) => x.text.startsWith('desde')), isEmpty);
    });
  });
}

VisualFrame feedOf(Float32List lr) {
  final f = VisualFrame(_rate);
  f
    ..fresh = lr.length ~/ 2
    ..peak = f.history.add(lr)
    ..alive = 1
    ..loudEnd = f.history.end;
  return f;
}

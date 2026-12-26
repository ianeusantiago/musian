import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../ui/windows/window_manager.dart';
import 'app_settings.dart';
import 'project_file.dart';
import 'project_state.dart';

/// What can be watched: an insert's output (slot -1, insert 0 = Master) or the
/// input of the Visualizador in a slot.
typedef VisualPoint = (int insert, int slot);

const VisualPoint kMasterPoint = (0, -1);

/// Spectra come on this many points, 20 Hz to 20 kHz (log).
const kSpectrumBins = 256;

/// Under this (-100 dBFS) a signal counts as silence.
const kQuiet = 1e-5;

double hzOfBin(double bin) => 20 * math.pow(1000, bin / (kSpectrumBins - 1)).toDouble();
double binOfHz(double hz) => math.log(hz / 20) / math.log(1000) * (kSpectrumBins - 1);
double dbOf(double amp) => amp <= 0 ? kFloorDb : math.max(kFloorDb, 20 * math.log(amp) / math.ln10);

/// The last seconds of a point's signal, by frame number.
class StereoHistory {
  StereoHistory(int sampleRate) : this._(_capacity(sampleRate));
  StereoHistory._(int capacity)
      : mask = capacity - 1,
        data = Float32List(capacity * 2);

  /// At least 2.2 s.
  static int _capacity(int rate) {
    var c = 16384;
    while (c < rate * 2.2) {
      c *= 2;
    }
    return c;
  }

  /// Frame f is at `(f & mask) * 2` (left) and one after (right).
  final Float32List data;
  final int mask;

  /// Frames written so far: the newest is end - 1.
  int end = 0;
  int get capacity => mask + 1;
  double left(int f) => data[(f & mask) * 2];
  double right(int f) => data[(f & mask) * 2 + 1];

  /// Adds interleaved frames; returns their peak.
  double add(Float32List lr) {
    var peak = 0.0, at = (end & mask) * 2;
    final wrap = data.length;
    for (var i = 0; i < lr.length; i++) {
      final v = lr[i];
      data[at] = v;
      if (++at == wrap) at = 0;
      if (v > peak) {
        peak = v;
      } else if (-v > peak) {
        peak = -v;
      }
    }
    end += lr.length ~/ 2;
    return peak;
  }

  /// Blanks all but the newest [n] frames.
  void keepNewest(int n) {
    for (var f = end - capacity; f < end - n; f++) {
      if (f < 0) continue;
      data[(f & mask) * 2] = 0;
      data[(f & mask) * 2 + 1] = 0;
    }
  }

  void clear() {
    data.fillRange(0, data.length, 0);
    end = 0;
  }
}

/// What a point has to show in one frame.
class VisualFrame {
  VisualFrame(this.sampleRate) : history = StereoHistory(sampleRate);
  final int sampleRate;
  final StereoHistory history;

  /// Frames that came since the last one, and their peak (0..).
  int fresh = 0;
  double peak = 0;
  bool get silent => peak < kQuiet;

  /// Frame number after the last loud one.
  int loudEnd = 0;

  /// Frames of silence at the end of the history.
  int get quietFrames => history.end - loudEnd;

  /// 1 while the signal goes on; falls to 0 when no frames come (the device
  /// stopped, an export runs, the effect is bypassed): views then rest instead
  /// of holding what they last showed.
  double alive = 0;

  /// dBFS per bin, by FFT size; null = silence.
  final spectra = <int, Float32List?>{};
  Loudness loudness = kNoLoudness;

  /// Song position (real frames) from which integrated loudness and true peak
  /// count.
  int since = 0;
}

/// One view's state between frames. It notifies its painters itself.
abstract class VisualModel extends ChangeNotifier {
  VisualModel(this.point);
  final VisualPoint point;

  /// FFT size it reads from [VisualFrame.spectrum]; 0 = none.
  int get fftSize => 0;
  bool get wantsLoudness => false;

  /// Takes in a frame [dt] seconds after the last one. False once nothing would
  /// change without new sound.
  bool onFrame(VisualFrame f, double dt);

  /// Another project, engine or effect: what was measured is void.
  void clear();

  /// An option changed: drawn again also while nothing sounds.
  void refresh() => notifyListeners();
}

class _Feed {
  _Feed(this.hub, this.point) : frame = VisualFrame(hub._rate);
  final VisualHub hub;
  final VisualPoint point;
  VisualFrame frame;
  final models = <VisualModel>{};
  bool watched = false;
  int _pos = -1;

  /// Seconds without a new frame, and since loudness was asked for.
  double _stalled = 0, _sinceLoudness = 1;

  EngineApi get _engine => hub._engine;

  /// The hub is the only one who watches, once per point: a tap that is there
  /// already came along with a moved effect. Its measure goes on if [keep].
  void watch({bool keep = false}) {
    if (_engine.scopeRead(point.$1, point.$2, -1, 0) != null) {
      watched = true;
      if (!keep) _engine.loudnessReset(point.$1, point.$2);
    } else {
      watched = _engine.scopeWatch(point.$1, point.$2, true) == 0;
    }
    if (!keep) _startsHere();
  }

  bool get _held => hub._held == point;

  void _startsHere() => frame.since = hub._ref.read(projectProvider).positionRealFrames;

  /// The loudness alone, while nobody looks.
  void measure() {
    if (!watched) {
      watch();
      if (!watched) return hub.hold(null); // the effect is gone
    }
    if (!_readLoudness()) _lost();
  }

  bool _readLoudness() {
    _sinceLoudness = 0;
    final l = _engine.loudness(point.$1, point.$2);
    if (l == null) return false;
    frame.loudness = l;
    return true;
  }

  bool get _nothing => frame.loudness.integrated <= kFloorDb && frame.loudness.truePeak <= kFloorDb;

  void startsHereIfNew() {
    if (!watched || !(_held || models.any((m) => m.wantsLoudness))) return;
    if (_nothing && _readLoudness() && _nothing) _startsHere();
  }

  void unwatch() {
    if (watched) _engine.scopeWatch(point.$1, point.$2, false);
    watched = false;
  }

  void clear() {
    _pos = -1;
    _sinceLoudness = 1;
    frame
      ..history.clear()
      ..loudEnd = 0
      ..alive = 0
      ..spectra.clear()
      ..loudness = kNoLoudness;
    for (final m in models) {
      m.clear();
    }
  }

  /// False when nothing moves any more.
  bool step(double dt) {
    if (!watched) {
      watch();
      if (watched) clear();
    }
    frame
      ..fresh = 0
      ..peak = 0;
    final was = watched;
    if (watched) _read(dt);
    // Lost: watched again at once. Fading out: until it is gone.
    var moving = !frame.silent || was != watched || (frame.alive > 0 && frame.alive < 1);
    for (final m in models.toList()) {
      if (m.onFrame(frame, dt)) moving = true;
    }
    return moving;
  }

  void _read(double dt) {
    const most = 8192;
    for (var k = 0; k < 64; k++) {
      final b = _engine.scopeRead(point.$1, point.$2, _pos, most);
      if (b == null) return _lost();
      _pos = b.pos;
      final n = b.frames.length ~/ 2;
      if (n == 0) break;
      frame.fresh += n;
      frame.peak = math.max(frame.peak, frame.history.add(b.frames));
      if (n < most) break;
    }
    // What was there before a rest is not shown again.
    if (frame.fresh > 0 && frame.alive == 0) frame.history.keepNewest(frame.fresh);
    _stalled = frame.fresh > 0 ? 0 : _stalled + dt;
    if (!frame.silent) frame.loudEnd = frame.history.end;
    final gone = _stalled > .25;
    frame.alive = frame.fresh > 0 ? 1 : (gone ? math.max(0, frame.alive - dt * 5) : frame.alive);
    final sizes = {for (final m in models) if (m.fftSize > 0) m.fftSize};
    frame.spectra.clear();
    for (final size in sizes) {
      if (frame.loudEnd == 0 || frame.quietFrames >= size || gone) continue;
      final s = _engine.scopeSpectrum(point.$1, point.$2, bins: kSpectrumBins, fftSize: size);
      if (s == null) return _lost();
      if (s.live) frame.spectra[size] = s.db;
    }
    _sinceLoudness += dt;
    final wanted = _sinceLoudness >= .09 && models.any((m) => m.wantsLoudness);
    if ((wanted || (_held && _sinceLoudness >= .95)) && !_readLoudness()) return _lost();
  }

  /// The tap is gone (project loaded, effect replaced, new engine): the next
  /// step watches again.
  void _lost() {
    watched = false;
    frame
      ..fresh = 0
      ..peak = 0;
    clear();
    _startsHere();
  }
}

/// Reads the engine once per frame for every view on screen. One ticker for all
/// of them; while nothing sounds and every view has settled it stops, and the
/// signal is only looked at ten times a second. Without views nothing runs.
class VisualHub {
  VisualHub(this._ref) : _engine = _ref.read(engineProvider) {
    _ref.listen(engineProvider, (_, next) {
      _engine = next;
      for (final f in _feeds.values) {
        f.watched = false; // the old engine took its taps along
        if (f.frame.sampleRate != _rate) f.frame = VisualFrame(_rate);
        f.clear();
        f._startsHere();
      }
      _sendDetail();
      _wake();
    });
    // Before the next frame reads: a moved effect has its tap elsewhere already.
    _ref.listen(windowManagerProvider, (_, list) {
      final held = _held;
      if (held == null) return;
      final fx = list.where((w) => w.kind == WindowKind.effect).firstOrNull?.fx;
      if (fx == null) {
        hold(null);
      } else {
        holdMoved(held, fx);
      }
    });
    _ref.listen(projectProvider, _onTransport);
    _ref.onDispose(_dispose);
  }

  /// Playing starts, or the position jumps: what has measured nothing yet
  /// starts to count there. The next look would come too late to tell.
  void _onTransport(ProjectModel? was, ProjectModel now) {
    if (was == null) return;
    final by = now.positionRealFrames - was.positionRealFrames;
    if (was.isPlaying == now.isPlaying && (now.isPlaying ? by >= 0 && by < now.sampleRate ~/ 2 : by == 0)) return;
    for (final f in _feeds.values) {
      f.startsHereIfNew();
    }
  }

  static const restPeriod = Duration(milliseconds: 100);
  static const slowPeriod = Duration(milliseconds: 500);

  /// Faster screens do not get more frames than this apart.
  static const _framePeriod = Duration(milliseconds: 12);

  final Ref _ref;
  EngineApi _engine;
  final _feeds = <VisualPoint, _Feed>{};
  final _slow = <VoidCallback>{};
  late final Ticker _ticker = Ticker(_onTick, debugLabel: 'visuals');
  bool _hasTicker = false;
  Duration _last = Duration.zero;
  Timer? _rest, _slowTimer;
  AppLifecycleListener? _lifecycle;
  bool _hidden = false;
  int? _project;

  /// The point whose loudness goes on unseen.
  VisualPoint? _held;
  VisualPoint? get held => _held;
  Timer? _holdTimer;
  static const holdPeriod = Duration(seconds: 1);

  /// Someone looks at a view.
  bool get _seen => _feeds.values.any((f) => f.models.isNotEmpty);

  /// Keeps measuring the loudness at [p], seen or not, while the effect window
  /// is open there. Unseen it is only that, once a second.
  void hold(VisualPoint? p) {
    if (_held == p) return;
    final old = _feeds[_held];
    _held = p;
    if (old != null) _dropIfIdle(old);
    if (p != null) {
      // Until now nobody asked: what the tap heard before has holes.
      _feeds.containsKey(p) ? resetLoudness(p) : (_feeds[p] = _newFeed(p)).watch();
    }
    _setHold();
  }

  /// What is shown at [from] is shown at [to] now. If the effect moved there, so
  /// did its tap, and the measure goes on; if it is another one, it ends.
  void holdMoved(VisualPoint from, VisualPoint to) {
    if (_held != from || from == to) return;
    final since = _feeds[from]?.frame.since ?? 0;
    if (_feeds.containsKey(to) || _engine.scopeRead(to.$1, to.$2, -1, 0) == null) return hold(null);
    final old = _feeds[from];
    _held = to;
    (_feeds[to] = _newFeed(to))
      ..watch(keep: true)
      ..frame.since = since;
    if (old != null) {
      old.watched = false; // its tap is the other's now
      _dropIfIdle(old);
    }
    _setHold();
  }

  _Feed _newFeed(VisualPoint p) => _Feed(this, p);

  /// Frames per second of the taps: the engine's, whatever the device runs at.
  int get _rate {
    final r = _engine.outputStatus.sampleRate;
    return r > 0 ? r : 48000;
  }

  void _dropIfIdle(_Feed f) {
    if (f.models.isNotEmpty || f._held) return;
    f.unwatch();
    _feeds.remove(f.point);
  }

  void _setHold() {
    final f = _feeds[_held];
    if (f == null || !(_hidden || f.models.isEmpty)) {
      _holdTimer?.cancel();
      _holdTimer = null;
    } else {
      if (_holdTimer != null) return;
      f.measure(); // up to a second has gone by since the last time
      if (_held == null) return;
      _holdTimer = Timer.periodic(holdPeriod, (_) {
        _checkProject();
        _feeds[_held]?.measure();
      });
    }
  }

  void _listen() {
    if (_lifecycle != null) return;
    _lifecycle = AppLifecycleListener(onHide: () => _setHidden(true), onShow: () => _setHidden(false));
    final s = SchedulerBinding.instance.lifecycleState;
    _hidden = s == AppLifecycleState.hidden || s == AppLifecycleState.paused;
  }

  /// [m] is on screen.
  void add(VisualModel m) {
    _listen();
    final f = _feeds[m.point] ??= _newFeed(m.point);
    if (f.models.isEmpty) f.clear(); // what came while nobody looked is not shown
    f.models.add(m);
    if (!_hidden && !f.watched) f.watch();
    _setHold();
    _wake();
  }

  /// [m] is hidden or gone.
  void remove(VisualModel m) {
    final f = _feeds[m.point];
    if (f == null || !f.models.remove(m)) return;
    _dropIfIdle(f);
    _setHold();
    if (!_seen) _sleep();
  }

  /// Starts integrated loudness and true peak over.
  void resetLoudness(VisualPoint p) {
    _engine.loudnessReset(p.$1, p.$2);
    final f = _feeds[p];
    if (f == null) return;
    f
      ..frame.loudness = kNoLoudness
      .._sinceLoudness = 1
      .._startsHere();
    _wake();
  }

  /// Calls [f] now and then twice a second while the app is on screen.
  void addSlow(VoidCallback f) {
    _listen();
    _slow.add(f);
    _setSlow();
    scheduleMicrotask(() {
      if (_slow.contains(f)) f();
    });
  }

  void removeSlow(VoidCallback f) {
    _slow.remove(f);
    _setSlow();
  }

  /// Someone looks at the cost of each channel, insert and effect.
  set detail(bool on) {
    _detail = on;
    _sendDetail();
  }

  bool _detail = false, _detailSent = false;
  void _sendDetail() {
    final on = _detail && !_hidden;
    if (on || _detailSent) _engine.setCpuDetail(on);
    _detailSent = on;
  }

  void _setSlow() {
    if (_slow.isEmpty || _hidden) {
      _slowTimer?.cancel();
      _slowTimer = null;
    } else {
      _slowTimer ??= Timer.periodic(slowPeriod, (_) {
        for (final f in _slow.toList()) {
          f();
        }
      });
    }
  }

  void _setHidden(bool v) {
    if (_hidden == v) return;
    _hidden = v;
    for (final f in _feeds.values) {
      if (!f._held) v ? f.unwatch() : f.watch();
      f.clear();
    }
    v ? _sleep() : _wake();
    _setSlow();
    _setHold();
    _sendDetail();
  }

  void _sleep() {
    _rest?.cancel();
    _rest = null;
    if (_hasTicker && _ticker.isActive) _ticker.stop();
  }

  /// Looks at the signal soon; frames start once there is something to show.
  void _wake() {
    if (_hidden || !_seen || (_hasTicker && _ticker.isActive)) return;
    _rest ??= Timer.periodic(restPeriod, (_) => _step(.1));
  }

  void _onTick(Duration now) {
    final dt = now - _last;
    if (dt < _framePeriod) return;
    _last = now;
    _step(math.min(dt.inMicroseconds / 1e6, .1));
  }

  void _checkProject() {
    final project = _ref.read(projectFileProvider.notifier).identity;
    if (_project != null && _project != project) {
      for (final f in _feeds.values) {
        if (f.watched) _engine.loudnessReset(f.point.$1, f.point.$2);
        f.clear();
        f._startsHere();
      }
    }
    _project = project;
  }

  void _step(double dt) {
    _checkProject();
    var moving = false;
    for (final f in _feeds.values.toList()) {
      if (f.models.isNotEmpty && f.step(dt)) moving = true;
    }
    if (!_seen) return;
    final active = _hasTicker && _ticker.isActive;
    if (moving && !active) {
      _rest?.cancel();
      _rest = null;
      _last = Duration.zero;
      _hasTicker = true;
      _ticker.start();
    } else if (!moving && active) {
      _ticker.stop();
      _wake();
    }
  }

  void _dispose() {
    for (final f in _feeds.values) {
      f.unwatch();
    }
    _feeds.clear();
    _held = null;
    _holdTimer?.cancel();
    _slow.clear();
    _slowTimer?.cancel();
    if (_detailSent) _engine.setCpuDetail(false);
    _sleep();
    if (_hasTicker) _ticker.dispose();
    _lifecycle?.dispose();
  }
}

final visualHubProvider = Provider<VisualHub>(VisualHub.new);

/// The full-window Cenas: the scene on screen, or null.
class Scenes extends Notifier<int?> {
  @override
  int? build() => null;

  /// The one shown last, unless [scene] says.
  void open([int? scene]) => show(scene ?? ref.read(appSettingsProvider).get(kVisualSettings, 'scene', 0));

  void show(int scene) {
    state = scene.clamp(0, kSceneNames.length - 1);
    ref.read(appSettingsProvider.notifier).set(kVisualSettings, 'scene', state);
  }

  void step(int by) {
    if (state case final s?) show((s + by) % kSceneNames.length);
  }

  void close() => state = null;
}

const kVisualSettings = 'visuals';
const kSceneNames = ['Líquido', 'Placa', 'Anéis'];
final scenesProvider = NotifierProvider<Scenes, int?>(Scenes.new);

/// Whether a view in that window (null: in the shell itself) can be seen: the
/// window is open, not minimised and no other covers it, nor do the scenes.
final visualShownProvider = Provider.family<bool, WindowKind?>((ref, kind) {
  if (ref.watch(scenesProvider.select((s) => s != null))) return false;
  if (kind == null) return true;
  final list = ref.watch(windowManagerProvider);
  final i = list.indexWhere((w) => w.kind == kind);
  if (i < 0 || list[i].minimized) return false;
  final r = list[i].rect;
  bool covers(WindowState w) =>
      !w.minimized &&
      w.kind != WindowKind.export && // drawn small, by the shell
      w.rect.left <= r.left && w.rect.top <= r.top && w.rect.right >= r.right && w.rect.bottom >= r.bottom;
  return !list.skip(i + 1).any(covers);
});

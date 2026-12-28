import 'dart:async';
import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';

import 'package:musian/engine/engine_api.dart';
import 'package:musian/state/channel_misc.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/sampler_settings.dart';
import 'package:musian/state/step_props.dart';

class FakeEngine implements EngineApi {
  int _nextTrack = 1;
  int _nextClip = 1;
  bool playing = false;

  /// Loads begun while it is set wait for it (a slow or hung decode).
  Completer<void>? loadGate;
  double bpm = 120;
  int pos = 0;
  /// Paths that make loadClip fail with this code.
  final Map<String, int> failures = {};

  /// File-name suffixes that make loadClip/addChannel fail (decode error).
  final Set<String> failNames = {};
  int? _failCode(String path) =>
      failures[path] ?? (failNames.any(path.endsWith) ? -2 : null);
  final Map<int, ClipInfo> clips = {};

  /// Length of clips made by loadClip.
  int clipLength = 96000;

  /// Ordered log of transport/engine calls, for assertions.
  final List<String> calls = [];
  bool metronome = false;
  double masterVolume = 0.8;
  ({int start, int end, bool enabled})? loop;
  final Map<int, ({int offset, int length})> regions = {};
  final Map<int, double> gains = {};
  final Map<int, bool> mutes = {};

  @override
  Future<void> init({int sampleRate = 48000, OutputChoice output = const OutputChoice()}) async {
    engineRate = sampleRate;
    this.output = output;
  }

  @override
  int addTrack() => _nextTrack++;

  /// When > 0, counts down per loadClip/addChannel; the call reaching 0 throws.
  int loadClipThrowAt = 0, addChannelThrowAt = 0;

  @override
  Future<ClipInfo> loadClip(int trackId, String path, int startFrame) async {
    if (loadGate case final g?) await g.future;
    if (loadClipThrowAt > 0 && --loadClipThrowAt == 0) throw StateError('clip boom');
    final code = _failCode(path);
    if (code != null) throw MusianLoadException(code, path);
    final c = ClipInfo(
        id: _nextClip++,
        trackId: trackId,
        startFrame: startFrame,
        lengthFrames: fileLengths[path] ?? clipLength);
    loadedPaths[c.id] = path;
    afterLoad?.call(path);
    clips[c.id] = c;
    _log(c.id);
    return c;
  }

  @override
  void moveClip(int clipId, int trackId, int startFrame) {
    calls.add('move:$clipId:$trackId:$startFrame');
    final c = clips[clipId];
    if (c == null) return;
    final len = _lenOf(clipId);
    clips[clipId] = c.copyWith(trackId: trackId, startFrame: startFrame);
    _anchorAt(clipId, frameToTick(startFrame), len);
  }

  @override
  bool removeClip(int clipId) {
    calls.add('remove:$clipId');
    placed.remove(clipId);
    patternClipOf.remove(clipId);
    autoClipOf.remove(clipId);
    return clips.remove(clipId) != null;
  }

  // ---- patterns ----
  int _nextPattern = 2;
  int currentPattern = 1;

  /// Engine pattern id -> length in steps.
  final Map<int, int> patterns = {1: 16};

  /// (pattern, channel) -> steps that are on.
  final Map<(int, int), Set<int>> stepsIn = {};

  /// (pattern, channel) -> last notes.
  final Map<(int, int), List<EngineNote>> notesIn = {};

  /// Pattern clip id -> engine pattern id.
  final Map<int, int> patternClipOf = {};

  @override
  int patternCreate() {
    if (patterns.length >= 999) return -1;
    final id = _nextPattern++;
    patterns[id] = 16;
    calls.add('patCreate:$id');
    return id;
  }

  @override
  bool patternDelete(int patternId) {
    if (!patterns.containsKey(patternId) || patterns.length == 1) return false;
    patterns.remove(patternId);
    stepsIn.removeWhere((k, _) => k.$1 == patternId);
    notesIn.removeWhere((k, _) => k.$1 == patternId);
    for (final c in [for (final e in patternClipOf.entries) if (e.value == patternId) e.key]) {
      patternClipOf.remove(c);
      clips.remove(c);
    }
    if (currentPattern == patternId) currentPattern = patterns.keys.reduce((a, b) => a < b ? a : b);
    calls.add('patDelete:$patternId');
    return true;
  }

  @override
  bool patternSelect(int patternId) {
    if (!patterns.containsKey(patternId)) return false;
    currentPattern = patternId;
    calls.add('patSelect:$patternId');
    return true;
  }

  @override
  bool patternSetLength(int patternId, int steps) {
    if (!patterns.containsKey(patternId) || steps < 1 || steps > 512) return false;
    patterns[patternId] = steps;
    return true;
  }

  @override
  bool setStepIn(int patternId, int channelId, int step, bool on) {
    calls.add('stepIn:$patternId:$channelId:$step:$on');
    if (!patterns.containsKey(patternId) || !channels.contains(channelId)) return false;
    final s = stepsIn.putIfAbsent((patternId, channelId), () => {});
    on ? s.add(step) : s.remove(step);
    return true;
  }

  @override
  bool setChannelNotesIn(int patternId, int channelId, List<EngineNote> n) {
    calls.add('notesIn:$patternId:$channelId:${n.length}');
    if (!patterns.containsKey(patternId) || !channels.contains(channelId)) return false;
    notesIn[(patternId, channelId)] = List.of(n);
    return true;
  }

  // ---- automation ----
  int _nextAuto = 1;

  /// Engine automation id -> target (kind, a, b, c).
  final Map<int, (int, int, int, int)> automations = {};

  /// Engine automation id -> last points sent.
  final Map<int, List<EngineAutoPoint>> autoPoints = {};

  /// Automation clip id -> engine automation id.
  final Map<int, int> autoClipOf = {};

  /// Target -> value returned by [automationValue] (tests set it).
  final Map<(int, int, int, int), double> autoValues = {};

  @override
  int automationCreate(int kind, int a, int b, int c) {
    if (kind < 0 || (kind > 15 && kind != 20)) return -1;
    if (kind == 20 && !(b >= 0 && b < (instrumentParams[a]?.length ?? 0))) return -1;
    if (kind == 14 && (a != 0 || b != 0 || c != 0)) return -1;
    if (kind == 15 && (a < 1 || a >= kInsertCount || b < 1 || b >= kInsertCount || a == b || c != 0)) return -1;
    if ((kind <= 2 || kind == 10 || kind == 11) && !channels.contains(a)) return -1;
    // Mod X / Mod Y (and their levels): sampler channels only (like the engine).
    if ((kind == 8 || kind == 9) && !samplerParams.containsKey(a) && instrumentTypes[a] != 3) return -1;
    if ((kind == 12 || kind == 13) && !samplerParams.containsKey(a) && !instrumentTypes.containsKey(a)) return -1;
    final id = _nextAuto++;
    automations[id] = (kind, a, b, c);
    calls.add('autoCreate:$id:$kind:$a:$b:$c');
    return id;
  }

  @override
  bool automationSetPoints(int id, List<EngineAutoPoint> points) {
    if (!automations.containsKey(id)) return false;
    autoPoints[id] = List.of(points);
    calls.add('autoPoints:$id:${points.length}');
    return true;
  }

  @override
  bool automationDelete(int id) {
    if (automations.remove(id) == null) return false;
    autoPoints.remove(id);
    for (final c in [for (final e in autoClipOf.entries) if (e.value == id) e.key]) {
      autoClipOf.remove(c);
      clips.remove(c);
    }
    calls.add('autoDelete:$id');
    return true;
  }

  @override
  int addAutomationClip(int trackId, int automationId, int startFrame, int lengthFrames, int offsetFrames) {
    if (!automations.containsKey(automationId) || startFrame < 0 || lengthFrames < 1 || offsetFrames < 0) {
      return -1;
    }
    final c = ClipInfo(id: _nextClip++, trackId: trackId, startFrame: startFrame, lengthFrames: lengthFrames);
    clips[c.id] = c;
    autoClipOf[c.id] = automationId;
    regions[c.id] = (offset: offsetFrames, length: lengthFrames);
    _log(c.id);
    calls.add('autoClip:$trackId:$automationId:$startFrame:$lengthFrames:$offsetFrames');
    return c.id;
  }

  @override
  double automationValue(int kind, int a, int b, int c) => autoValues[(kind, a, b, c)] ?? -1;

  @override
  int addPatternClip(int trackId, int patternId, int startFrame, int lengthFrames, int offsetFrames) {
    if (!patterns.containsKey(patternId) || startFrame < 0 || lengthFrames < 1 || offsetFrames < 0) {
      return -1;
    }
    final c = ClipInfo(id: _nextClip++, trackId: trackId, startFrame: startFrame, lengthFrames: lengthFrames);
    clips[c.id] = c;
    patternClipOf[c.id] = patternId;
    regions[c.id] = (offset: offsetFrames, length: lengthFrames);
    _log(c.id);
    calls.add('patClip:$trackId:$patternId:$startFrame:$lengthFrames:$offsetFrames');
    return c.id;
  }

  @override
  Float32List peaks(int clipId, int bins) {
    final out = Float32List(bins * 2);
    for (var i = 0; i < bins; i++) {
      out[i * 2] = -0.5;
      out[i * 2 + 1] = 0.5;
    }
    return out;
  }

  @override
  bool play() {
    if (writerBusy && record.on) return false;
    playing = true;
    calls.add('play');
    return true;
  }

  /// The last take is still being written: with Record on Play is refused.
  bool writerBusy = false;

  @override
  void stop() {
    playing = false;
    pos = 0; // engine Transport::stop resets the position
    calls.add('stop');
  }

  @override
  void pause() {
    playing = false;
    calls.add('pause');
  }

  @override
  bool setBpm(double v) {
    if (tempoMap.isEmpty) placed.clear(); // frames stay, ticks change
    if (v.isNaN || v < 10 || v > 522) return false;
    bpm = v;
    stretchGen++;
    return true;
  }

  @override
  bool setLoop(int start, int end, bool enabled) {
    if (start < 0 || end <= start) return false;
    loop = (start: start, end: end, enabled: enabled);
    return true;
  }

  // ---- tempo map (same math as engine/src/core/tempo_map.cpp, sr 48000) ----
  List<TempoPoint> tempoMap = const [];
  List<TimeSig> timeSigs = const [];
  ({int start, int end})? loopRegion;
  int tempoPublishes = 0;
  final Map<int, ({int track, double start, double length})> placed = {};
  static const _sr = 48000.0;

  @override
  bool setTempoMap(List<TempoPoint> points) {
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      if (!(p.bpm >= 10 && p.bpm <= 522) || p.tick < 0 || (p.curve != 0 && p.curve != 1)) return false;
      if (i > 0 && p.tick < points[i - 1].tick) return false;
    }
    for (final id in clips.keys) {
      placed[id] ??= (
        track: clips[id]!.trackId,
        start: frameToTick(clips[id]!.startFrame),
        length: frameToTick(clips[id]!.startFrame + _lenOf(id)) - frameToTick(clips[id]!.startFrame),
      );
    }
    tempoMap = List.unmodifiable(points);
    tempoPublishes++;
    clips.keys.toList().forEach(_reframe);
    return true;
  }

  @override
  bool setTimeSignatures(List<TimeSig> sigs) {
    for (var i = 0; i < sigs.length; i++) {
      final g = sigs[i];
      if (g.num < 1 || g.num > 32 || !const [1, 2, 4, 8, 16, 32].contains(g.den)) return false;
      if (i > 0 && g.tick < sigs[i - 1].tick) return false;
    }
    timeSigs = List.unmodifiable(sigs);
    return true;
  }

  @override
  bool setLoopRegion(int startTick, int endTick) {
    if (startTick == 0 && endTick == 0) {
      loopRegion = null;
      return true;
    }
    if (startTick < 0 || endTick <= startTick) return false;
    loopRegion = (start: startTick, end: endTick);
    return true;
  }

  /// Start frame of a clip after each engine publish that touched it.
  final Map<int, List<int>> published = {};
  void _log(int id) => published.putIfAbsent(id, () => []).add(clips[id]!.startFrame);

  bool _ticked(int id) => patternClipOf.containsKey(id) || autoClipOf.containsKey(id);

  int _lenOf(int id) =>
      _ticked(id) ? regions[id]!.length : clipRegion(id)?.length ?? clips[id]?.lengthFrames ?? 0;

  /// Tick anchors, as the engine keeps them ([len] in real frames).
  void _anchorAt(int id, double tick, int len) {
    final c = clips[id]!;
    placed[id] = (track: c.trackId, start: tick, length: frameToTick(c.startFrame + len) - tick);
    _log(id);
  }

  void _reframe(int id) {
    final a = placed[id];
    if (a == null) return;
    clips[id] = clips[id]!.copyWith(trackId: a.track, startFrame: tickToFrame(a.start));
    if (_ticked(id)) {
      regions[id] = (
        offset: regions[id]!.offset,
        length: math.max(1, tickToFrame(a.start + a.length) - tickToFrame(a.start)),
      );
    }
  }

  // A stretch swapped in here does NOT bump [stretchGeneration] (cache hit).
  @override
  bool placeClipTicks(int clipId, int trackId, double startTick, double lengthTicks) {
    final c = clips[clipId];
    if (c == null || startTick < 0) return false;
    final len = lengthTicks > 0
        ? lengthTicks
        : placed[clipId]?.length ?? frameToTick(c.startFrame + _lenOf(clipId)) - frameToTick(c.startFrame);
    placed[clipId] = (track: trackId, start: startTick, length: len);
    _reframe(clipId);
    _log(clipId);
    return true;
  }

  double _k(double bpm) => 60 * _sr / (bpm * 96); // frames per tick

  /// Frames from tick [t0] to [t] inside segment i.
  double _seg(int i, double t) {
    final a = tempoMap[i];
    if (i + 1 >= tempoMap.length || a.curve == 1 || tempoMap[i + 1].bpm == a.bpm) {
      return (t - a.tick) * _k(a.bpm);
    }
    final b = tempoMap[i + 1];
    final k = (b.bpm - a.bpm) / (b.tick - a.tick);
    final bt = a.bpm + k * (t - a.tick);
    return 60 * _sr / 96 / k * math.log(bt / a.bpm);
  }

  double _tickToFrameD(double tick) {
    if (tempoMap.isEmpty) return tick * _k(bpm);
    if (tick <= tempoMap.first.tick) return tick * _k(tempoMap.first.bpm);
    var f = tempoMap.first.tick * _k(tempoMap.first.bpm);
    for (var i = 0; i < tempoMap.length; i++) {
      final end = i + 1 < tempoMap.length ? tempoMap[i + 1].tick : double.infinity;
      if (tick <= end) return f + _seg(i, tick);
      f += _seg(i, end);
    }
    return f;
  }

  @override
  int tickToFrame(double tick) => _tickToFrameD(tick).round();

  @override
  double frameToTick(int frame) {
    // Bisection (test helper only).
    var lo = 0.0, hi = 1e9;
    for (var i = 0; i < 200; i++) {
      final m = (lo + hi) / 2;
      if (_tickToFrameD(m) < frame) {
        lo = m;
      } else {
        hi = m;
      }
    }
    return (lo + hi) / 2;
  }

  @override
  bool seek(int frame) {
    if (frame < 0) return false;
    pos = frame;
    calls.add('seek:$frame');
    return true;
  }

  @override
  void setMetronome(bool enabled) => metronome = enabled;

  @override
  void setMasterVolume(double v) => masterVolume = v;

  @override
  bool setClipRegion(int clipId, int offset, int length) {
    final before = _lenOf(clipId);
    final ok = _setRegion(clipId, offset, length);
    if (ok) {
      final a = placed[clipId];
      final tick = a?.start ?? frameToTick(clips[clipId]!.startFrame);
      if (a == null || before != length) {
        _anchorAt(clipId, tick, length);
      } else {
        _log(clipId);
      }
    }
    return ok;
  }

  bool _setRegion(int clipId, int offset, int length) {
    final c = clips[clipId];
    if (patternClipOf.containsKey(clipId) || autoClipOf.containsKey(clipId)) {
      if (offset < 0 || length < 1) return false;
      regions[clipId] = (offset: offset, length: length);
      return true;
    }
    if (c == null) return false;
    final buf = _bufferFrames(clipId), f = c.lengthFrames == 0 ? 1.0 : buf / c.lengthFrames;
    if (offset < 0 || length < 1 || offset + length > buf) return false;
    regions[clipId] = (offset: (offset / f).round(), length: (length / f).round());
    return true;
  }

  @override
  bool setClipGain(int clipId, double gain) {
    if (!clips.containsKey(clipId) || gain.isNaN || gain < 0 || gain > 4) return false;
    gains[clipId] = gain;
    return true;
  }

  @override
  bool setClipMute(int clipId, bool muted) {
    if (!clips.containsKey(clipId)) return false;
    mutes[clipId] = muted;
    return true;
  }

  @override
  int duplicateClip(int clipId, int trackId, int startFrame) {
    final src = clips[clipId];
    if (src == null || startFrame < 0) return -1;
    final c = ClipInfo(
        id: _nextClip++, trackId: trackId, startFrame: startFrame, lengthFrames: src.lengthFrames);
    clips[c.id] = c;
    final o = originalBpm[(clipId, false)];
    if (o != null) originalBpm[(c.id, false)] = o;
    if (regions[clipId] case final r?) regions[c.id] = r;
    if (patternClipOf[clipId] case final p?) patternClipOf[c.id] = p;
    if (autoClipOf[clipId] case final a?) autoClipOf[c.id] = a;
    _heldFactor?[c.id] = _factor(clipId);
    _log(c.id);
    return c.id;
  }

  @override
  int get position => pos;

  @override
  (double, double) masterPeak() => peak;
  (double, double) peak = (0, 0);

  @override
  void setTrackVolume(int trackId, double v) => trackVolume[trackId] = v;
  final Map<int, double> trackVolume = {};

  @override
  void setTrackMute(int trackId, bool m) => calls.add('mute:$trackId:$m');

  @override
  void setTrackSolo(int trackId, bool s) => calls.add('solo:$trackId:$s');

  int _nextChannel = 1;
  final Set<int> channels = {};
  double swing = 0;
  bool songMode = false;

  /// Thrown (not a load error) by addChannel when set.
  Object? addChannelThrows;

  @override
  Future<int> addChannel(String path) async {
    if (loadGate case final g?) await g.future;
    if (addChannelThrows case final e?) throw e;
    if (addChannelThrowAt > 0 && --addChannelThrowAt == 0) throw StateError('channel boom');
    final code = _failCode(path);
    if (code != null) throw MusianLoadException(code, path);
    calls.add('addChannel:$path');
    final id = _nextChannel++;
    channels.add(id);
    samplerParams[id] = List.of(kSamplerDefaults);
    return id;
  }

  /// Synth channel id -> params as last sent (-1 = never sent).
  final Map<int, List<double>> synthParams = {};

  @override
  int addSynthChannel() {
    final id = _nextChannel++;
    channels.add(id);
    synthParams[id] = List.filled(43, -1);
    calls.add('addSynth:$id');
    return id;
  }

  /// Sampler channel id -> settings (engine defaults at add).
  final Map<int, List<double>> samplerParams = {};

  /// 'id:param:value' for every accepted [setSamplerParam].
  final List<String> samplerCalls = [];

  @override
  bool setSamplerParam(int channelId, int param, double value) {
    final ps = samplerParams[channelId] ?? instrumentSampler[channelId];
    if (ps == null || param < 0 || param >= ps.length) return false;
    final spec = kSamplerParams[param];
    if (!(value >= spec.min && value <= spec.max)) return false;
    if (spec.whole && value != value.roundToDouble()) return false;
    ps[param] = value;
    samplerCalls.add('$channelId:$param:$value');
    return true;
  }

  @override
  double samplerParam(int channelId, int param) {
    final ps = samplerParams[channelId] ?? instrumentSampler[channelId];
    return ps == null || param < 0 || param >= ps.length ? double.nan : ps[param];
  }

  /// (channel, target, param) -> value of every accepted [setInsParam].
  final Map<(int, int, int), double> insParams = {};

  /// 'id:target:param:value' for every accepted [setInsParam].
  final List<String> insCalls = [];

  @override
  bool setInsParam(int channelId, int target, int param, double value) {
    if (samplerParams[channelId] == null && instrumentSampler[channelId] == null) return false;
    final n = switch ((target, param)) {
      (5, final p) when p >= 0 && p <= 2 => insFilter(p),
      (final t, final p) when t >= 0 && t <= 4 && p >= 20 && p <= 26 => insLfo(t, p),
      (final t, final p) when t >= 1 && t <= 4 && p >= 0 && p <= 11 => insEnv(t, p),
      _ => -1,
    };
    if (n < 0) return false;
    final spec = kAllSamplerParams[n];
    if (!(value >= spec.min && value <= spec.max)) return false;
    if (spec.whole && value != value.roundToDouble()) return false;
    insParams[(channelId, target, param)] = value;
    insCalls.add('$channelId:$target:$param:$value');
    return true;
  }

  @override
  double insParam(int channelId, int target, int param) =>
      insParams[(channelId, target, param)] ?? double.nan;

  /// Channel id -> Misc params (both kinds; created on first use).
  final Map<int, List<double>> miscParams = {};

  /// 'id:param:value' for every accepted [setMiscParam].
  final List<String> miscCalls = [];

  @override
  bool setMiscParam(int channelId, int param, double value) {
    if (!channels.contains(channelId) || param < 0 || param >= kMiscParams.length) return false;
    if (kMiscSamplerOnly.contains(param) &&
        !samplerParams.containsKey(channelId) &&
        !instrumentTypes.containsKey(channelId)) {
      return false;
    }
    final spec = kMiscParams[param];
    if (!(value >= spec.min && value <= spec.max)) return false;
    if (spec.whole && value != value.roundToDouble()) return false;
    (miscParams[channelId] ??= List.of(kMiscDefaults))[param] = value;
    miscCalls.add('$channelId:$param:$value');
    return true;
  }

  @override
  double miscParam(int channelId, int param) =>
      channels.contains(channelId) && param >= 0 && param < kMiscParams.length
          ? (miscParams[channelId] ?? kMiscDefaults)[param]
          : double.nan;

  /// Channel id -> value [noteFxDropped] returns (default 0).
  final Map<int, int> noteFxDroppedOf = {};

  @override
  int noteFxDropped(int channelId) => channels.contains(channelId) ? noteFxDroppedOf[channelId] ?? 0 : -1;

  /// Synth param indices the engine refuses (simulates a rejected call).
  final Set<int> refuseSynthParams = {};

  @override
  bool setSynthParam(int channelId, int param, double value01) {
    if (refuseSynthParams.contains(param)) return false;
    final ps = synthParams[channelId];
    if (ps == null || param < 0 || param >= ps.length) return false;
    if (!(value01 >= 0 && value01 <= 1)) return false;
    ps[param] = value01;
    return true;
  }

  /// (pattern, channel, step) -> properties last sent through the _ex API.
  final Map<(int, int, int), StepProps> stepProps = {};

  @override
  bool setStepEx(int channelId, int step, bool on, StepProps props) {
    final ok = setStep(channelId, step, on);
    if (ok) stepProps[(currentPattern, channelId, step)] = props;
    return ok;
  }

  @override
  bool setStepExIn(int patternId, int channelId, int step, bool on, StepProps props) {
    final ok = setStepIn(patternId, channelId, step, on);
    if (ok) stepProps[(patternId, channelId, step)] = props;
    return ok;
  }

  /// Layer id -> children.
  final Map<int, List<int>> layers = {};

  @override
  int addLayerChannel() {
    final id = _nextChannel++;
    channels.add(id);
    layers[id] = [];
    calls.add('addLayer:$id');
    return id;
  }

  bool _layerReaches(int from, int target) {
    if (from == target) return true;
    for (final c in layers[from] ?? const <int>[]) {
      if (_layerReaches(c, target)) return true;
    }
    return false;
  }

  @override
  bool setLayerChildren(int layerId, List<int> children) {
    calls.add('layerChildren:$layerId:${children.join(',')}');
    if (!layers.containsKey(layerId) || children.length > 64) return false;
    if (children.any((c) => !channels.contains(c) || _layerReaches(c, layerId))) return false;
    layers[layerId] = [...{...children}];
    return true;
  }

  /// Channels a trigger on [id] reaches (a layer forwards to its children).
  List<int> triggers(int id) =>
      layers.containsKey(id) ? [for (final c in layers[id]!) ...triggers(c)] : [id];

  @override
  bool removeChannel(int channelId) {
    calls.add('removeChannel:$channelId');
    layers.remove(channelId);
    for (final l in layers.values) {
      l.remove(channelId);
    }
    stepProps.removeWhere((k, _) => k.$2 == channelId);
    stepsIn.removeWhere((k, _) => k.$2 == channelId);
    notesIn.removeWhere((k, _) => k.$2 == channelId);
    return channels.remove(channelId);
  }

  @override
  void setChannelVolume(int channelId, double v) => calls.add('chVol:$channelId:$v');

  @override
  void setChannelPan(int channelId, double p) => calls.add('chPan:$channelId:$p');

  @override
  void setChannelMute(int channelId, bool m) => calls.add('chMute:$channelId:$m');

  @override
  void setChannelSolo(int channelId, bool s) => calls.add('chSolo:$channelId:$s');

  @override
  bool setStep(int channelId, int step, bool on) {
    calls.add('step:$channelId:$step:$on');
    if (!channels.contains(channelId) || step < 0) return false;
    final s = stepsIn.putIfAbsent((currentPattern, channelId), () => {});
    on ? s.add(step) : s.remove(step);
    return true;
  }

  @override
  bool setPatternLength(int steps) {
    calls.add('patLen:$steps');
    return steps >= 1 && steps <= 512;
  }

  @override
  void setSwing(double v) {
    swing = v;
    calls.add('swing:$v');
  }

  @override
  void setSongMode(bool song) {
    songMode = song;
    calls.add('songMode:$song');
  }

  @override
  void previewChannel(int channelId) => calls.add('preview:$channelId');

  /// Last notes sent per channel.
  final Map<int, List<EngineNote>> notes = {};

  @override
  bool setChannelNotes(int channelId, List<EngineNote> n) {
    calls.add('notes:$channelId:${n.length}');
    if (!channels.contains(channelId)) return false;
    notes[channelId] = List.of(n);
    notesIn[(currentPattern, channelId)] = List.of(n);
    return true;
  }

  @override
  void previewNote(int channelId, int pitch, double velocity) =>
      calls.add('previewNote:$channelId:$pitch');

  /// MIDI inputs plugged in; [openMidi] maps handles to ids.
  List<({String id, String name})> midiDevices = [];
  final openMidi = <int, String>{};
  int _nextMidi = 1;
  int midiTarget = 0;
  bool recordNotes = false;

  /// What the next [midiPoll] returns: a test plays by adding here.
  final midiQueue = <MidiEvent>[];

  /// Notes of the app that are on, as (channel, pitch).
  final liveNotes = <(int, int)>{};

  @override
  bool liveNoteOn(int channelId, int pitch, double velocity) {
    if (pitch < 0 || pitch > 127 || velocity < 0 || velocity > 1) return false;
    calls.add('liveNoteOn:$channelId:$pitch');
    liveNotes.add((channelId, pitch));
    return true;
  }

  @override
  void liveNoteOff(int channelId, int pitch) {
    calls.add('liveNoteOff:$channelId:$pitch');
    liveNotes.remove((channelId, pitch));
  }

  @override
  void livePanic() {
    calls.add('livePanic');
    liveNotes.clear();
  }

  int midiScans = 0;
  List<({String id, String name})> _listed = [];

  /// Ids that another program holds.
  final midiBusy = <String>{};

  @override
  int midiRescan() {
    _listed = [...midiDevices];
    openMidi.removeWhere((_, id) => !midiDevices.any((d) => d.id == id)); // unplugged
    return ++midiScans;
  }

  @override
  List<MidiInput> midiInputs() {
    return [
      for (final d in _listed)
        (
          id: d.id,
          name: d.name,
          handle: openMidi.entries.where((e) => e.value == d.id).map((e) => e.key).firstOrNull ?? 0,
        ),
    ];
  }

  @override
  int midiOpen(String id) {
    calls.add('midiOpen:$id');
    if (!midiDevices.any((d) => d.id == id)) return -2;
    if (midiBusy.contains(id)) return -3;
    for (final e in openMidi.entries) {
      if (e.value == id) return e.key;
    }
    if (openMidi.length >= 8) return -5;
    openMidi[_nextMidi] = id;
    return _nextMidi++;
  }

  @override
  bool midiClose(int handle) {
    calls.add('midiClose:$handle');
    return openMidi.remove(handle) != null;
  }

  @override
  bool midiIsOpen(int handle) => midiDevices.any((d) => d.id == openMidi[handle]);

  @override
  bool midiConfig(int handle, {required int curve, required double bendSemitones}) {
    if (!openMidi.containsKey(handle) || curve < 0 || curve > 2) return false;
    if (bendSemitones < 0 || bendSemitones > 24) return false;
    calls.add('midiConfig:$handle:$curve:$bendSemitones');
    return true;
  }

  @override
  bool setMidiTarget(int channelId) {
    midiTarget = channelId;
    return true;
  }

  @override
  List<MidiEvent> midiPoll() {
    final out = [...midiQueue];
    midiQueue.clear();
    return out;
  }

  @override
  int midiDropped() => 0;
  @override
  void setRecordNotes(bool on) => recordNotes = on;
  bool recordAudio = true;
  @override
  void setRecordAudio(bool on) => recordAudio = on;

  bool deviceOn = true;

  /// When true, opening the device fails.
  bool deviceFails = false;
  int startAttempts = 0;

  @override
  bool get deviceOk => deviceOn;

  /// Simulates the device dying (unplug) while open.
  void killDevice() => deviceOn = false;

  @override
  bool get deviceHealthy => deviceOn;

  int panLaw = 0;
  @override
  bool setPanLaw(int law) {
    if (law < 0 || law > 1) return false;
    panLaw = law;
    return true;
  }

  // ---- Audio output ----
  int engineRate = 48000;

  /// The choice in force.
  OutputChoice output = const OutputChoice();
  List<OutputDevice> outputs = const [
    (id: 'out-1', name: 'Alto-falantes', isDefault: true, mixRate: 48000),
    (id: 'out-2', name: 'Placa USB', isDefault: false, mixRate: 44100),
  ];

  /// (device id, null = default; mode) -> what refuses it.
  final Map<(String?, OutputMode), OutputError> outputRefusals = {};

  /// Set to make the next [pollOutput] report that the output changed to this.
  OutputStatus? nextOutputStatus;
  OutputStatus? _outputStatus;

  @override
  List<OutputDevice> outputDevices() => outputs;

  int capsAsked = 0;

  /// A pass is ending: refuses this many choices.
  int outputBusy = 0;

  OutputError? _refusal(String? id, OutputMode mode) =>
      id != null && !outputs.any((d) => d.id == id) ? OutputError.missing : outputRefusals[(id, mode)];

  @override
  OutputCaps outputCaps(String? deviceId, OutputMode mode) {
    capsAsked++;
    return (
        error: _refusal(deviceId, mode),
        min: mode == OutputMode.shared ? 1056 : 128,
        max: mode == OutputMode.shared ? 4416 : 480,
        step: mode == OutputMode.shared ? 480 : 32,
        defaultFrames: mode == OutputMode.shared ? 1056 : 128,
        rates: mode == OutputMode.shared ? kSampleRates : const [48000],
      );
  }

  @override
  OutputError? setOutput(OutputChoice choice) {
    calls.add('output:${choice.deviceId}:${choice.mode.name}:${choice.bufferFrames}');
    if (outputBusy > 0) {
      outputBusy--;
      return OutputError.recording;
    }
    if (deviceOn) {
      final e = recordStateValue == 1 || recordStateValue == 2
          ? OutputError.recording
          : _refusal(choice.deviceId, choice.mode);
      if (e != null) return e;
    }
    output = choice;
    _outputStatus = null;
    return null;
  }

  @override
  bool pollOutput() {
    final s = nextOutputStatus;
    if (s == null) return false;
    nextOutputStatus = null;
    _outputStatus = s;
    deviceOn = s.state == OutputState.running || s.state == OutputState.substitute;
    return true;
  }

  @override
  OutputStatus get outputStatus {
    if (_outputStatus case final s?) return s;
    final d = outputs.where((d) => output.deviceId == null ? d.isDefault : d.id == output.deviceId).firstOrNull;
    final frames = output.bufferFrames > 0 ? output.bufferFrames : output.mode == OutputMode.shared ? 1056 : 128;
    return (
      state: deviceOn ? OutputState.running : OutputState.stopped,
      error: null,
      mode: output.mode,
      bufferFrames: deviceOn ? frames : 0,
      latencyFrames: deviceOn ? frames + 480 : 0,
      sampleRate: engineRate,
      deviceId: deviceOn ? d?.id ?? '' : '',
      deviceName: deviceOn ? d?.name ?? '' : '',
    );
  }

  @override
  void suspendDevice() => deviceOn = false;

  @override
  bool resumeDevice() {
    startAttempts++;
    return deviceOn = !deviceFails;
  }

  // Stretch simulation: synchronous, the "worker" finishes at once.
  bool stretchEnabled = true;
  final List<bool> stretchCalls = [];
  final Map<(int, bool), double> originalBpm = {};
  int stretchGen = 0;

  /// Frames after a clip's start where its tempo is read (as in the engine).
  static const kTempoLookFrames = 2;

  double _localBpm(int id) {
    if (tempoMap.isEmpty) return bpm;
    double slope(double t) => (_tickToFrameD(t + 1e-4) - _tickToFrameD(t)) / 1e-4;
    // Just after the start, like the engine (a start is a rounded tick).
    return 60 * _sr / 96 / slope(frameToTick(clips[id]!.startFrame + kTempoLookFrames));
  }

  /// Stretched buffers come out up to a frame short.
  bool floorStretch = false;

  /// Clip id -> factor of the buffer it keeps while jobs are held.
  Map<int, double>? _heldFactor;

  /// Stretch jobs stay unfinished: clips keep the buffer they play.
  void holdStretch() => _heldFactor = {for (final id in clips.keys) id: _factor(id)};

  /// The held jobs land (generation bumps; the app has not polled yet).
  void finishStretch() {
    _heldFactor = null;
    stretchGen++;
  }

  int _bufferFrames(int clipId) {
    final want = clips[clipId]!.lengthFrames * _factor(clipId);
    return floorStretch ? want.floor() : want.round();
  }

  double _factor(int clipId) {
    if (_heldFactor case final h?) return h[clipId] ?? 1;
    final o = originalBpm[(clipId, false)] ?? 0;
    return stretchEnabled && o > 0 ? o / _localBpm(clipId) : 1.0;
  }

  @override
  bool setStretchEnabled(bool on) {
    stretchEnabled = on;
    stretchCalls.add(on);
    stretchGen++;
    return true;
  }

  @override
  bool setOriginalBpm(int id, {required bool isChannel, required double bpm}) {
    originalBpm[(id, isChannel)] = bpm;
    stretchGen++;
    return true;
  }

  @override
  ClipRegion? clipRegion(int clipId) {
    final c = clips[clipId];
    if (c == null) return null;
    if (patternClipOf.containsKey(clipId) || autoClipOf.containsKey(clipId)) {
      final r = regions[clipId]!;
      return (offset: r.offset, length: r.length, bufferFrames: 0);
    }
    final buf = _bufferFrames(clipId);
    final f = c.lengthFrames == 0 ? 1.0 : buf / c.lengthFrames;
    final r = regions[clipId] ?? (offset: 0, length: c.lengthFrames);
    return (offset: (r.offset * f).round(), length: (r.length * f).round(), bufferFrames: buf);
  }

  @override
  int get stretchGeneration => stretchGen;

  // ---- mixer ----
  final Map<int, double> insertVolume = {}, insertPan = {}, insertSep = {};
  final Map<int, bool> insertMute = {}, insertSolo = {}, insertPhase = {}, insertSwap = {};
  final Map<(int, int), (double, double)> insertEq = {};
  final Map<int, int> channelRoute = {}, trackRoute = {};
  final List<String> mixerCalls = [];
  Float32List nextPeaks = Float32List(kInsertCount * 2);
  bool _ins(int i) => i >= 0 && i < kInsertCount;

  @override
  bool setInsertVolume(int insert, double v) {
    if (!_ins(insert) || v < 0 || v > 1.25) return false;
    insertVolume[insert] = v;
    return true;
  }

  @override
  bool setInsertPan(int insert, double p) {
    if (!_ins(insert)) return false;
    insertPan[insert] = p;
    return true;
  }

  @override
  bool setInsertMute(int insert, bool m) {
    if (!_ins(insert)) return false;
    insertMute[insert] = m;
    return true;
  }

  @override
  bool setInsertSolo(int insert, bool s) {
    if (!_ins(insert)) return false;
    insertSolo[insert] = s;
    return true;
  }

  @override
  bool setInsertStereoSep(int insert, double sep) {
    if (!_ins(insert)) return false;
    insertSep[insert] = sep;
    return true;
  }

  @override
  bool setInsertPhaseInvert(int insert, bool on) {
    if (!_ins(insert)) return false;
    insertPhase[insert] = on;
    return true;
  }

  @override
  bool setInsertSwap(int insert, bool on) {
    if (!_ins(insert)) return false;
    insertSwap[insert] = on;
    return true;
  }

  @override
  bool setInsertEq(int insert, int band, double freqHz, double gainDb) {
    if (!_ins(insert) || band < 0 || band > 2) return false;
    if (freqHz < 20 || freqHz > 20000 || gainDb < -18 || gainDb > 18) return false;
    insertEq[(insert, band)] = (freqHz, gainDb);
    mixerCalls.add('eq:$insert:$band');
    return true;
  }

  final Map<(int, int), double> insertEqQ = {};
  final Map<int, double> insertDelay = {};

  @override
  bool setInsertEqQ(int insert, int band, double q) {
    if (!_ins(insert) || band < 0 || band > 2 || !(q >= 0.3 && q <= 8)) return false;
    insertEqQ[(insert, band)] = q;
    return true;
  }

  @override
  bool setInsertDelay(int insert, double ms) {
    if (!_ins(insert) || !(ms >= 0 && ms <= 500)) return false;
    insertDelay[insert] = ms;
    return true;
  }

  /// Links that tap before the fader; like the engine, one removed is forgotten.
  final Set<(int, int)> preSends = {};

  @override
  bool setSendPre(int src, int dst, bool pre) {
    if (!sends.containsKey((src, dst))) return false;
    pre ? preSends.add((src, dst)) : preSends.remove((src, dst));
    return true;
  }

  @override
  bool routeChannel(int channelId, int insert) {
    if (!_ins(insert)) return false;
    channelRoute[channelId] = insert;
    mixerCalls.add('routeChannel:$channelId:$insert');
    return true;
  }

  @override
  bool routeTrack(int trackId, int insert) {
    if (!_ins(insert)) return false;
    trackRoute[trackId] = insert;
    return true;
  }

  // ---- routing: (level, sidechain) per (src, dst); mirrors the engine's checks ----
  final Map<(int, int), (double, bool)> sends = {};
  final Map<int, bool> toMaster = {};
  final List<String> sendCalls = [];

  bool _reaches(int from, int to) {
    final seen = <int>{};
    final stack = [from];
    while (stack.isNotEmpty) {
      final n = stack.removeLast();
      if (n == to) return true;
      if (!seen.add(n)) continue;
      for (final k in sends.keys) {
        if (k.$1 == n) stack.add(k.$2);
      }
    }
    return false;
  }

  @override
  bool setSend(int src, int dst, double level, bool sidechain) {
    sendCalls.add('send:$src:$dst:${level.toStringAsFixed(1)}:${sidechain ? 1 : 0}');
    if (src < 1 || src >= kInsertCount || dst < 1 || dst >= kInsertCount || src == dst || level.isNaN || level > 1.25) {
      return false;
    }
    if (level < 0) {
      sends.remove((src, dst));
      preSends.remove((src, dst));
      return true;
    }
    if (!sends.containsKey((src, dst)) && _reaches(dst, src)) return false;
    sends[(src, dst)] = (sidechain ? 0.0 : level, sidechain);
    return true;
  }

  @override
  bool setToMaster(int insert, bool on) {
    if (insert < 1 || insert >= kInsertCount) return false;
    toMaster[insert] = on;
    return true;
  }

  // ---- effect slots: (type, params, mix, enabled) per (insert, slot) ----
  final Map<(int, int), int> fxType = {};
  final Map<(int, int), List<double>> fxParams = {};
  final Map<(int, int), double> fxMix = {};
  final Map<(int, int), bool> fxEnabled = {};
  final Map<int, bool> fxSlotsOn = {};
  final List<String> fxCalls = [];

  /// Simulates a full engine control queue.
  bool refuseFx = false;
  static const _fxCounts = {
    1: 3, 2: 4, 3: 4, 4: 6, 5: 2, 6: 3, //
    7: 29, 8: 14, 9: 6, 10: 3, //
    11: 6, 12: 5, 13: 6, 14: 4, 15: 4, 16: 7, 17: 8,
  };
  bool _slot(int i, int s) => _ins(i) && s >= 0 && s < 10;

  @override
  bool setFx(int insert, int slot, int type) {
    if (refuseFx) return false;
    if (!_slot(insert, slot) || (type != 0 && !_fxCounts.containsKey(type))) return false;
    fxType[(insert, slot)] = type;
    scopeWatchers.remove((insert, slot)); // the tap goes with the effect
    fxParams[(insert, slot)] = List.filled(_fxCounts[type] ?? 0, -1);
    fxCalls.add('set:$insert:$slot:$type');
    return true;
  }

  @override
  bool setFxParam(int insert, int slot, int param, double value01) {
    final t = fxType[(insert, slot)] ?? 0;
    if (!_slot(insert, slot) || t == 0 || param < 0 || param >= _fxCounts[t]!) return false;
    if (!(value01 >= 0 && value01 <= 1)) return false;
    fxParams[(insert, slot)]![param] = value01;
    return true;
  }

  @override
  bool setFxMix(int insert, int slot, double mix) {
    if (!_slot(insert, slot) || !(mix >= 0 && mix <= 1)) return false;
    fxMix[(insert, slot)] = mix;
    return true;
  }

  @override
  bool setFxEnabled(int insert, int slot, bool on) {
    if (!_slot(insert, slot)) return false;
    fxEnabled[(insert, slot)] = on;
    return true;
  }

  @override
  bool setFxSlotsEnabled(int insert, bool on) {
    if (!_ins(insert)) return false;
    fxSlotsOn[insert] = on;
    return true;
  }

  @override
  bool moveFx(int insert, int from, int to) {
    if (!_slot(insert, from) || !_slot(insert, to)) return false;
    void rot<T>(Map<(int, int), T> m) {
      final list = [for (var s = 0; s < 10; s++) m[(insert, s)]];
      list.insert(to, list.removeAt(from));
      for (var s = 0; s < 10; s++) {
        final v = list[s];
        v == null ? m.remove((insert, s)) : m[(insert, s)] = v;
      }
    }

    rot(fxType);
    rot(fxParams);
    rot(fxMix);
    rot(fxEnabled);
    rot(scopeWatchers);
    fxCalls.add('move:$insert:$from:$to');
    return true;
  }

  int fxTypeAt(int insert, int slot) => fxType[(insert, slot)] ?? 0;

  final exportStarts = <({String path, int format, int channels, int range, int tail, bool split})>[];
  final Map<int, String> exportInsertNames = {};
  int exportStartResult = 0;
  double exportProgressValue = 0;
  int exportStateValue = 0;
  int exportCancels = 0;

  /// Cancel arrives after the render finished: the job still ends done.
  bool cancelEndsDone = false;
  List<String> exportFileList = const [];

  @override
  int exportStart(String path,
      {required int format, required int channels, required int range, required int tail, required bool split}) {
    exportStarts.add((path: path, format: format, channels: channels, range: range, tail: tail, split: split));
    if (exportStartResult == 0) {
      exportStateValue = 1;
      exportProgressValue = 0;
    }
    return exportStartResult;
  }

  @override
  double exportProgress() => exportProgressValue;
  @override
  int exportState() => exportStateValue;

  @override
  bool exportCancel() {
    exportCancels++;
    if (exportStateValue != 1) return false;
    exportStateValue = cancelEndsDone ? 2 : 3;
    return true;
  }

  @override
  List<String> exportFiles() => exportStateValue == 2 ? exportFileList : const [];

  @override
  bool setExportInsertName(int insert, String name) {
    exportInsertNames[insert] = name;
    return true;
  }

  @override
  Float32List mixerPeaks() {
    final p = nextPeaks;
    nextPeaks = Float32List(kInsertCount * 2);
    return p;
  }

  // ---- Visualizers and load ----
  /// Watchers per (insert, slot); slot -1 = the insert's output.
  final Map<(int, int), int> scopeWatchers = {};

  /// Taps made: each one starts the measures of its point.
  final List<(int, int)> scopeStarts = [];

  /// What every watched point gives (null = a silent signal at rest).
  Float32List? scopeSignal;

  /// The renderer went on: [lr] comes after what there was.
  void feedScope(Float32List lr) {
    final old = scopeSignal ?? Float32List(0);
    scopeSignal = Float32List(old.length + lr.length)
      ..setAll(0, old)
      ..setAll(old.length, lr);
  }

  int scopeReads = 0, spectrumCalls = 0, loudnessCalls = 0, cpuLoadCalls = 0;
  ScopeSpectrum? spectrumValue;
  Loudness? loudnessValue;
  final List<(int, int)> loudnessResets = [];
  CpuLoad cpuLoadValue = (average: 0, peak: 0, lateBlocks: 0);
  List<LoadItem> cpuItemsValue = const [];
  bool cpuDetail = false;

  @override
  int scopeWatch(int insert, int slot, bool on) {
    final at = (insert, slot), n = scopeWatchers[at] ?? 0;
    if (!_ins(insert) || (slot != -1 && fxType[at] != 17) || (!on && n == 0)) return -1;
    if (on && n == 0) {
      final same = scopeWatchers.keys.where((k) => (k.$2 == -1) == (slot == -1)).length;
      if (same >= (slot == -1 ? 4 : 8)) return -2;
    }
    if (on && n == 0) scopeStarts.add(at);
    final next = on ? n + 1 : n - 1;
    next == 0 ? scopeWatchers.remove(at) : scopeWatchers[at] = next;
    return 0;
  }

  bool _watched(int insert, int slot) => scopeWatchers.containsKey((insert, slot));

  @override
  ScopeBlock? scopeRead(int insert, int slot, int pos, int frames) {
    scopeReads++;
    if (!_watched(insert, slot) || frames < 0) return null;
    final all = scopeSignal ?? Float32List(0), end = all.length ~/ 2;
    var from = pos < 0 || pos > end ? end - frames : pos;
    if (from < 0) from = 0;
    final to = from + frames < end ? from + frames : end;
    return (pos: to, frames: all.sublist(from * 2, to * 2));
  }

  @override
  ScopeSpectrum? scopeSpectrum(int insert, int slot, {required int bins, required int fftSize}) {
    spectrumCalls++;
    if (!_watched(insert, slot) || bins < 2 || bins > 4096 || !const [2048, 4096, 8192].contains(fftSize)) return null;
    return spectrumValue ?? (live: false, db: Float32List(bins)..fillRange(0, bins, kFloorDb));
  }

  @override
  Loudness? loudness(int insert, int slot) {
    loudnessCalls++;
    return _watched(insert, slot) ? loudnessValue ?? kNoLoudness : null;
  }

  @override
  bool loudnessReset(int insert, int slot) {
    if (!_watched(insert, slot)) return false;
    loudnessResets.add((insert, slot));
    return true;
  }

  @override
  CpuLoad cpuLoad() {
    cpuLoadCalls++;
    return cpuLoadValue;
  }

  @override
  void setCpuDetail(bool on) => cpuDetail = on;

  @override
  List<LoadItem> cpuItems() => cpuDetail ? cpuItemsValue : const [];

  // ---- Recording ----
  List<InputDevice> devices = const [
    (id: 'mic-1', name: 'Microfone', channels: 1, isDefault: true),
    (id: 'line-2', name: 'Linha', channels: 2, isDefault: false),
  ];

  /// Device id -> set_input result (e.g. -3 access denied).
  final Map<String, int> inputResults = {};
  final Map<int, ({String? id, int mode})> inputs = {};
  final Map<int, bool> armed = {};
  final Map<int, bool> monitor = {};
  ({bool on, bool countIn}) record = (on: false, countIn: false);
  int recordStateValue = 0;
  List<RecordTake> takes = const [];
  int dropped = 0;
  int? latencyComp;
  String? recordFolder;

  @override
  List<InputDevice> inputDevices() => devices;

  @override
  int setInsertInput(int insert, String? deviceId, int mode) {
    if (insert < 1 || insert >= kInsertCount || mode < 0 || mode > 2) return -1;
    if (deviceId != null) {
      final r = inputResults[deviceId] ?? (devices.any((d) => d.id == deviceId) ? 0 : -2);
      if (r != 0) return r;
    }
    inputs[insert] = (id: deviceId, mode: mode);
    return 0;
  }

  @override
  bool armInsert(int insert, bool on) {
    armed[insert] = on;
    return insert >= 1 && insert < kInsertCount;
  }

  @override
  bool setInsertMonitor(int insert, bool on) {
    monitor[insert] = on;
    return insert >= 1 && insert < kInsertCount;
  }

  @override
  void setRecord(bool on, {required bool countIn}) => record = (on: on, countIn: countIn);
  @override
  int recordState() => recordStateValue;
  @override
  /// Read-and-clear, like the engine queue.
  List<RecordTake> recordTakes() {
    if (recordStateValue < 3) return const [];
    if (discardLive) {
      discardLive = false;
      takes = const [];
    }
    final t = takes;
    takes = const [];
    return t;
  }
  @override
  int recordDropped() => dropped;

  /// Takes of the live pass are dropped too (set when discard came mid-pass).
  bool discardLive = false;
  int discards = 0;

  @override
  void discardRecording() {
    discards++;
    takes = const [];
    discardLive = recordStateValue == 1 || recordStateValue == 2;
  }

  @override
  bool setLatencyCompMs(int ms) {
    if (ms < -200 || ms > 200) return false;
    latencyComp = ms;
    return true;
  }

  @override
  void setRecordFolder(String folder) => recordFolder = folder;

  int folderCheck = 0, folderChecks = 0, recordTroubleValue = 0;
  @override
  Future<int> checkRecordFolder() async {
    folderChecks++;
    return folderCheck;
  }

  @override
  int recordTrouble() => recordTroubleValue;

  int recordTroubleBeforeValue = 0;
  @override
  int recordTroubleBefore() => recordTroubleBeforeValue;

  // ---- Audio editor ----
  /// File length per path (loadClip uses it; editSave records it).
  final Map<String, int> fileLengths = {};
  final Map<int, String> loadedPaths = {};

  /// Runs inside loadClip after the clip exists (e.g. Descartar mid-apply).
  void Function(String path)? afterLoad;

  /// Sampler channel id -> current sample path (setChannelSample).
  final Map<int, String> channelSamples = {};

  /// Instrument channel id -> engine type / params.
  final Map<int, int> instrumentTypes = {};
  final Map<int, List<double>> instrumentParams = {};

  /// Instrument channel id -> its sampler settings (PITCH, slide, INS).
  final Map<int, List<double>> instrumentSampler = {};

  /// (channel, pad, layer) -> (path, lo, hi); (channel, pad) -> insert.
  final Map<(int, int, int), (String, double, double)> padLayers = {};
  final Map<(int, int), int> padInserts = {};
  final List<(int, int, double)> padPreviews = [];

  /// When set, every [setPadLayer] waits for it.
  Completer<void>? padGate;

  @override
  int addInstrumentChannel(int type) {
    final n = instrumentParamCount(type);
    if (n <= 0) return -1;
    final id = _nextChannel++;
    channels.add(id);
    instrumentTypes[id] = type;
    instrumentSampler[id] = List.of(kSamplerDefaults);
    instrumentParams[id] = [for (var i = 0; i < n; i++) instrumentParamDefault(type, i)];
    calls.add('addInstrument:$id:$type');
    return id;
  }

  InstrumentSpec? _instrumentOf(int type) {
    for (final s in kInstruments) {
      if (s.engineType == type) return s;
    }
    return null;
  }

  @override
  int instrumentParamCount(int type) => _instrumentOf(type)?.params.length ?? -1;
  @override
  double instrumentParamDefault(int type, int param) => _instrumentOf(type)!.params[param].defaultValue;

  @override
  bool setInstrumentParam(int channelId, int param, double value01) {
    final ps = instrumentParams[channelId];
    if (ps == null || !channels.contains(channelId) || param < 0 || param >= ps.length) return false;
    if (!(value01 >= 0 && value01 <= 1)) return false;
    ps[param] = value01;
    return true;
  }

  @override
  double instrumentParam(int channelId, int param) => instrumentParams[channelId]?[param] ?? double.nan;

  bool _isPad(int ch, int pad, int layer) =>
      channels.contains(ch) && instrumentTypes[ch] == 4 && pad >= 0 && pad < 16 && layer >= 0 && layer < 4;

  @override
  Future<void> setPadLayer(int channelId, int pad, int layer, String path, double lo, double hi) {
    final gate = padGate;
    final done = _padLoads.then((_) async {
      if (gate != null) await gate.future;
      _setPadLayer(channelId, pad, layer, path, lo, hi);
    });
    _padLoads = done.catchError((_) {});
    return done;
  }

  /// One decode after another, as the engine service.
  Future<void> _padLoads = Future.value();

  void _setPadLayer(int channelId, int pad, int layer, String path, double lo, double hi) {
    final code = _failCode(path);
    if (code != null) throw MusianLoadException(code, path);
    if (!channels.contains(channelId)) throw MusianLoadException(-100, path);
    if (!_isPad(channelId, pad, layer) || !(lo < hi)) throw MusianLoadException(-4, path);
    calls.add('padLayer:$channelId:$pad:$layer:$path');
    padLayers[(channelId, pad, layer)] = (path, lo, hi);
  }

  @override
  bool setPadLayerRange(int channelId, int pad, int layer, double lo, double hi) {
    final l = padLayers[(channelId, pad, layer)];
    if (l == null || !_isPad(channelId, pad, layer) || !(lo >= 0 && lo < hi && hi <= 1)) return false;
    padLayers[(channelId, pad, layer)] = (l.$1, lo, hi);
    return true;
  }

  @override
  bool clearPadLayer(int channelId, int pad, int layer) {
    if (!_isPad(channelId, pad, layer)) return false;
    padLayers.remove((channelId, pad, layer));
    return true;
  }

  @override
  bool setPadInsert(int channelId, int pad, int insert) {
    if (!_isPad(channelId, pad, 0) || insert < -1 || insert >= kInsertCount) return false;
    padInserts[(channelId, pad)] = insert;
    return true;
  }

  @override
  bool previewPad(int channelId, int pad, double velocity) {
    if (!_isPad(channelId, pad, 0)) return false;
    padPreviews.add((channelId, pad, velocity));
    return true;
  }

  @override
  Future<void> setChannelSample(int channelId, String path) async {
    final code = _failCode(path);
    if (code != null) throw MusianLoadException(code, path);
    if (!channels.contains(channelId)) throw MusianLoadException(-100, path);
    calls.add('setChannelSample:$channelId:$path');
    channelSamples[channelId] = path;
  }

  /// Open result per path (-1 / -2); default a 2-channel 48 kHz buffer of
  /// [fileLengths] (or [clipLength]) frames.
  final Map<String, int> editOpenCodes = {};
  final Map<int, FakeEdit> edits = {};
  int _nextEdit = 1;
  final List<String> editCalls = [];

  /// Forced result of the next editApply/editUndo (e.g. -4), then cleared.
  int? editForce;
  int editSaveResult = 0;
  int previewPos = -1;
  ({int h, int from, int to, bool loop})? lastPreview;

  @override
  Future<int> editOpen(String path) async {
    final code = editOpenCodes[path];
    if (code != null) return code;
    final h = _nextEdit++;
    edits[h] = FakeEdit(path, fileLengths[path] ?? clipLength);
    editCalls.add('open:$path');
    return h;
  }

  @override
  bool editClose(int h) {
    editCalls.add('close:$h');
    return edits.remove(h) != null;
  }

  @override
  int editLength(int h) => edits[h]?.length ?? -1;

  @override
  ({int rate, int channels})? editInfo(int h) =>
      edits[h] == null ? null : (rate: 48000, channels: 2);

  @override
  Float32List editPeaks(int h, int from, int to, int bins) {
    final e = edits[h];
    if (e == null || from < 0 || to > e.length || from >= to || bins <= 0) return Float32List(0);
    final out = Float32List(bins * 4);
    for (var i = 0; i < out.length; i += 2) {
      out[i] = -0.5;
      out[i + 1] = 0.5;
    }
    return out;
  }

  @override
  int editApply(int h, int op, int from, int to, double param) {
    editCalls.add('apply:$h:$op:$from:$to:$param');
    final e = edits[h];
    if (e == null || from < 0 || to > e.length || from >= to || op < 0 || op > 7) return -1;
    if (op == EditOp.gain && !(param >= -24 && param <= 24)) return -1;
    if (op == EditOp.delete && to - from == e.length) return -1;
    if (editForce case final f?) {
      editForce = null;
      return f;
    }
    e.undo.add(e.length);
    e.redo.clear();
    if (op == EditOp.delete) e.length -= to - from;
    if (op == EditOp.crop) e.length = to - from;
    return 0;
  }

  @override
  int editUndo(int h) {
    final e = edits[h];
    if (e == null || e.undo.isEmpty) return -1;
    if (editForce case final f?) {
      editForce = null;
      return f;
    }
    e.redo.add(e.length);
    e.length = e.undo.removeLast();
    editCalls.add('undo:$h');
    return 0;
  }

  @override
  int editRedo(int h) {
    final e = edits[h];
    if (e == null || e.redo.isEmpty) return -1;
    e.undo.add(e.length);
    e.length = e.redo.removeLast();
    editCalls.add('redo:$h');
    return 0;
  }

  @override
  bool editCanUndo(int h) => edits[h]?.undo.isNotEmpty ?? false;
  @override
  bool editCanRedo(int h) => edits[h]?.redo.isNotEmpty ?? false;

  @override
  int editPreview(int h, int from, int to, bool loop) {
    final e = edits[h];
    if (e == null || from < 0 || to > e.length || from >= to) return -1;
    lastPreview = (h: h, from: from, to: to, loop: loop);
    previewPos = from;
    playing = false;
    editCalls.add('preview:$h:$from:$to:$loop');
    return 0;
  }

  @override
  void editPreviewStop() {
    previewPos = -1;
    editCalls.add('previewStop');
  }

  @override
  int editPreviewPos() => previewPos;

  /// Browser previews: every path asked for, the one playing and its gain.
  final List<String> filePreviews = [];
  String? filePreview;
  double filePreviewGain = 1, filePreviewPosition = 0;
  int previewFileResult = 0;

  @override
  int previewFile(String path, double gain) {
    filePreviews.add(path);
    if (previewFileResult != 0) return previewFileResult;
    filePreview = path;
    filePreviewGain = gain;
    filePreviewPosition = _failCode(path)?.toDouble() ?? 0;
    return 0;
  }

  @override
  void previewFileStop() => filePreview = null;
  @override
  void previewFileGain(double gain) => filePreviewGain = gain;
  @override
  double previewFilePos() => filePreview == null ? -1 : filePreviewPosition;

  /// Overviews asked for and cancelled; [overview] is what they answer.
  final List<String> overviews = [], cancelledOverviews = [];
  FileOverview? overview;

  @override
  FileOverviewJob fileOverview(String path, int bins) {
    overviews.add(path);
    return FileOverviewJob(Future.value(overview), () => cancelledOverviews.add(path));
  }

  final List<String> savedEdits = [];

  /// Runs right after editSave wrote the file (e.g. a New mid-apply).
  void Function()? afterSave;

  @override
  Future<int> editSave(int h, String path) async {
    final e = edits[h];
    if (e == null || editSaveResult != 0) return -1;
    File(path).writeAsBytesSync(const [1, 2, 3, 4]);
    fileLengths[path] = e.length;
    savedEdits.add(path);
    afterSave?.call();
    return 0;
  }

  @override
  void dispose() {}
}

class FakeEdit {
  FakeEdit(this.path, this.length);
  final String path;
  int length;
  final undo = <int>[];
  final redo = <int>[];
}

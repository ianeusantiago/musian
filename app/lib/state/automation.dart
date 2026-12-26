import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import 'controller_links.dart';
import 'hint.dart';
import 'history.dart';
import 'patterns.dart';
import 'project_state.dart';
import 'recorded_controls.dart';

// ---- targets (engine kinds, see musian_engine.h) ----
const kAutoChannelVolume = 0;
const kAutoChannelPan = 1;
const kAutoChannelPitch = 2;
const kAutoInsertVolume = 3;
const kAutoInsertPan = 4;
const kAutoFxParam = 5;
const kAutoSynthParam = 6;
const kAutoMasterVolume = 7;
const kAutoModX = 8; // sampler channel Mod X (filter cutoff), 0..1
const kAutoModY = 9; // sampler channel Mod Y (resonance), 0..1
const kAutoLevelPan = 10; // channel Misc level pan offset, v×2−1
const kAutoLevelVol = 11; // channel Misc level volume factor, v×2
const kAutoLevelModX = 12; // sampler Misc level Mod X offset, v×2−1
const kAutoLevelModY = 13; // sampler Misc level Mod Y offset, v×2−1
const kAutoInstrumentParam = 20; // instrument channel param b, 0..1
const kAutoTempo = 14; // project tempo: 10 + v × 512 BPM (sent as the tempo map)
const kAutoSendLevel = 15; // mixer send level (a → b), v×1.25

const kTempoMin = 10.0, kTempoMax = 522.0;

/// BPM of a tempo automation value 0..1.
double tempoOf(double v) => kTempoMin + v.clamp(0.0, 1.0) * (kTempoMax - kTempoMin);

/// Tempo automation value 0..1 of [bpm].
double tempoNorm(double bpm) => ((bpm - kTempoMin) / (kTempoMax - kTempoMin)).clamp(0.0, 1.0);

/// Unmuted clips of tempo automations in the order they take over: by start,
/// then lane (lower on screen wins), automation (newer wins), offset, length
/// (shorter wins). Never by list order, which undo changes; length comes last
/// because it is the only one a cut to the right changes.
List<ClipModel> tempoClipsOf(List<AutomationModel> autos, Iterable<ClipModel> clips) {
  final tempo = {for (final a in autos) if (a.target.kind == kAutoTempo) a.id};
  final lanes = <int, int>{};
  for (final c in clips) {
    lanes.putIfAbsent(c.info.trackId, () => lanes.length);
  }
  int order(ClipModel x, ClipModel y) {
    final a = x.ticks!, b = y.ticks!;
    for (final d in [
      a.start - b.start,
      lanes[x.info.trackId]! - lanes[y.info.trackId]!,
      x.automation - y.automation,
      a.offset - b.offset,
    ]) {
      if (d != 0) return d;
    }
    return b.length - a.length;
  }

  return [for (final c in clips) if (!c.muted && tempo.contains(c.automation)) c]..sort(order);
}

/// Tempo map (song ticks) of the unmuted clips of tempo automations. Before
/// the first clip the project BPM [base] holds; a later clip cuts an earlier
/// one it overlaps; after a clip its last value holds. Curved segments are
/// sampled every 24 ticks; Hold is a step.
List<TempoPoint> tempoMapOf(List<AutomationModel> autos, Iterable<ClipModel> clips, double base) {
  final byId = {for (final a in autos) a.id: a};
  final tc = tempoClipsOf(autos, clips);
  final out = <TempoPoint>[];
  if (tc.isNotEmpty && tc.first.ticks!.start > 0) out.add((tick: 0, bpm: base, curve: 1));
  for (var n = 0; n < tc.length; n++) {
    final ps = byId[tc[n].automation]!.points;
    final t = tc[n].ticks!;
    var end = t.start + t.length;
    if (n + 1 < tc.length) end = math.min(end, tc[n + 1].ticks!.start);
    final o = t.offset.toDouble(), e = o + end - t.start;
    if (e <= o) continue;
    void add(double local, double v, int curve) =>
        out.add((tick: t.start + local - o, bpm: tempoOf(v), curve: curve));
    // The segment of point [i] (-1: before the first) from local tick [x].
    void segment(int i, double x, double v) {
      final p = i < 0 || i + 1 >= ps.length ? null : ps[i];
      final next = i + 1 < ps.length ? math.min(ps[i + 1].t, e) : e;
      if (next <= x) return add(x, v, 1); // jump to a coincident point
      add(x, v, p?.type == CurveType.hold ? 1 : 0);
      if (p == null || p.type == CurveType.hold || (p.type == CurveType.single && p.tension == 0)) return;
      final step = p.type == CurveType.stairs || p.type == CurveType.pulse ? 1 : 0;
      if (step == 1) out[out.length - 1] = (tick: out.last.tick, bpm: out.last.bpm, curve: 1);
      // Counted from the point, so a cut piece samples the curve where the
      // whole did.
      for (var y = p.t + 24 * (((x - p.t) / 24).floor() + 1); y < next; y += 24) {
        add(y, evalPoints(ps, y), step);
      }
    }

    segment(ps.lastIndexWhere((p) => p.t <= o), o, evalPoints(ps, o));
    var last = o;
    for (var i = 0; i < ps.length; i++) {
      if (ps[i].t <= o || ps[i].t > e) continue;
      segment(i, last = ps[i].t, ps[i].v);
    }
    if (last < e) {
      add(e, evalPoints(ps, e), 1);
    } else {
      out[out.length - 1] = (tick: out.last.tick, bpm: out.last.bpm, curve: 1);
    }
  }
  return out;
}

/// Curve types (a point's type shapes the segment that starts at it).
enum CurveType {
  single('Single curve'),
  double_('Double curve'),
  hold('Hold'),
  stairs('Stairs'),
  smoothStairs('Smooth stairs'),
  pulse('Pulse'),
  wave('Wave'),
  halfSine('Half sine');

  const CurveType(this.label);
  final String label;
}

/// Ticks of one bar (PPQ 96, 4/4).
const kBarTicks = 384;

/// Default automation clip length (4 bars).
const kAutoDefaultTicks = 4 * kBarTicks;

/// Typed parameter address {kind, a, b, c} (unused fields 0).
class AutoTarget {
  const AutoTarget(this.kind, [this.a = 0, this.b = 0, this.c = 0]);
  final int kind, a, b, c;

  /// [a] is a channel id (follows channel delete/undo aliases).
  bool get onChannel =>
      kind == kAutoChannelVolume || kind == kAutoChannelPan || kind == kAutoChannelPitch ||
      kind == kAutoSynthParam || kind == kAutoInstrumentParam || kind == kAutoModX || kind == kAutoModY ||
      (kind >= kAutoLevelPan && kind <= kAutoLevelModY);

  /// The target after its mixer inserts became [map] of them.
  AutoTarget mapInserts(int Function(int insert) map) => switch (kind) {
        kAutoInsertVolume || kAutoInsertPan || kAutoFxParam => AutoTarget(kind, map(a), b, c),
        kAutoSendLevel => AutoTarget(kind, map(a), map(b), c),
        _ => this,
      };

  AutoTarget withA(int a) => AutoTarget(kind, a, b, c);

  @override
  bool operator ==(Object other) => other is AutoTarget && other.kind == kind && other.a == a && other.b == b && other.c == c;

  @override
  int get hashCode => Object.hash(kind, a, b, c);

  @override
  String toString() => 'AutoTarget($kind, $a, $b, $c)';
}

/// One point: clip-local [t] (ticks), value [v] 0..1, [tension] -1..1.
class AutoPoint {
  const AutoPoint(this.t, this.v, {this.tension = 0, this.type = CurveType.single});
  final double t, v, tension;
  final CurveType type;

  AutoPoint copyWith({double? t, double? v, double? tension, CurveType? type}) =>
      AutoPoint(t ?? this.t, v ?? this.v, tension: tension ?? this.tension, type: type ?? this.type);

  @override
  bool operator ==(Object other) =>
      other is AutoPoint &&
      other.t == t &&
      other.v == v &&
      other.tension == tension &&
      other.type == type;

  @override
  int get hashCode => Object.hash(t, v, tension, type);

  @override
  String toString() => 'AutoPoint($t, $v, $tension, ${type.name})';
}

/// An automation (FL: the clip's data); clips on the Playlist reference it by
/// app [id] (stable; the engine id may change, see [Automations.engineIdOrNull]).
class AutomationModel {
  const AutomationModel({
    required this.id,
    required this.name,
    required this.target,
    required this.points,
    this.length = kAutoDefaultTicks,
  });
  final int id;
  final String name;
  final AutoTarget target;

  /// Sorted by time; at least 2.
  final List<AutoPoint> points;

  /// Editor range in ticks (points are clamped to 0..[length]).
  final int length;

  AutomationModel copyWith({List<AutoPoint>? points, AutoTarget? target, String? name}) =>
      AutomationModel(
        id: id,
        name: name ?? this.name,
        target: target ?? this.target,
        points: points ?? this.points,
        length: length,
      );
}

// ---- curve math (same formulas as engine/src/core/automation.cpp) ----

/// Value between [v0] and [v1] at [x] (0..1) for a segment of [type]; clamped 0..1.
double evalCurve(CurveType type, double tension, double v0, double v1, double x) {
  final t = tension.clamp(-1.0, 1.0);
  x = x.clamp(0.0, 1.0);
  final d = v1 - v0;
  double s;
  switch (type) {
    case CurveType.single:
      s = math.pow(x, math.pow(8, t)).toDouble();
    case CurveType.double_:
      final e = math.pow(8, t);
      s = x < 0.5 ? 0.5 * math.pow(2 * x, e) : 1 - 0.5 * math.pow(2 - 2 * x, e);
    case CurveType.hold:
      return v0.clamp(0.0, 1.0);
    case CurveType.stairs:
      final n = (4 * (1 + 12 * t.abs())).round();
      s = x >= 1 ? 1 : (x * n).floor() / n;
    case CurveType.smoothStairs:
      final n = (4 * (1 + 12 * t.abs())).round();
      final u = x * n;
      final k = u.floor();
      final f = u - k;
      s = (k + f * f * (3 - 2 * f)) / n;
    case CurveType.pulse:
      final p = 1 + (15 * t.abs()).round();
      if (x >= 1) {
        s = 1;
      } else {
        final u = x * p;
        s = u - u.floor() < 0.5 ? 0 : 1;
      }
    case CurveType.wave:
      final w = 1 + (15 * t.abs()).round();
      final v = v0 + d * x + 0.25 * d * math.sin(2 * math.pi * w * x) * (t < 0 ? -1 : 1);
      return v.clamp(0.0, 1.0);
    case CurveType.halfSine:
      s = 0.5 - 0.5 * math.cos(math.pi * x);
  }
  return (v0 + d * s).clamp(0.0, 1.0);
}

/// Value of sorted [points] at [tick]; -1 when there are none. Coincident
/// points: the later one wins at and after their time.
double evalPoints(List<AutoPoint> points, double tick) {
  if (points.isEmpty) return -1;
  if (tick < points.first.t) return points.first.v;
  var i = 0;
  for (var k = 0; k < points.length; k++) {
    if (points[k].t <= tick) i = k;
  }
  if (i == points.length - 1) return points.last.v;
  final a = points[i], b = points[i + 1];
  return evalCurve(a.type, a.tension, a.v, b.v, (tick - a.t) / (b.t - a.t));
}

List<AutoPoint> sortedPoints(Iterable<AutoPoint> ps) {
  final l = [...ps];
  // Stable sort by time.
  final idx = [for (var i = 0; i < l.length; i++) i];
  idx.sort((x, y) {
    final c = l[x].t.compareTo(l[y].t);
    return c != 0 ? c : x.compareTo(y);
  });
  return List.unmodifiable([for (final i in idx) l[i]]);
}

// ---- point edits (pure; the editor sends the result to [Automations.setPoints]) ----

double _snapT(double t, int snapTicks, bool bypass) =>
    bypass || snapTicks <= 1 ? t : (t / snapTicks).round() * snapTicks.toDouble();

/// Adds a Single point at [t] (snapped unless [bypass]) with value [v].
List<AutoPoint> addPoint(List<AutoPoint> ps, double t, double v,
    {required int length, int snapTicks = 1, bool bypass = false}) {
  final at = _snapT(t, snapTicks, bypass).clamp(0.0, length.toDouble());
  return sortedPoints([...ps, AutoPoint(at, v.clamp(0.0, 1.0))]);
}

/// Moves point [i]: time snapped unless [bypass], kept between its
/// neighbours and inside 0..[length]; value clamped 0..1.
List<AutoPoint> movePoint(List<AutoPoint> ps, int i, double t, double v,
    {required int length, int snapTicks = 1, bool bypass = false}) {
  final lo = i == 0 ? 0.0 : ps[i - 1].t;
  final hi = i == ps.length - 1 ? length.toDouble() : ps[i + 1].t;
  final at = _snapT(t, snapTicks, bypass).clamp(math.min(lo, hi), math.max(lo, hi)).toDouble();
  return List.unmodifiable([
    for (var k = 0; k < ps.length; k++) k == i ? ps[k].copyWith(t: at, v: v.clamp(0.0, 1.0)) : ps[k],
  ]);
}

List<AutoPoint> _with(List<AutoPoint> ps, int i, AutoPoint Function(AutoPoint) f) =>
    List.unmodifiable([for (var k = 0; k < ps.length; k++) k == i ? f(ps[k]) : ps[k]]);

List<AutoPoint> setTension(List<AutoPoint> ps, int i, double tension) =>
    _with(ps, i, (p) => p.copyWith(tension: tension.clamp(-1.0, 1.0)));

List<AutoPoint> setType(List<AutoPoint> ps, int i, CurveType type) =>
    _with(ps, i, (p) => p.copyWith(type: type));

List<AutoPoint> setValue(List<AutoPoint> ps, int i, double v) =>
    _with(ps, i, (p) => p.copyWith(v: v.clamp(0.0, 1.0)));

/// Null when only 2 points are left (an automation keeps at least 2).
List<AutoPoint>? deletePoint(List<AutoPoint> ps, int i) =>
    ps.length <= 2 ? null : List.unmodifiable([for (var k = 0; k < ps.length; k++) if (k != i) ps[k]]);

List<EngineAutoPoint> enginePoints(List<AutoPoint> ps) => [
      for (final p in ps) (ticks: p.t, value: p.v, tension: p.tension, type: p.type.index),
    ];

/// `Parâmetro (dono)`, e.g. "Volume (Kick)".
String automationName(String param, String owner) => '$param ($owner)';

/// Name an automation of a Mixer control of an insert starts with, from the
/// names of the inserts; null for other targets.
String? insertAutoName(AutoTarget t, String Function(int insert) nameOf) => switch (t.kind) {
      kAutoInsertVolume => automationName('Volume', nameOf(t.a)),
      kAutoInsertPan => automationName('Pan', nameOf(t.a)),
      kAutoSendLevel => automationName('Envio', '${nameOf(t.a)} → ${nameOf(t.b)}'),
      _ => null,
    };

/// What [Automations.takeWhere] removed (restored by [Automations.restore]).
/// With a [link] it is a controller link, with [moved] a control moved in the
/// recording that runs: only the model's target counts.
typedef TakenAutomation = ({
  AutomationModel model,
  int index,
  List<ClipModel> clips,
  ControllerLink? link,
  RecordedControl? moved,
});

/// Automations (FL automation clips' data). `apply*` change state and engine
/// directly; the others are recorded in [historyProvider].
class Automations extends Notifier<List<AutomationModel>> {
  EngineApi get _engine => ref.read(engineProvider);
  History get _history => ref.read(historyProvider.notifier);
  ProjectState get _project => ref.read(projectProvider.notifier);

  /// Set by the Channel Rack: current id of a channel recorded as `id`, or
  /// null when it is gone.
  int? Function(int id)? liveChannel;

  /// Set by the Channel Rack: channel `id` is an instrument this version does
  /// not have, silent in the engine.
  bool Function(int id)? unknownInstrument;

  final _engineIds = <int, int>{};
  int _nextId = 1;

  /// Automation the Playlist's draw tool paints (last clicked automation clip);
  /// null = the current pattern.
  int? paintSource;

  @override
  List<AutomationModel> build() {
    _engineIds.clear();
    _nextId = 1;
    ref.listen(patternsProvider.select((p) => p.current), (_, _) => paintSource = null);
    return const [];
  }

  AutomationModel? byId(int id) {
    for (final a in state) {
      if (a.id == id) return a;
    }
    return null;
  }

  int? engineIdOrNull(int id) => _engineIds[id];

  /// Whether some automation drives [t].
  bool isAutomated(AutoTarget t) => state.any((a) => a.target == t);

  int get nextId => _nextId;

  /// The tempo clip in charge at [tick]: playing there or, ended, holding its
  /// last value. Null: the project BPM.
  ClipModel? tempoClipAt(int tick) =>
      tempoClipsOf(state, _project.allClips).where((c) => c.ticks!.start <= tick).lastOrNull;

  /// The value (0..1) tempo clip [c] ends on and then holds; null: the project BPM's.
  double tempoHeldBy(ClipModel? c) => c == null
      ? tempoNorm(ref.read(projectProvider).bpm)
      : evalPoints(byId(c.automation)!.points, (c.ticks!.offset + c.ticks!.length).toDouble());

  /// Editor range of [id] in ticks: its length, or the furthest clip end
  /// (offset + length) when a clip was resized past it.
  int rangeOf(int id) {
    var r = byId(id)?.length ?? kAutoDefaultTicks;
    for (final c in _project.automationClips(id)) {
      r = math.max(r, c.ticks!.offset + c.ticks!.length);
    }
    return r;
  }

  /// New clip length: 4 bars, or the current pattern if longer.
  int get defaultLength => math.max(
      kAutoDefaultTicks, ref.read(patternsProvider).currentPattern.length * kPatternStepTicks);

  /// Playhead position floored to its bar, in ticks.
  int get playheadBar => _project.ticksOf(ref.read(projectProvider).positionFrames) ~/ kBarTicks * kBarTicks;

  /// First lane whose clips leave [start, end) ticks free.
  int freeLane(int start, int end) {
    final tracks = ref.read(projectProvider).tracks;
    final a = _project.tickFrames(start), b = _project.tickFrames(end);
    for (var i = 0; i < tracks.length; i++) {
      if (tracks[i].locked) continue;
      if (!tracks[i].clips.any((c) => c.info.startFrame < b && _project.clipEnd(c) > a)) return i;
    }
    return tracks.length;
  }

  // ---- direct edits ----

  /// Creates [saved] in the engine (channel targets follow aliases); false
  /// when the target is gone or the engine refuses.
  bool applyCreate(AutomationModel saved, {int? index}) {
    var m = saved;
    if (m.target.onChannel && liveChannel != null) {
      final ch = liveChannel!(m.target.a);
      if (ch == null) return false;
      m = m.copyWith(target: m.target.withA(ch));
    }
    final t = m.target;
    // The silent channel of an unknown instrument lacks most params: there the
    // engine moves its pan, which nobody hears, and the model keeps the target.
    final standIn = t.onChannel && t.kind > kAutoChannelPan && (unknownInstrument?.call(t.a) ?? false);
    final e = standIn
        ? _engine.automationCreate(kAutoChannelPan, t.a, 0, 0)
        : _engine.automationCreate(t.kind, t.a, t.b, t.c);
    if (e < 0) return false;
    if (!_engine.automationSetPoints(e, enginePoints(m.points))) {
      _engine.automationDelete(e);
      return false;
    }
    _engineIds[m.id] = e;
    if (m.id >= _nextId) _nextId = m.id + 1;
    final list = [...state];
    list.insert((index ?? list.length).clamp(0, list.length), m);
    state = List.unmodifiable(list);
    _project.syncTempo();
    return true;
  }

  /// Deletes automation [id] and its clips; returns what was removed.
  TakenAutomation? applyDelete(int id) {
    final i = state.indexWhere((a) => a.id == id);
    if (i < 0) return null;
    final m = state[i];
    final clips = _project.dropAutomationClips(id);
    final e = _engineIds.remove(id);
    if (e != null) _engine.automationDelete(e);
    state = List.unmodifiable([for (final a in state) if (a.id != id) a]);
    if (paintSource == id) paintSource = null;
    _project.syncTempo();
    return (model: m, index: i, clips: clips, link: null, moved: null);
  }

  bool applyPoints(int id, List<AutoPoint> points) {
    final m = byId(id);
    final e = _engineIds[id];
    if (m == null || e == null || points.length < 2) return false;
    final sorted = sortedPoints(points);
    if (!_engine.automationSetPoints(e, enginePoints(sorted))) return false;
    state = List.unmodifiable([for (final a in state) a.id == id ? a.copyWith(points: sorted) : a]);
    _project.syncTempo();
    return true;
  }

  ControllerLinks get _links => ref.read(controllerLinksProvider.notifier);

  static TakenAutomation _taken(AutoTarget t, {ControllerLink? link, RecordedControl? moved}) => (
        model: AutomationModel(id: 0, name: '', target: t, points: const []),
        index: 0,
        clips: const [],
        link: link,
        moved: moved,
      );

  /// Takes the controls matching [test] out of the recordings with no step yet.
  List<RecordedControl> _takeMoved(bool Function(AutoTarget t) test) =>
      [for (final c in _history.captures) ...(c as RecordedControls).takeOut(test)];

  /// Removes every automation whose target matches [test] (and its clips), the
  /// controller links of such targets and the moves recorded of them.
  List<TakenAutomation> takeWhere(bool Function(AutoTarget t) test) => [
        for (final a in [...state])
          if (test(a.target)) ?applyDelete(a.id),
        for (final l in _links.take(test)) _taken(l.target, link: l),
        for (final m in _takeMoved(test)) _taken(m.id as AutoTarget, moved: m),
      ];

  /// Gives the automations with these ids new names.
  void applyNames(Map<int, String> names) {
    if (names.isEmpty) return;
    state = [for (final a in state) names.containsKey(a.id) ? a.copyWith(name: names[a.id]) : a];
  }

  /// Re-creates what [takeWhere] removed (channel targets follow aliases). Of
  /// the automations the last out is the first in: each gets its place back.
  void restore(List<TakenAutomation> taken) {
    bool other(TakenAutomation x) => x.link != null || x.moved != null;
    for (final x in [...taken.reversed.where((x) => !other(x)), ...taken.where(other)]) {
      if (x.link case final l?) {
        _links.restore(l.at(x.model.target));
        continue;
      }
      if (x.moved case final m?) {
        final t = x.model.target;
        final a = t.onChannel ? liveChannel?.call(t.a) ?? t.a : t.a;
        m.putBack(t.withA(a));
        continue;
      }
      if (!applyCreate(x.model, index: x.index)) continue;
      final e = _engineIds[x.model.id]!;
      for (final c in x.clips) {
        final nid = _project.addAutomationClip(c.info.trackId, x.model.id, e, c.ticks!, muted: c.muted);
        if (nid > 0) _project.alias(c.info.id, nid);
      }
    }
  }

  /// Effect slot [from] of insert [insert] moved to [to] (the ones between
  /// shifted by one): every fx automation on a moved slot follows it. The
  /// engine has no retarget, so each is re-created (app id and clips kept,
  /// clip ids aliased).
  void applyFxMove(int insert, int from, int to) {
    int map(int k) => k == from
        ? to
        : (from < to && k > from && k <= to)
            ? k - 1
            : (to < from && k >= to && k < from)
                ? k + 1
                : k;
    for (final a in [...state]) {
      final t = a.target;
      if (t.kind != kAutoFxParam || t.a != insert || map(t.b) == t.b) continue;
      final i = state.indexOf(a);
      final taken = applyDelete(a.id);
      if (taken == null) continue;
      restore([
        (
          model: a.copyWith(target: AutoTarget(t.kind, t.a, map(t.b), t.c)),
          index: i,
          clips: taken.clips,
          link: null,
          moved: null,
        ),
      ]);
    }
    final moved = _links.take((t) => t.kind == kAutoFxParam && t.a == insert && map(t.b) != t.b);
    for (final l in moved) {
      _links.restore(l.at(AutoTarget(l.target.kind, l.target.a, map(l.target.b), l.target.c)));
    }
    for (final m in _takeMoved((t) => t.kind == kAutoFxParam && t.a == insert && map(t.b) != t.b)) {
      final t = m.id as AutoTarget;
      m.putBack(AutoTarget(t.kind, t.a, map(t.b), t.c));
    }
  }

  /// Deletes every automation and controller link (new/opened project).
  void reset() {
    _links.reset();
    for (final e in _engineIds.values) {
      _engine.automationDelete(e);
    }
    _engineIds.clear();
    _nextId = 1;
    paintSource = null;
    state = const [];
  }

  /// Replays [doc]'s automations (after channels and mixer). [channelIds]
  /// maps document channel ids to the new ones. Clips come with the
  /// playlist's [ProjectState.loadPatternClips].
  void loadFrom(ProjectDocument doc, Map<int, int> channelIds) {
    _links.loadFrom(doc, channelIds);
    for (final d in doc.automations) {
      var t = AutoTarget(d.kind, d.a, d.b, d.c);
      if (t.onChannel) {
        final ch = channelIds[d.a];
        if (ch == null) continue;
        t = t.withA(ch);
      }
      if (byId(d.id) != null || d.points.length < 2) continue;
      final saved = liveChannel;
      liveChannel = null; // already mapped
      try {
        applyCreate(AutomationModel(
          id: d.id,
          name: d.name,
          target: t,
          length: d.length,
          points: sortedPoints([
            for (final p in d.points)
              AutoPoint(p.t, p.v.clamp(0.0, 1.0),
                  tension: p.tension.clamp(-1.0, 1.0),
                  type: CurveType.values[p.type.clamp(0, CurveType.values.length - 1)]),
          ]),
        ));
      } finally {
        liveChannel = saved;
      }
    }
  }

  // ---- undoable edits ----

  /// "Criar clipe de automação": a flat automation of [target] at [value01]
  /// on the first free track at the playhead bar; returns the clip id.
  int? createClip(AutoTarget target, String name, double value01) {
    final cmd = CreateAutomationClipCommand(this, target, name, value01.clamp(0.0, 1.0));
    if (!_history.run(cmd)) {
      ref.read(hintProvider.notifier).show('Não foi possível automatizar este parâmetro');
      return null;
    }
    return cmd.made(_project);
  }

  /// "Automatizar tempo": a flat tempo automation clip at the project BPM.
  int? createTempoClip() {
    final id = createClip(const AutoTarget(kAutoTempo), 'Tempo', tempoNorm(ref.read(projectProvider).bpm));
    if (id != null) {
      ref.read(hintProvider.notifier).show(
          'Tempo automatizado (10–522 BPM). Áudio esticado usa o tempo do início de cada clipe.');
    }
    return id;
  }

  /// Replaces [id]'s points (one undo step).
  bool setPoints(int id, List<AutoPoint> points, {String label = 'Edit automation'}) {
    final m = byId(id);
    if (m == null || points.length < 2) return false;
    final to = sortedPoints(points);
    if (_samePoints(m.points, to)) return false;
    return _history.run(_PointsCommand(this, id, m.points, to, label));
  }

  /// The same, as part of a larger step.
  EditCommand pointsCommand(int id, List<AutoPoint> points, String label) =>
      _PointsCommand(this, id, byId(id)!.points, points, label);

  /// Automations as they are now (for commands).
  List<AutomationModel> get model => state;

  /// Paints a clip of automation [id] on [lane] at [startFrame].
  bool paintClip(int lane, int id, int startFrame) =>
      _history.run(PaintAutomationClipCommand(this, lane, id, startFrame));

  static bool _samePoints(List<AutoPoint> a, List<AutoPoint> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

final automationsProvider =
    NotifierProvider<Automations, List<AutomationModel>>(Automations.new);

class _PointsCommand implements EditCommand {
  _PointsCommand(this.autos, this.id, this.from, this.to, this.label);
  final Automations autos;
  final int id;
  final List<AutoPoint> from, to;
  @override
  final String label;

  @override
  bool apply(ProjectState s) => autos.applyPoints(id, to);

  @override
  void revert(ProjectState s) => autos.applyPoints(id, from);
}

class CreateAutomationClipCommand implements EditCommand {
  /// [at]: where (default: a new clip's length at the playhead's bar).
  CreateAutomationClipCommand(this.autos, this.target, this.name, this.value, {PatternTicks? at, this.points}) : _ticks = at;

  /// Its curve (default: flat at [value]).
  final List<AutoPoint>? points;
  final Automations autos;
  final AutoTarget target;
  final String name;
  final double value;
  AutomationModel? _model;
  int? _made, _lane;
  PatternTicks? _ticks;

  int? made(ProjectState s) => _made == null ? null : s.resolve(_made!);

  @override
  bool apply(ProjectState s) {
    if (_model == null) {
      final (:start, length: len, offset: _) =
          _ticks ??= (start: autos.playheadBar, length: autos.defaultLength, offset: 0);
      _lane = autos.freeLane(start, start + len);
      _model = AutomationModel(
        id: autos.nextId,
        name: name,
        target: target,
        length: len,
        points: points ?? [AutoPoint(0, value), AutoPoint(len.toDouble(), value)],
      );
    }
    final m = _model!;
    if (!autos.applyCreate(m)) return false;
    final track = s.ensureTrack(_lane!);
    final id = s.addAutomationClip(track, m.id, autos.engineIdOrNull(m.id)!, _ticks!);
    if (id < 0) {
      autos.applyDelete(m.id);
      return false;
    }
    if (_made == null) {
      _made = id;
    } else {
      s.alias(s.resolve(_made!), id);
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    if (_model != null) autos.applyDelete(_model!.id);
  }

  @override
  String get label => 'Create automation clip';
}

/// Deletes automation [id] with its clips; undo brings both back.
class DeleteAutomationCommand implements EditCommand {
  DeleteAutomationCommand(this.autos, this.id);
  final Automations autos;
  final int id;
  TakenAutomation? _taken;

  @override
  bool apply(ProjectState s) => (_taken = autos.applyDelete(id)) != null;

  @override
  void revert(ProjectState s) => autos.restore([?_taken]);

  @override
  String get label => 'Delete automation';
}

class PaintAutomationClipCommand implements EditCommand {
  PaintAutomationClipCommand(this.autos, this.lane, this.automation, this.start);
  final Automations autos;
  final int lane, automation, start;
  int? _made, _startT;

  int? made(ProjectState s) => _made == null ? null : s.resolve(_made!);

  @override
  bool apply(ProjectState s) {
    final m = autos.byId(automation);
    final e = autos.engineIdOrNull(automation);
    if (m == null || e == null || start < 0) return false;
    final track = s.ensureTrack(lane);
    _startT ??= s.ticksOf(start);
    final id = s.addAutomationClip(track, automation, e, (start: _startT!, length: m.length, offset: 0));
    if (id < 0) return false;
    if (_made == null) {
      _made = id;
    } else {
      s.alias(s.resolve(_made!), id);
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    if (_made != null) s.deleteClip(s.resolve(_made!));
  }

  @override
  String get label => 'Paint automation clip';
}

/// Wraps [inner] (which removes a target: channel, effect slot) so the
/// automations of the targets matching [test] go with it, in one undo step.
class RemoveWithAutomationCommand implements EditCommand {
  RemoveWithAutomationCommand(this.autos, this.inner, this.test);
  final Automations autos;
  final EditCommand inner;

  /// Evaluated at apply time (resolve channel aliases inside).
  final bool Function(AutoTarget t) test;
  List<TakenAutomation> _taken = const [];

  /// [_taken] is not back yet.
  bool _out = false;

  @override
  bool apply(ProjectState s) {
    final taken = autos.takeWhere(test);
    if (!inner.apply(s)) {
      autos.restore(taken);
      return false;
    }
    _taken = _out ? [..._taken, ...taken] : taken;
    _out = true;
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    await inner.revert(s);
    autos.restore(_taken);
    _out = false;
  }

  @override
  String get label => inner.label;
}

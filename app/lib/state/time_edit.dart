import 'dart:math' as math;

import 'automation.dart';
import 'history.dart';
import 'markers.dart';
import 'project_state.dart';

/// Insert / remove time (Ctrl+Insert / Ctrl+Delete on the ruler selection):
/// clips are cut at the edges with the existing slice / delete / move steps,
/// markers shift or go, and tempo clips move with the rest, so the tempo map
/// follows. Ticks (PPQ 96). Locked tracks are shifted too (arrangement edit).
/// One undo step; the steps are planned on the first apply and replayed.
abstract class _TimeEditCommand implements EditCommand {
  _TimeEditCommand(this._markers);
  final Markers _markers;
  List<EditCommand>? _done;

  /// The last [revert] got down to this one of [_done]: those before are still
  /// applied.
  int _from = 0;

  /// Runs the steps (applying each at once, since later ones depend on the
  /// clips earlier ones made); false when nothing changes.
  bool plan(ProjectState s, bool Function(EditCommand) step);

  /// Where loop edge [tick] goes ([end]: the closing edge). The loop and the
  /// loop-marker pair both follow it, so they never part.
  double moved(double tick, {required bool end});

  /// Where a marker goes; null: it goes away.
  int? movedMarker(int tick);

  /// The markers after the edit; the loop itself is [LoopCommand]'s.
  void _moveMarkers(bool Function(EditCommand) step) {
    final ms = _markers.all, pair = _markers.loopPair;
    final a = pair == null ? 0 : moved(pair.start.toDouble(), end: false).round();
    final b = pair == null ? 0 : moved(pair.end.toDouble(), end: true).round();
    int? to(Marker m) {
      if (pair != null) {
        if (m.type == MarkerType.loopStart && m.tick == pair.start) return b > a ? a : null;
        if (m.type == MarkerType.loopEnd && m.tick == pair.end) return b > a ? b : null;
      }
      return movedMarker(m.tick);
    }

    final next = [for (final m in ms) if (to(m) case final t?) t == m.tick ? m : m.copyWith(tick: t)];
    if (next.length == ms.length && Iterable<int>.generate(ms.length).every((i) => identical(next[i], ms[i]))) return;
    step(MarkersCommand(_markers, ms, next, label, loop: false));
  }

  @override
  bool apply(ProjectState s) {
    if (_done case final parts?) {
      for (; _from < parts.length; _from++) {
        parts[_from].apply(s);
      }
      return true;
    }
    final parts = <EditCommand>[];
    bool step(EditCommand c) {
      if (!c.apply(s)) return false;
      parts.add(c);
      return true;
    }

    s.pollStretch();
    final loop = s.loopTicks; // follows its content
    plan(s, step);
    _moveMarkers(step);
    if (parts.isEmpty) return false;
    if (loop != null) {
      final a = moved(loop.start, end: false), b = moved(loop.end, end: true);
      step(LoopCommand(loop, b > a ? (start: a, end: b) : null));
    }
    _done = parts;
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    final parts = _done ?? const <EditCommand>[];
    for (_from = parts.length; _from > 0;) {
      await parts[--_from].revert(s);
    }
  }

  /// Span of [c] in its own exact unit, ticks or (audio) whole engine frames,
  /// with ticks [from] and [to] in that unit.
  ({int start, int end, int from, int to}) _span(ProjectState s, ClipModel c, int from, int to) {
    final t = c.ticks;
    if (t != null) return (start: t.start, end: t.start + t.length, from: from, to: to);
    final start = s.realStart(c);
    return (
      start: start,
      end: start + c.info.lengthFrames,
      from: s.realOfTick(from),
      to: s.realOfTick(to),
    );
  }

  List<ClipModel> _clips(ProjectState s) => s.allClips;

  /// Slices [id] at [tick]; the right-hand piece's id or null.
  int? _slice(ProjectState s, bool Function(EditCommand) step, int id, int tick) {
    final cmd = SliceClipCommand(id, s.tickFrames(tick), at: tick.toDouble());
    return step(cmd) ? cmd.made(s) : null;
  }

  /// Whether [c] is a tempo clip that another one has cut off by tick [at]:
  /// it plays no more there, and a right-hand piece must not bring it back.
  bool _silenced(ProjectState s, ClipModel c, int at) =>
      !c.muted &&
      s.automations.byId(c.automation)?.target.kind == kAutoTempo &&
      s.automations.tempoClipAt(at)?.info.id != c.info.id;

  /// Moves [id] by the time from tick [from] to tick [to]. Every audio clip
  /// moves by the same whole frames (exact ticks under a tempo map), never by
  /// its rounded tick, so contiguous pieces stay contiguous.
  bool _shift(ProjectState s, bool Function(EditCommand) step, int id, int from, int to) {
    final c = s.clipById(id);
    if (c == null) return false;
    final tr = c.info.trackId, at = c.info.startFrame;
    if (c.ticks case final t?) {
      return step(MoveClipCommand(id, tr, at, tr, s.tickFrames(t.start + to - from)));
    }
    // Back: from the whole frame of one cut to that of the other. Forward: the
    // inserted ticks (the frames there are only known once the tempo moved).
    final d = to < from ? s.wholeFrameTick(to) - s.wholeFrameTick(from) : (to - from).toDouble();
    return step(MoveClipCommand(id, tr, at, tr, at + s.tickFrames(to) - s.tickFrames(from),
        toAt: s.startTick(c) + d));
  }
}

/// Removes ticks [from, to): clips inside go, clips across an edge are cut,
/// later clips and markers move left; markers inside go.
class RemoveTimeCommand extends _TimeEditCommand {
  RemoveTimeCommand(super.markers, this.from, this.to);
  final int from, to;

  @override
  String get label => 'Remove time';

  @override
  double moved(double tick, {required bool end}) =>
      tick <= from ? tick : tick >= to ? tick - (to - from) : from.toDouble();

  @override
  int? movedMarker(int tick) => tick < from ? tick : tick >= to ? tick - (to - from) : null;

  @override
  bool plan(ProjectState s, bool Function(EditCommand) step) {
    if (from < 0 || to <= from) return false;
    final autos = s.automations;
    final ruling = autos.tempoClipAt(to);
    final held = ruling == null || ruling.ticks!.start + ruling.ticks!.length > to
        ? null // plays on after the cut, or the project BPM
        : autos.tempoHeldBy(ruling);
    // Where what is left after the cut ends, in ticks from [to].
    var rest = 0;
    for (final c in _clips(s)) {
      if (s.startTick(c) < to && _silenced(s, c, to)) continue;
      rest = math.max(rest, s.endTick(c).floor() - to);
    }
    final kept = {for (final c in _clips(s)) if (_isKept(autos.byId(c.automation))) c.automation};
    final silenced = {for (final c in _clips(s)) if (_silenced(s, c, to)) c.info.id};
    void back(int id, {int? of}) => silenced.contains(of) ? step(DeleteClipsCommand([id])) : _shift(s, step, id, to, from);
    for (final c in _clips(s)) {
      final id = c.info.id;
      final r = _span(s, c, from, to);
      if (r.end <= r.from) continue;
      if (r.start >= r.to) {
        back(id);
      } else if (r.start >= r.from && r.end <= r.to) {
        step(DeleteClipsCommand([id]));
      } else if (r.start < r.from && r.end > r.to) {
        final mid = _slice(s, step, id, from);
        if (mid == null) continue;
        final right = _slice(s, step, mid, to);
        step(DeleteClipsCommand([mid]));
        if (right != null) back(right, of: id);
      } else if (r.start < r.from) {
        final mid = _slice(s, step, id, from);
        if (mid != null) step(DeleteClipsCommand([mid]));
      } else {
        final right = _slice(s, step, id, to);
        step(DeleteClipsCommand([id]));
        if (right != null) back(right, of: id);
      }
    }
    // Tempo clips of earlier cuts that this one took: nothing else uses them.
    for (final id in kept.difference({for (final c in _clips(s)) c.automation})) {
      step(DeleteAutomationCommand(autos, id));
    }
    if (held != null && rest > 0) _keepTempo(s, step, held, math.min(kBarTicks, rest));
    return true;
  }

  /// The song after the cut ran at [held], the value a tempo clip ended on
  /// before [to]. When the cut took that away, a short flat tempo clip at
  /// [from] brings it back (it holds until the next tempo clip). [length] ends
  /// with the song at the latest, so the clip never makes it longer.
  void _keepTempo(ProjectState s, bool Function(EditCommand) step, double held, int length) {
    final autos = s.automations;
    if ((tempoOf(autos.tempoHeldBy(autos.tempoClipAt(from))) - tempoOf(held)).abs() < 1e-6) return;
    step(CreateAutomationClipCommand(autos, const AutoTarget(kAutoTempo), 'Tempo', held,
        at: (start: from, length: length, offset: 0)));
  }

  /// Whether [a] is as [_keepTempo] makes them: flat and at most a bar long
  /// (the user's own are never that short).
  static bool _isKept(AutomationModel? a) =>
      a != null &&
      a.target.kind == kAutoTempo &&
      a.length <= kBarTicks &&
      a.points.every((p) => p.v == a.points.first.v);
}

/// Inserts [length] ticks at [at]: clips across it are cut, everything from
/// [at] on (clips, markers) moves right.
class InsertTimeCommand extends _TimeEditCommand {
  InsertTimeCommand(super.markers, this.at, this.length);
  final int at, length;

  @override
  String get label => 'Insert time';

  @override
  double moved(double tick, {required bool end}) =>
      tick > at || (tick == at && !end) ? tick + length : tick;

  @override
  int? movedMarker(int tick) => tick >= at ? tick + length : tick;

  @override
  bool plan(ProjectState s, bool Function(EditCommand) step) {
    if (at < 0 || length < 1) return false;
    final later = <int>[];
    final silenced = {for (final c in _clips(s)) if (_silenced(s, c, at)) c.info.id};
    for (final c in _clips(s)) {
      final r = _span(s, c, at, at);
      if (r.start >= r.from) {
        later.add(c.info.id);
      } else if (r.end > r.from) {
        final right = _slice(s, step, c.info.id, at);
        if (right == null) continue;
        silenced.contains(c.info.id) ? step(DeleteClipsCommand([right])) : later.add(right);
      }
    }
    for (final id in later) {
      _shift(s, step, s.resolve(id), at, at + length);
    }
    return true;
  }
}

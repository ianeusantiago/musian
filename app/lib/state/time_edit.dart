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

  /// Runs the steps (applying each at once, since later ones depend on the
  /// clips earlier ones made); false when nothing changes.
  bool plan(ProjectState s, bool Function(EditCommand) step);

  @override
  bool apply(ProjectState s) {
    if (_done case final parts?) {
      for (final p in parts) {
        p.apply(s);
      }
      return true;
    }
    final parts = <EditCommand>[];
    bool step(EditCommand c) {
      if (!c.apply(s)) return false;
      parts.add(c);
      return true;
    }

    plan(s, step);
    if (parts.isEmpty) return false;
    _done = parts;
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    for (final p in (_done ?? const <EditCommand>[]).reversed) {
      await p.revert(s);
    }
  }

  ({int start, int end}) _ticks(ProjectState s, ClipModel c) {
    final t = c.ticks;
    if (t != null) return (start: t.start, end: t.start + t.length);
    return (start: s.ticksOf(c.info.startFrame), end: s.ticksOf(s.clipEnd(c)));
  }

  List<ClipModel> _clips(ProjectState s) => s.allClips;

  /// Slices [id] at [tick]; the right-hand piece's id or null.
  int? _slice(ProjectState s, bool Function(EditCommand) step, int id, int tick) {
    final cmd = SliceClipCommand(id, s.tickFrames(tick));
    return step(cmd) ? cmd.made(s) : null;
  }

  bool _move(ProjectState s, bool Function(EditCommand) step, int id, int toTick) {
    final c = s.clipById(id);
    if (c == null) return false;
    final tr = c.info.trackId;
    return step(MoveClipCommand(id, tr, c.info.startFrame, tr, s.tickFrames(toTick)));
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
  bool plan(ProjectState s, bool Function(EditCommand) step) {
    if (from < 0 || to <= from) return false;
    final len = to - from;
    for (final c in _clips(s)) {
      final id = c.info.id;
      final r = _ticks(s, c);
      if (r.end <= from) continue;
      if (r.start >= to) {
        _move(s, step, id, r.start - len);
      } else if (r.start >= from && r.end <= to) {
        step(DeleteClipsCommand([id]));
      } else if (r.start < from && r.end > to) {
        final mid = _slice(s, step, id, from);
        if (mid == null) continue;
        final right = _slice(s, step, mid, to);
        step(DeleteClipsCommand([mid]));
        if (right != null) _move(s, step, right, from);
      } else if (r.start < from) {
        final mid = _slice(s, step, id, from);
        if (mid != null) step(DeleteClipsCommand([mid]));
      } else {
        final right = _slice(s, step, id, to);
        step(DeleteClipsCommand([id]));
        if (right != null) _move(s, step, right, from);
      }
    }
    final ms = _markers.all;
    final next = [
      for (final m in ms)
        if (m.tick < from) m else if (m.tick >= to) m.copyWith(tick: m.tick - len),
    ];
    if (next.length != ms.length || next.any((m) => m.tick != ms.firstWhere((x) => x.id == m.id).tick)) {
      step(MarkersCommand(_markers, ms, next, label));
    }
    return true;
  }
}

/// Inserts [length] ticks at [at]: clips across it are cut, everything from
/// [at] on (clips, markers) moves right.
class InsertTimeCommand extends _TimeEditCommand {
  InsertTimeCommand(super.markers, this.at, this.length);
  final int at, length;

  @override
  String get label => 'Insert time';

  @override
  bool plan(ProjectState s, bool Function(EditCommand) step) {
    if (at < 0 || length < 1) return false;
    final later = <int>[];
    for (final c in _clips(s)) {
      final r = _ticks(s, c);
      if (r.start >= at) {
        later.add(c.info.id);
      } else if (r.end > at) {
        final right = _slice(s, step, c.info.id, at);
        if (right != null) later.add(right);
      }
    }
    for (final id in later) {
      final c = s.clipById(s.resolve(id));
      if (c != null) _move(s, step, c.info.id, _ticks(s, c).start + length);
    }
    final ms = _markers.all;
    if (ms.any((m) => m.tick >= at)) {
      step(MarkersCommand(
          _markers, ms, [for (final m in ms) m.tick >= at ? m.copyWith(tick: m.tick + length) : m], label));
    }
    return true;
  }
}

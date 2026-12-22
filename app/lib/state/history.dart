import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'project_state.dart';

/// One undoable edit. [apply] returns false when the edit is rejected (it is
/// then not recorded). Clip ids stored in commands are the ids at creation
/// time; resolve them through [ProjectState.resolve] since undo/redo may
/// re-create clips under new ids.
abstract class EditCommand {
  bool apply(ProjectState s);
  FutureOr<void> revert(ProjectState s);
  String get label;
}

/// A command whose [EditCommand.apply] finishes work asynchronously; history
/// waits for [pending] before the next undo.
abstract interface class PendingCommand {
  Future<void>? get pending;
}

const kHistoryLimit = 200;

class HistoryState {
  const HistoryState({this.canUndo = false, this.canRedo = false, this.revision = 0});
  final bool canUndo;
  final bool canRedo;

  /// Bumped by every run/undo/redo (the project file uses it for "dirty").
  final int revision;
}

class History extends Notifier<HistoryState> {
  final _undo = <EditCommand>[];
  final _redo = <EditCommand>[];
  bool _busy = false;

  @override
  HistoryState build() => const HistoryState();

  ProjectState get _s => ref.read(projectProvider.notifier);
  int get depth => _undo.length;

  /// Label of the step [undo] would revert, or null.
  String? get lastLabel => _undo.isEmpty ? null : _undo.last.label;

  void _sync() => state = HistoryState(
      canUndo: _undo.isNotEmpty, canRedo: _redo.isNotEmpty, revision: state.revision + 1);

  /// Forgets every step (new/opened project).
  void reset() {
    _pending = null;
    _undo.clear();
    _redo.clear();
    state = HistoryState(revision: state.revision + 1);
  }

  // One tempo map publish per step.
  bool _apply(EditCommand c) {
    final s = _s..holdTempo();
    try {
      return c.apply(s);
    } finally {
      s.releaseTempo();
    }
  }

  /// Applies [c] and records it; false if rejected.
  bool run(EditCommand c) {
    if (_busy || !_apply(c)) return false;
    _undo.add(c);
    if (_undo.length > kHistoryLimit) _undo.removeAt(0);
    _redo.clear();
    _sync();
    return true;
  }

  /// Set while an uncommitted live edit (a drag) is in progress: takes it back
  /// before undo/redo, so neither mixes with it.
  void Function()? cancelLive;

  /// The newest step was extended in place (one more wheel notch): the project
  /// changed again.
  void amended() => _sync();

  Future<void>? _pending;

  Future<void> undo() async {
    cancelLive?.call();
    final w = _pending;
    if (w != null && !_busy) {
      _busy = true;
      try {
        await w;
      } finally {
        _busy = false;
        if (identical(_pending, w)) _pending = null;
      }
    }
    if (_busy || _undo.isEmpty) return;
    final c = _undo.removeLast();
    _busy = true;
    final s = _s..holdTempo();
    try {
      await c.revert(s);
    } finally {
      s.releaseTempo();
      _busy = false;
    }
    _redo.add(c);
    _sync();
  }

  void redo() {
    cancelLive?.call();
    if (_busy || _redo.isEmpty) return;
    final c = _redo.removeLast();
    if (_apply(c)) _undo.add(c);
    if (c is PendingCommand) _pending = (c as PendingCommand).pending;
    _sync();
  }
}

final historyProvider = NotifierProvider<History, HistoryState>(History.new);

class MoveClipCommand implements EditCommand {
  MoveClipCommand(this.clipId, this.fromTrack, this.fromStart, this.toTrack, this.toStart, {this._toAt});
  final int clipId, fromTrack, fromStart, toTrack, toStart;

  // Audio clips: exact start ticks, used under a tempo map (BPM-proof too).
  double? _fromAt, _toAt;

  // Pattern clips: start ticks, fixed at the first apply (BPM-proof undo).
  int? _fromT, _toT;

  @override
  bool apply(ProjectState s) {
    final id = s.resolve(clipId);
    final c = s.clipById(id);
    final t = c?.ticks;
    if (t != null) {
      _fromT ??= t.start;
      _toT ??= s.ticksOf(toStart);
      return s.setPatternTicks(id, (start: _toT!, length: t.length, offset: t.offset), trackId: toTrack);
    }
    if (c != null) _fromAt ??= s.startTick(c);
    s.moveClip(id, toTrack, toStart, at: _toAt ??= s.tickAt(toStart));
    return true;
  }

  @override
  void revert(ProjectState s) {
    final id = s.resolve(clipId);
    final t = s.clipById(id)?.ticks;
    if (t != null && _fromT != null) {
      s.setPatternTicks(id, (start: _fromT!, length: t.length, offset: t.offset), trackId: fromTrack);
      return;
    }
    s.moveClip(id, fromTrack, fromStart, at: _fromAt);
  }

  @override
  String get label => 'Move clip';
}

typedef ClipRegion = ({int start, int offset, int length});

class TrimClipCommand implements EditCommand {
  /// [measuredOn]: buffer length [from] / [to] were taken on (default: the
  /// clip's when applied).
  TrimClipCommand(this.clipId, this.from, this.to, {int? measuredOn}) : _buffer = measuredOn;
  final int clipId;
  final ClipRegion from, to;

  /// Buffer length the regions were measured on (a stretch swap changes it).
  int? _buffer;

  // Exact start ticks, used under a tempo map.
  double? _fromAt, _toAt;

  bool _set(ProjectState s, ClipRegion r, double? at) => s.trimClip(s.resolve(clipId),
      at: at, newStart: r.start, newOffset: r.offset, newLength: r.length, measuredOn: _buffer);

  PatternTicks? _fromT, _toT;

  @override
  bool apply(ProjectState s) {
    final c = s.clipById(s.resolve(clipId));
    if (c?.ticks case final t?) {
      _fromT ??= t;
      _toT ??= s.ticksOfRegion(to.start, to.offset, to.length);
      return s.setPatternTicks(c!.info.id, _toT!);
    }
    if (c == null) return false;
    _buffer ??= c.bufferFrames;
    _fromAt ??= s.startTick(c);
    _toAt ??= to.start == from.start ? _fromAt : s.tickAt(to.start);
    return _set(s, to, _toAt);
  }

  @override
  void revert(ProjectState s) {
    if (_fromT != null) {
      s.setPatternTicks(s.resolve(clipId), _fromT!);
    } else {
      _set(s, from, _fromAt);
    }
  }

  @override
  String get label => 'Trim clip';
}

class SliceClipCommand implements EditCommand {
  /// [at]: the exact cut tick (default: [atFrame]'s), used under a tempo map.
  SliceClipCommand(this.clipId, this.atFrame, {this._at});
  final int clipId, atFrame;
  int? _made;
  int _origLength = 0;
  double? _at;
  int? _buffer, _atT;
  PatternTicks? _origT;

  /// Current id of the right-hand piece (after the last apply).
  int? made(ProjectState s) => _made == null ? null : s.resolve(_made!);

  @override
  bool apply(ProjectState s) {
    final id = s.resolve(clipId);
    final c = s.clipById(id);
    if (c == null) return false;
    if (c.ticks != null) {
      _atT ??= s.ticksOf(atFrame);
      _origT = c.ticks;
    }
    final made = s.sliceClip(id, atFrame, atTicks: _atT, at: _at ??= s.tickAt(atFrame));
    if (made < 0) return false;
    _origLength = c.info.lengthFrames;
    _buffer = c.bufferFrames;
    if (_made == null) {
      _made = made;
    } else {
      s.alias(s.resolve(_made!), made);
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    s.deleteClip(s.resolve(_made!));
    if (_origT != null) {
      s.setPatternTicks(s.resolve(clipId), _origT!);
    } else {
      s.trimClip(s.resolve(clipId), newLength: _origLength, measuredOn: _buffer);
    }
  }

  @override
  String get label => 'Slice clip';
}

class DeleteClipsCommand implements EditCommand {
  DeleteClipsCommand(this.clipIds);
  final List<int> clipIds;
  final _removed = <int, ClipModel>{};
  final _at = <int, double>{}; // exact start ticks

  @override
  bool apply(ProjectState s) {
    _removed.clear();
    for (final id in clipIds) {
      final m = s.deleteClip(s.resolve(id));
      if (m == null) continue;
      _removed[id] = m;
      _at[id] = s.startTick(m);
    }
    return _removed.isNotEmpty;
  }

  @override
  Future<void> revert(ProjectState s) async {
    for (final e in _removed.entries) {
      final id = await s.restoreClip(e.value, e.value.info.trackId, at: _at[e.key]);
      if (id > 0) s.alias(e.value.info.id, id);
    }
  }

  @override
  String get label => 'Delete clip';
}

class MuteClipCommand implements EditCommand {
  MuteClipCommand(this.clipId, this.muted);
  final int clipId;
  final bool muted;

  @override
  bool apply(ProjectState s) => s.setClipMute(s.resolve(clipId), muted);

  @override
  void revert(ProjectState s) => s.setClipMute(s.resolve(clipId), !muted);

  @override
  String get label => muted ? 'Mute clip' : 'Unmute clip';
}

class DuplicateClipsCommand implements EditCommand {
  DuplicateClipsCommand(this.clipIds, this.deltaFrames);
  final List<int> clipIds;
  final int deltaFrames;
  List<int>? _made;
  int? _deltaT;
  double? _deltaAt;

  /// Current ids of the copies (after the last apply).
  List<int> made(ProjectState s) => [for (final id in _made ?? const <int>[]) s.resolve(id)];

  @override
  bool apply(ProjectState s) {
    _deltaT ??= s.ticksOf(deltaFrames);
    final ids = s.duplicateClips([for (final id in clipIds) s.resolve(id)], deltaFrames,
        deltaTicks: _deltaT, deltaAt: _deltaAt ??= s.tickAt(deltaFrames));
    if (ids.isEmpty) return false;
    if (_made == null) {
      _made = ids;
    } else {
      for (var i = 0; i < ids.length && i < _made!.length; i++) {
        s.alias(s.resolve(_made![i]), ids[i]);
      }
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    for (final id in made(s)) {
      s.deleteClip(id);
    }
  }

  @override
  String get label => 'Duplicate clips';
}

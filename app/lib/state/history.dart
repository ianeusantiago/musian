import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/settings.dart';
import 'hint.dart';
import 'project_state.dart';

/// One undoable edit. [apply] returns false when the edit is rejected (it is
/// then not recorded). Clip ids stored in commands are the ids at creation
/// time; resolve them through [ProjectState.resolve] since undo/redo may
/// re-create clips under new ids.
///
/// [revert] may stop half-way (a load that fails or is given up). [apply] then
/// takes out again what did come back and keeps what is still out, so the next
/// [revert] brings back everything.
abstract class EditCommand {
  bool apply(ProjectState s);
  FutureOr<void> revert(ProjectState s);
  String get label;
}

/// A command whose [EditCommand.apply] finishes work asynchronously; history
/// waits for [pending] before the next undo or redo.
abstract interface class PendingCommand {
  Future<void>? get pending;
}

/// A command that cannot be undone or redone at times. The step stays where it
/// is; [mayStep] tells the user why.
abstract interface class GuardedCommand {
  bool mayStep();
}

/// One control that a [ControlMove] moved: an address equal for the same
/// control (an `AutoTarget` when it has one), its value before, and how to read
/// and set it.
class ControlPart {
  const ControlPart(this.id, {required this.before, required this.read, required this.write});
  final Object id;
  final Object? before;
  final Object? Function() read;
  final bool Function(Object) write;
}

/// A gesture on controls (knobs, faders). During a recording it goes into the
/// step of the recording.
abstract interface class ControlMove implements EditCommand {
  List<ControlPart> get controls;
}

/// Takes the control moves while a recording runs. `below` is the newest undo
/// step at that moment.
abstract interface class ControlCapture {
  bool get hasMoves;
  void absorb(ControlMove m, EditCommand? below);

  /// A control without steps of its own was turned.
  void turned(ControlPart p, EditCommand? below);

  /// Takes back the last moves, if they were made after [below].
  bool undoLast(EditCommand? below);

  /// The controls moved so far, for [changedSince]. A gesture [move] about to
  /// run has already set its controls.
  Object snapshot([ControlMove? move]);

  /// Another step ran since [snapshot]. If it changed controls moved before it,
  /// gives the step of those moves: it belongs under the other one.
  EditCommand? changedSince(Object snapshot, {required bool undo});
}

const kUndoWaitHint = 'Terminando de desfazer ou refazer…';
const kUndoIncompleteHint = 'Parte do áudio não carregou. Para tentar de novo, refaça e desfaça';
const kRedoIncompleteHint = 'Parte do áudio não carregou. Para tentar de novo, desfaça e refaça';

/// An undo or redo with no load finished for this long is given up.
const kUndoStuck = Duration(seconds: 30);

class HistoryState {
  const HistoryState({this.canUndo = false, this.canRedo = false, this.revision = 0});
  final bool canUndo;
  final bool canRedo;

  /// Bumped by every run/undo/redo (the project file uses it for "dirty").
  final int revision;
}

/// An undo or redo whose audio is still loading. Only one at a time.
class _Loading {
  _Loading(this.isUndo);
  final bool isUndo;
  final _done = Completer<void>();
  Future<void> get done => _done.future;

  /// It did all it had to; false too when it was given up.
  bool complete = false;

  /// Its project was replaced: what waited for it has nothing left to do.
  bool gone = false;
}

class History extends Notifier<HistoryState> {
  final _undo = <EditCommand>[];
  final _redo = <EditCommand>[];

  @override
  HistoryState build() {
    ref.onDispose(() => _watch?.cancel());
    ref.listen(settingsProvider.select((s) => s.undoLevels), (_, _) {
      if (!_trim()) return;
      state = HistoryState(
          canUndo: _undo.isNotEmpty || (capture?.hasMoves ?? false), canRedo: _redo.isNotEmpty, revision: state.revision);
    });
    return const HistoryState();
  }

  ProjectState get _s => ref.read(projectProvider.notifier);

  _Loading? _loading;
  void Function(bool complete, {bool gone})? _end;
  Timer? _watch;

  /// An undo or redo is still loading audio: the project is half-way.
  bool get busy => _loading != null;

  /// Waits until no undo or redo is loading. False when one was left
  /// incomplete (its message says so) or its project was replaced.
  Future<bool> settled() async {
    var ok = true;
    final hint = ref.read(hintProvider.notifier);
    for (var l = _loading; l != null; l = _loading) {
      hint.show(kUndoWaitHint, duration: const Duration(minutes: 1));
      await l.done;
      if (!ref.mounted) return false;
      if (ref.read(hintProvider) == kUndoWaitHint) hint.clear();
      ok = ok && l.complete;
    }
    return ok;
  }

  /// Ends the undo or redo in progress: its project is being replaced, and what
  /// it still loads must not reach the next one.
  void abandon() {
    if (!busy) return;
    _s.abandonLoads();
    _end!(false, gone: true);
  }

  /// Counts [work] as [busy] until it ends, fails, is abandoned or hangs, and
  /// then calls [after] at once. Never fails.
  Future<void> _load(Future<void> work, {required bool isUndo, required void Function(_Loading) after}) {
    final l = _loading = _Loading(isUndo);
    final s = _s;
    var seen = s.loadsDone;
    void end(bool complete, {bool gone = false}) {
      if (!identical(_loading, l)) return;
      _watch?.cancel();
      _loading = null;
      if (!complete) _incomplete = true;
      l
        ..complete = complete
        ..gone = gone;
      if (ref.mounted) {
        after(l);
        if (!complete && !gone) ref.read(hintProvider.notifier).show(isUndo ? kUndoIncompleteHint : kRedoIncompleteHint);
      }
      l._done.complete();
    }

    _end = end;
    _watch = Timer.periodic(kUndoStuck, (_) {
      if (s.loadsDone != seen) {
        seen = s.loadsDone;
        return;
      }
      s.abandonLoads();
      end(false);
    });
    work.then((_) => end(true), onError: (_) => end(false));
    return l.done;
  }

  /// Waits for a free turn; false if the project was replaced meanwhile.
  Future<bool> _turn() async {
    for (var l = _loading; l != null; l = _loading) {
      await l.done;
      if (l.gone || !ref.mounted) return false;
    }
    cancelLive?.call();
    return true;
  }

  int get depth => _undo.length;

  /// [c] is the step an undo would revert.
  bool isLast(EditCommand c) => _undo.isNotEmpty && identical(_undo.last, c);

  /// Label of the step [undo] would revert, or null.
  String? get lastLabel => _undo.isEmpty ? null : _undo.last.label;

  /// Labels of every step, oldest first: the first [depth] are done, the rest
  /// can be redone.
  List<String> get labels => [for (final c in _undo) c.label, for (final c in _redo.reversed) c.label];

  int _jump = 0;

  /// Undoes or redoes until [depth] is [target], one step after the other
  /// (each waits for the audio of the one before). Stops at a step that fails
  /// or stays incomplete, when the project is replaced and when another jump
  /// begins.
  Future<void> goTo(int target) async {
    final jump = ++_jump;
    while (busy) {
      if (!await _turn() || jump != _jump) return;
    }
    final goal = target.clamp(0, _undo.length + _redo.length);
    while (ref.mounted && jump == _jump && _undo.length != goal) {
      final back = _undo.length > goal;
      final next = _undo.length + (back ? -1 : 1);
      _incomplete = false;
      await (back ? undo() : redo());
      if (_incomplete || _undo.length != next) return;
    }
  }

  /// The last undo or redo that loaded audio did not get all of it.
  bool _incomplete = false;

  void _sync() => state = HistoryState(
      canUndo: _undo.isNotEmpty || (capture?.hasMoves ?? false), canRedo: _redo.isNotEmpty, revision: state.revision + 1);

  /// Forgets every step (new/opened project).
  void reset() {
    _jump++;
    abandon();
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

  /// Forgets the oldest steps over the limit; true if there were any.
  bool _trim() {
    final over = _undo.length - ref.read(settingsProvider).undoLevels;
    if (over > 0) _undo.removeRange(0, over);
    return over > 0;
  }

  /// Applies [c] and records it; false if rejected, as everything is while an
  /// undo is loading.
  bool run(EditCommand c) {
    if (_loading?.isUndo ?? false) {
      ref.read(hintProvider.notifier).show(kUndoWaitHint);
      return false;
    }
    closeTurn();
    final cap = capture;
    if (cap != null && c is ControlMove) {
      if (!_apply(c)) return false;
      cap.absorb(c, _undo.lastOrNull);
    } else {
      final seen = _seen(c is ControlMove ? c : null);
      if (!_apply(c)) return false;
      for (final (cap, was) in seen) {
        if (cap.changedSince(was, undo: false) case final moves?) _undo.add(moves);
      }
      _undo.add(c);
      _trim();
    }
    _redo.clear();
    _sync();
    return true;
  }

  /// [run] for an edit that is already in the project (added after a load): an
  /// undo still loading is waited for, not a reason to leave it without a step.
  Future<bool> runLater(EditCommand c) async {
    for (var l = _loading; l != null && l.isUndo; l = _loading) {
      await l.done;
      if (l.gone || !ref.mounted) return false;
    }
    return run(c);
  }

  /// Set while an uncommitted live edit (a drag) is in progress: takes it back
  /// before undo/redo, so neither mixes with it.
  void Function()? cancelLive;

  /// Set while a controller turns a control: makes that a step. Called before
  /// anything else happens in the history.
  void Function()? openTurn;

  void closeTurn() {
    final f = openTurn;
    openTurn = null;
    f?.call();
  }

  /// Set while a recording runs.
  ControlCapture? capture;

  /// Of recordings that ended and have no step yet, oldest first: they take no
  /// more moves.
  var ended = <ControlCapture>[];

  /// The recording that runs is over: what moves now has its own step.
  void endCapture() {
    final c = capture;
    if (c == null) return;
    capture = null;
    ended.add(c);
    if (c.hasMoves) _sync();
  }

  List<ControlCapture> get captures => [...ended, ?capture];

  List<(ControlCapture, Object)> _seen([ControlMove? move]) => [for (final c in captures) (c, c.snapshot(move))];

  void _stepped(List<(ControlCapture, Object)> seen) {
    for (final (c, was) in seen) {
      if (captures.contains(c)) c.changedSince(was, undo: true);
    }
  }

  /// A control without steps of its own was turned by the user.
  void turned(ControlPart p) {
    if (capture case final c?) {
      c.turned(p, _undo.lastOrNull);
      _redo.clear();
      _sync();
    }
  }

  /// The newest step was extended in place (one more wheel notch): the project
  /// changed again.
  void amended() => _sync();

  bool _mayStep(EditCommand c) => c is! GuardedCommand || (c as GuardedCommand).mayStep();

  Future<void> undo() async {
    closeTurn();
    cancelLive?.call();
    if (busy && !await _turn()) return;
    if (capture?.undoLast(_undo.lastOrNull) ?? false) return _sync();
    if (_undo.isEmpty || !_mayStep(_undo.last)) return;
    final c = _undo.removeLast();
    final s = _s..holdTempo();
    final seen = _seen();
    void after([_Loading? l]) {
      _stepped(seen);
      s.releaseTempo();
      if (l?.gone ?? false) return;
      _redo.add(c);
      _sync();
    }

    final FutureOr<void> work;
    try {
      work = c.revert(s);
    } catch (_) {
      after();
      rethrow;
    }
    if (work is! Future<void>) return after();
    await _load(work, isUndo: true, after: after);
  }

  Future<void> redo() async {
    closeTurn();
    cancelLive?.call();
    if (busy && !await _turn()) return;
    if (_redo.isEmpty || !_mayStep(_redo.last)) return;
    final c = _redo.removeLast();
    final seen = _seen();
    final ok = _apply(c);
    _stepped(seen);
    if (ok) _undo.add(c);
    _sync();
    if (!ok || c is! PendingCommand) return;
    if ((c as PendingCommand).pending case final work?) {
      await _load(work, isUndo: false, after: (_) {});
    }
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

  /// What is out of the project now, by the id in [clipIds].
  final _removed = <int, ClipModel>{};
  final _at = <int, double>{}; // exact start ticks

  @override
  bool apply(ProjectState s) {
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
    for (final e in _removed.entries.toList()) {
      final id = await s.restoreClip(e.value, e.value.info.trackId, at: _at[e.key]);
      if (id <= 0) continue;
      s.alias(e.value.info.id, id);
      _removed.remove(e.key);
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

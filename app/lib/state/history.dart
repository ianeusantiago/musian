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

  void _sync() => state = HistoryState(
      canUndo: _undo.isNotEmpty, canRedo: _redo.isNotEmpty, revision: state.revision + 1);

  /// Forgets every step (new/opened project).
  void reset() {
    _undo.clear();
    _redo.clear();
    state = HistoryState(revision: state.revision + 1);
  }

  /// Applies [c] and records it; false if rejected.
  bool run(EditCommand c) {
    if (_busy || !c.apply(_s)) return false;
    _undo.add(c);
    if (_undo.length > kHistoryLimit) _undo.removeAt(0);
    _redo.clear();
    _sync();
    return true;
  }

  Future<void> undo() async {
    if (_busy || _undo.isEmpty) return;
    final c = _undo.removeLast();
    _busy = true;
    try {
      await c.revert(_s);
    } finally {
      _busy = false;
    }
    _redo.add(c);
    _sync();
  }

  void redo() {
    if (_busy || _redo.isEmpty) return;
    final c = _redo.removeLast();
    if (c.apply(_s)) _undo.add(c);
    _sync();
  }
}

final historyProvider = NotifierProvider<History, HistoryState>(History.new);

class MoveClipCommand implements EditCommand {
  MoveClipCommand(this.clipId, this.fromTrack, this.fromStart, this.toTrack, this.toStart);
  final int clipId, fromTrack, fromStart, toTrack, toStart;

  @override
  bool apply(ProjectState s) {
    s.moveClip(s.resolve(clipId), toTrack, toStart);
    return true;
  }

  @override
  void revert(ProjectState s) => s.moveClip(s.resolve(clipId), fromTrack, fromStart);

  @override
  String get label => 'Move clip';
}

typedef ClipRegion = ({int start, int offset, int length});

class TrimClipCommand implements EditCommand {
  TrimClipCommand(this.clipId, this.from, this.to);
  final int clipId;
  final ClipRegion from, to;

  /// Buffer length the regions were measured on (a stretch swap changes it).
  int? _buffer;

  bool _set(ProjectState s, ClipRegion r) => s.trimClip(s.resolve(clipId),
      newStart: r.start, newOffset: r.offset, newLength: r.length, measuredOn: _buffer);

  @override
  bool apply(ProjectState s) {
    _buffer ??= s.clipById(s.resolve(clipId))?.bufferFrames;
    return _set(s, to);
  }

  @override
  void revert(ProjectState s) => _set(s, from);

  @override
  String get label => 'Trim clip';
}

class SliceClipCommand implements EditCommand {
  SliceClipCommand(this.clipId, this.atFrame);
  final int clipId, atFrame;
  int? _made;
  int _origLength = 0;
  int? _buffer;

  @override
  bool apply(ProjectState s) {
    final id = s.resolve(clipId);
    final c = s.clipById(id);
    if (c == null) return false;
    final made = s.sliceClip(id, atFrame);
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
    s.trimClip(s.resolve(clipId), newLength: _origLength, measuredOn: _buffer);
  }

  @override
  String get label => 'Slice clip';
}

class DeleteClipsCommand implements EditCommand {
  DeleteClipsCommand(this.clipIds);
  final List<int> clipIds;
  final _removed = <int, ClipModel>{};

  @override
  bool apply(ProjectState s) {
    _removed.clear();
    for (final id in clipIds) {
      final m = s.deleteClip(s.resolve(id));
      if (m != null) _removed[id] = m;
    }
    return _removed.isNotEmpty;
  }

  @override
  Future<void> revert(ProjectState s) async {
    for (final e in _removed.entries) {
      final id = await s.restoreClip(e.value, e.value.info.trackId);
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

  /// Current ids of the copies (after the last apply).
  List<int> made(ProjectState s) => [for (final id in _made ?? const <int>[]) s.resolve(id)];

  @override
  bool apply(ProjectState s) {
    final ids = s.duplicateClips([for (final id in clipIds) s.resolve(id)], deltaFrames);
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

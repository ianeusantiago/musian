import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import 'history.dart';
import 'notes.dart';
import 'project_state.dart';

const kRackSteps = 16;
const kChannelDefaultVolume = 0.78;
const kChannelMaxVolume = 1.25;

/// One Channel Rack row (a sampler channel in the engine).
class ChannelModel {
  const ChannelModel({
    required this.id,
    required this.name,
    required this.path,
    this.volume = kChannelDefaultVolume,
    this.pan = 0,
    this.mute = false,
    this.solo = false,
    this.steps = const [],
    this.notes = const [],
    this.insert = 0,
  });

  final int id;
  final String name;
  final String path;
  final double volume;
  final double pan;
  final bool mute;
  final bool solo;
  final List<bool> steps;

  /// Piano-roll notes, sorted by start (see [sortedNotes]).
  final List<NoteModel> notes;

  /// Mixer insert it feeds (0 = Master).
  final int insert;

  ChannelModel copyWith({
    String? name,
    double? volume,
    double? pan,
    bool? mute,
    bool? solo,
    List<bool>? steps,
    List<NoteModel>? notes,
    int? insert,
  }) =>
      ChannelModel(
        id: id,
        name: name ?? this.name,
        path: path,
        volume: volume ?? this.volume,
        pan: pan ?? this.pan,
        mute: mute ?? this.mute,
        solo: solo ?? this.solo,
        steps: steps ?? this.steps,
        notes: notes ?? this.notes,
        insert: insert ?? this.insert,
      );
}

String _baseName(String path) {
  final file = path.split(RegExp(r'[\\/]')).last;
  final dot = file.lastIndexOf('.');
  return dot > 0 ? file.substring(0, dot) : file;
}

/// Channel Rack state. The public edit methods (steps, mute, solo, volume,
/// pan, rename, remove) are recorded in [historyProvider]; the `apply*`
/// methods change the state and the engine directly (used by commands and
/// live drags). Undoing a delete re-adds the channel under a new engine id;
/// [resolve] maps ids recorded by older commands to the current one.
class ChannelRack extends Notifier<List<ChannelModel>> {
  EngineApi get _engine => ref.read(engineProvider);
  History get _history => ref.read(historyProvider.notifier);

  final _alias = <int, int>{};

  @override
  List<ChannelModel> build() => const [];

  /// Current id of a channel recorded as [id] (follows delete/undo re-adds).
  int resolve(int id) {
    var x = id;
    for (var n = 0; n < 64 && _alias.containsKey(x); n++) {
      x = _alias[x]!;
    }
    return x;
  }

  ChannelModel? byId(int id) {
    for (final c in state) {
      if (c.id == id) return c;
    }
    return null;
  }

  void _update(int id, ChannelModel Function(ChannelModel) f) =>
      state = [for (final c in state) c.id == id ? f(c) : c];

  /// Decodes [path] into a new channel. Throws [MusianLoadException].
  Future<int> add(String path) async {
    final id = await _engine.addChannel(path);
    final bpm = bpmFromFileName(path);
    if (bpm != null) _engine.setOriginalBpm(id, isChannel: true, bpm: bpm);
    final ch = ChannelModel(
      id: id,
      name: _baseName(path),
      path: path,
      steps: List.filled(kRackSteps, false),
    );
    _engine.setChannelVolume(id, ch.volume);
    state = [...state, ch];
    ref.read(selectedChannelProvider.notifier).selectIfNone(id);
    return id;
  }

  /// Picks an audio file and adds it; false if cancelled.
  Future<bool> addFromPicker() async {
    final path = await ref.read(audioPickerProvider)();
    if (path == null) return false;
    await add(path);
    return true;
  }

  /// Removes the channel (undoable).
  bool remove(int id) => _history.run(_RemoveCommand(this, id));

  /// Renames the channel (undoable).
  bool rename(int id, String name) {
    final c = byId(id);
    if (c == null || c.name == name) return false;
    return _history.run(_ValueCommand<String>('Rename channel', c.name, name,
        (x) => applyRename(id, x)));
  }

  bool applyRename(int id, String name) {
    final r = resolve(id);
    if (byId(r) == null) return false;
    _update(r, (c) => c.copyWith(name: name));
    return true;
  }

  /// Removes [id] from the rack and engine; returns the model and its index.
  (ChannelModel, int)? applyRemove(int id) {
    final idx = state.indexWhere((c) => c.id == id);
    if (idx < 0) return null;
    final m = state[idx];
    _engine.removeChannel(id);
    state = [for (final c in state) if (c.id != id) c];
    return (m, idx);
  }

  /// Re-adds a removed channel at [index] with its settings; returns its new id.
  Future<int> restore(ChannelModel m, int index) async {
    final id = await _engine.addChannel(m.path);
    final bpm = bpmFromFileName(m.path);
    if (bpm != null) _engine.setOriginalBpm(id, isChannel: true, bpm: bpm);
    _engine.setChannelVolume(id, m.volume);
    if (m.pan != 0) _engine.setChannelPan(id, m.pan);
    if (m.mute) _engine.setChannelMute(id, true);
    if (m.solo) _engine.setChannelSolo(id, true);
    for (var i = 0; i < m.steps.length; i++) {
      if (m.steps[i]) _engine.setStep(id, i, true);
    }
    if (m.notes.isNotEmpty) _engine.setChannelNotes(id, _engineNotes(m.notes));
    if (m.insert != 0) _engine.routeChannel(id, m.insert);
    final ch = ChannelModel(
        id: id, name: m.name, path: m.path, volume: m.volume, pan: m.pan,
        mute: m.mute, solo: m.solo, steps: m.steps, notes: m.notes, insert: m.insert);
    final list = [...state];
    list.insert(index.clamp(0, list.length), ch);
    state = list;
    if (id != m.id) _alias[m.id] = id;
    return id;
  }

  /// Removes every channel from the rack and the engine.
  void reset() {
    for (final c in state) {
      _engine.removeChannel(c.id);
    }
    _alias.clear();
    state = const [];
    ref.read(selectedChannelProvider.notifier).select(null);
  }

  /// Adds [doc]'s channels (call after [reset]); [samples] maps sample keys
  /// to files. Returns the file names that could not be loaded (skipped).
  Future<List<String>> loadFrom(ProjectDocument doc, Map<String, String> samples) async {
    final failed = <String>[];
    // Each channel enters the state as soon as the engine has it, so a throw
    // part-way leaves nothing [reset] cannot remove.
    for (final d in doc.channels) {
      final path = samples[d.sample];
      if (path == null) continue;
      final int id;
      try {
        id = await _engine.addChannel(path);
      } on MusianLoadException {
        failed.add(path.split(RegExp(r'[\\/]')).last);
        continue;
      }
      final notes = sortedNotes([
        for (final n in d.notes)
          NoteModel(
              id: newNoteId(),
              start: n.start,
              length: n.length,
              pitch: n.pitch,
              velocity: n.velocity,
              muted: n.muted),
      ]);
      state = [
        ...state,
        ChannelModel(
          id: id,
          name: d.name,
          path: path,
          volume: d.volume,
          pan: d.pan,
          mute: d.mute,
          solo: d.solo,
          steps: List.unmodifiable(d.steps),
          notes: notes,
          insert: d.insert,
        ),
      ];
      if (d.originalBpm > 0) _engine.setOriginalBpm(id, isChannel: true, bpm: d.originalBpm);
      _engine.setChannelVolume(id, d.volume);
      if (d.pan != 0) _engine.setChannelPan(id, d.pan);
      if (d.mute) _engine.setChannelMute(id, true);
      if (d.solo) _engine.setChannelSolo(id, true);
      for (var i = 0; i < d.steps.length; i++) {
        if (d.steps[i]) _engine.setStep(id, i, true);
      }
      if (notes.isNotEmpty) _engine.setChannelNotes(id, _engineNotes(notes));
      _engine.routeChannel(id, d.insert);
    }
    if (state.isNotEmpty) ref.read(selectedChannelProvider.notifier).select(state.first.id);
    return failed;
  }

  void preview(int id) => _engine.previewChannel(id);

  // ---- direct (non-recorded) edits ----

  /// Sets the whole step list, sending only changed steps to the engine.
  bool applySteps(int rawId, List<bool> steps) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c == null) return false;
    for (var i = 0; i < steps.length && i < c.steps.length; i++) {
      if (steps[i] != c.steps[i]) _engine.setStep(id, i, steps[i]);
    }
    _update(id, (c) => c.copyWith(steps: List.unmodifiable(steps)));
    return true;
  }

  static List<EngineNote> _engineNotes(List<NoteModel> notes) => [
        for (final n in notes)
          (start: n.start, length: n.length, pitch: n.pitch, velocity: n.velocity, muted: n.muted),
      ];

  /// Replaces the channel's notes in the model and the engine.
  bool applyNotes(int rawId, List<NoteModel> notes) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    final sorted = sortedNotes(notes);
    if (!_engine.setChannelNotes(id, _engineNotes(sorted))) return false;
    _update(id, (c) => c.copyWith(notes: sorted));
    return true;
  }

  bool applyVolume(int rawId, double v) {
    final id = resolve(rawId);
    if (!v.isFinite || byId(id) == null) return false;
    final x = v.clamp(0.0, kChannelMaxVolume);
    _engine.setChannelVolume(id, x);
    _update(id, (c) => c.copyWith(volume: x));
    return true;
  }

  bool applyPan(int rawId, double p) {
    final id = resolve(rawId);
    if (!p.isFinite || byId(id) == null) return false;
    final x = p.clamp(-1.0, 1.0);
    _engine.setChannelPan(id, x);
    _update(id, (c) => c.copyWith(pan: x));
    return true;
  }

  bool applyMute(int rawId, bool m) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    _engine.setChannelMute(id, m);
    _update(id, (c) => c.copyWith(mute: m));
    return true;
  }

  bool applySolo(int rawId, bool s) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    _engine.setChannelSolo(id, s);
    _update(id, (c) => c.copyWith(solo: s));
    return true;
  }

  /// Routes the channel to mixer insert [insert] (0 = Master, 1..32).
  bool applyInsert(int rawId, int insert) {
    final id = resolve(rawId);
    if (byId(id) == null || insert < 0 || insert > 32) return false;
    if (!_engine.routeChannel(id, insert)) return false;
    _update(id, (c) => c.copyWith(insert: insert));
    return true;
  }

  // ---- undoable edits ----

  bool setInsert(int id, int insert, {int? from}) {
    final c = byId(resolve(id));
    if (c == null) return false;
    return _history.run(_ValueCommand<int>(
        'Route channel', from ?? c.insert, insert, (x) => applyInsert(id, x)));
  }

  /// Records a step-list change from [before] (already applied live, or the
  /// current list) to [after].
  bool commitSteps(int id, List<bool> before, List<bool> after) =>
      _history.run(_StepsCommand(this, id, List.of(before), List.of(after)));

  /// Records a note-list change (one undo step) from [before] to [after].
  bool commitNotes(int id, List<NoteModel> before, List<NoteModel> after,
          {String label = 'Edit notes'}) =>
      _history.run(_NotesCommand(this, id, List.of(before), List.of(after), label));

  bool setStep(int id, int i, bool on) {
    final c = byId(id);
    if (c == null || i < 0 || i >= c.steps.length || c.steps[i] == on) return false;
    return commitSteps(id, c.steps, [...c.steps]..[i] = on);
  }

  bool toggleStep(int id, int i) {
    final c = byId(id);
    if (c == null || i < 0 || i >= c.steps.length) return false;
    return setStep(id, i, !c.steps[i]);
  }

  /// "Preencher a cada N passos": on at 0, N, 2N…, off elsewhere.
  bool fillEvery(int id, int n) {
    final c = byId(id);
    if (c == null || n < 1) return false;
    return commitSteps(id, c.steps, [for (var i = 0; i < c.steps.length; i++) i % n == 0]);
  }

  bool setVolume(int id, double v, {double? from}) {
    final c = byId(id);
    if (c == null) return false;
    return _history.run(_ValueCommand(
        'Channel volume', from ?? c.volume, v, (x) => applyVolume(id, x)));
  }

  bool setPan(int id, double p, {double? from}) {
    final c = byId(id);
    if (c == null) return false;
    return _history.run(_ValueCommand('Channel pan', from ?? c.pan, p, (x) => applyPan(id, x)));
  }

  bool toggleMute(int id) {
    final c = byId(id);
    if (c == null) return false;
    final m = !c.mute;
    return _history.run(_ValueCommand<bool>(
        m ? 'Mute channel' : 'Unmute channel', !m, m, (x) => applyMute(id, x)));
  }

  bool toggleSolo(int id) {
    final c = byId(id);
    if (c == null) return false;
    final s = !c.solo;
    return _history.run(_ValueCommand<bool>('Solo channel', !s, s, (x) => applySolo(id, x)));
  }
}

final channelRackProvider =
    NotifierProvider<ChannelRack, List<ChannelModel>>(ChannelRack.new);

class _StepsCommand implements EditCommand {
  _StepsCommand(this.rack, this.id, this.before, this.after);
  final ChannelRack rack;
  final int id;
  final List<bool> before, after;

  @override
  bool apply(ProjectState s) => rack.applySteps(id, after);

  @override
  void revert(ProjectState s) => rack.applySteps(id, before);

  @override
  String get label => 'Edit steps';
}

class _NotesCommand implements EditCommand {
  _NotesCommand(this.rack, this.id, this.before, this.after, this.label);
  final ChannelRack rack;
  final int id;
  final List<NoteModel> before, after;
  @override
  final String label;

  @override
  bool apply(ProjectState s) => rack.applyNotes(id, after);

  @override
  void revert(ProjectState s) => rack.applyNotes(id, before);
}

/// The channel the Channel Rack has selected (Piano Roll target). Ids
/// recorded before a delete/undo are mapped with [ChannelRack.resolve].
class SelectedChannel extends Notifier<int?> {
  @override
  int? build() => null;

  void select(int? id) => state = id;
  void selectIfNone(int id) {
    final cur = state;
    if (cur == null || ref.read(channelRackProvider.notifier).byId(
        ref.read(channelRackProvider.notifier).resolve(cur)) == null) {
      state = id;
    }
  }
}

final selectedChannelProvider = NotifierProvider<SelectedChannel, int?>(SelectedChannel.new);

/// The selected channel's current model, or null (none / deleted).
final selectedChannelModelProvider = Provider<ChannelModel?>((ref) {
  final sel = ref.watch(selectedChannelProvider);
  final list = ref.watch(channelRackProvider);
  if (sel == null) return null;
  final id = ref.read(channelRackProvider.notifier).resolve(sel);
  for (final c in list) {
    if (c.id == id) return c;
  }
  return null;
});

class _RemoveCommand implements EditCommand {
  _RemoveCommand(this.rack, this.id);
  final ChannelRack rack;
  final int id;
  ChannelModel? _model;
  int _index = 0;

  @override
  bool apply(ProjectState s) {
    final r = rack.applyRemove(rack.resolve(id));
    if (r == null) return false;
    _model = r.$1;
    _index = r.$2;
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    final m = _model;
    if (m != null) await rack.restore(m, _index);
  }

  @override
  String get label => 'Delete channel';
}

class _ValueCommand<T> implements EditCommand {
  _ValueCommand(this.label, this.from, this.to, this.set);
  @override
  final String label;
  final T from, to;
  final bool Function(T) set;

  @override
  bool apply(ProjectState s) => set(to);

  @override
  void revert(ProjectState s) => set(from);
}

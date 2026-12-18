import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import 'history.dart';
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
  });

  final int id;
  final String name;
  final String path;
  final double volume;
  final double pan;
  final bool mute;
  final bool solo;
  final List<bool> steps;

  ChannelModel copyWith({
    String? name,
    double? volume,
    double? pan,
    bool? mute,
    bool? solo,
    List<bool>? steps,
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
      );
}

String _baseName(String path) {
  final file = path.split(RegExp(r'[\\/]')).last;
  final dot = file.lastIndexOf('.');
  return dot > 0 ? file.substring(0, dot) : file;
}

/// Channel Rack state. The public edit methods (steps, mute, solo, volume,
/// pan) are recorded in [historyProvider]; the `apply*` methods change the
/// state and the engine directly (used by commands and live drags).
class ChannelRack extends Notifier<List<ChannelModel>> {
  EngineApi get _engine => ref.read(engineProvider);
  History get _history => ref.read(historyProvider.notifier);

  @override
  List<ChannelModel> build() => const [];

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
    return id;
  }

  /// Picks an audio file and adds it; false if cancelled.
  Future<bool> addFromPicker() async {
    final path = await ref.read(audioPickerProvider)();
    if (path == null) return false;
    await add(path);
    return true;
  }

  void remove(int id) {
    if (byId(id) == null) return;
    _engine.removeChannel(id);
    state = [for (final c in state) if (c.id != id) c];
  }

  void rename(int id, String name) => _update(id, (c) => c.copyWith(name: name));

  void preview(int id) => _engine.previewChannel(id);

  // ---- direct (non-recorded) edits ----

  /// Sets the whole step list, sending only changed steps to the engine.
  bool applySteps(int id, List<bool> steps) {
    final c = byId(id);
    if (c == null) return false;
    for (var i = 0; i < steps.length && i < c.steps.length; i++) {
      if (steps[i] != c.steps[i]) _engine.setStep(id, i, steps[i]);
    }
    _update(id, (c) => c.copyWith(steps: List.unmodifiable(steps)));
    return true;
  }

  bool applyVolume(int id, double v) {
    if (!v.isFinite || byId(id) == null) return false;
    final x = v.clamp(0.0, kChannelMaxVolume);
    _engine.setChannelVolume(id, x);
    _update(id, (c) => c.copyWith(volume: x));
    return true;
  }

  bool applyPan(int id, double p) {
    if (!p.isFinite || byId(id) == null) return false;
    final x = p.clamp(-1.0, 1.0);
    _engine.setChannelPan(id, x);
    _update(id, (c) => c.copyWith(pan: x));
    return true;
  }

  bool applyMute(int id, bool m) {
    if (byId(id) == null) return false;
    _engine.setChannelMute(id, m);
    _update(id, (c) => c.copyWith(mute: m));
    return true;
  }

  bool applySolo(int id, bool s) {
    if (byId(id) == null) return false;
    _engine.setChannelSolo(id, s);
    _update(id, (c) => c.copyWith(solo: s));
    return true;
  }

  // ---- undoable edits ----

  /// Records a step-list change from [before] (already applied live, or the
  /// current list) to [after].
  bool commitSteps(int id, List<bool> before, List<bool> after) =>
      _history.run(_StepsCommand(this, id, List.of(before), List.of(after)));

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

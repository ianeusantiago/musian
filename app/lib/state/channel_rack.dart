import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import 'automation.dart';
import 'channel_misc.dart';
import 'hint.dart';
import 'history.dart';
import 'notes.dart';
import 'patterns.dart';
import 'project_state.dart';
import 'sampler_settings.dart';
import 'synth.dart';
import '../ui/windows/window_manager.dart';

const kRackSteps = 16;
const kChannelDefaultVolume = 0.78;
const kChannelMaxVolume = 1.25;

enum ChannelKind { sampler, synth }

const kSynthChannelName = 'Musian Synth';

/// One Channel Rack row: a sampler ([path]) or a Musian Synth ([synthParams]).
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
    this.kind = ChannelKind.sampler,
    this.synthParams = const [],
    this.samplerParams = kSamplerDefaults,
    this.misc = kMiscDefaults,
  });

  /// Channel Misc params in engine units (see `kMiscParams`; both kinds).
  final List<double> misc;

  final int id;
  final ChannelKind kind;

  /// Normalised synth params (see `kSynthParams`); empty for samplers.
  final List<double> synthParams;
  bool get isSynth => kind == ChannelKind.synth;

  /// Sampler settings in engine units (see `kSamplerParams`).
  final List<double> samplerParams;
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
    List<double>? synthParams,
    List<double>? samplerParams,
    List<double>? misc,
    String? path,
  }) =>
      ChannelModel(
        id: id,
        misc: misc ?? this.misc,
        kind: kind,
        synthParams: synthParams ?? this.synthParams,
        samplerParams: samplerParams ?? this.samplerParams,
        name: name ?? this.name,
        path: path ?? this.path,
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

  Patterns get _pats => ref.read(patternsProvider.notifier);

  @override
  List<ChannelModel> build() {
    // steps/notes mirror the current pattern (switching pattern changes them).
    ref.listen(patternsProvider, (_, _) => _mirror());
    int? live(int id) {
      final r = resolve(id);
      return byId(r) == null ? null : r;
    }

    _pats.liveChannel = live;
    ref.read(automationsProvider.notifier).liveChannel = live;
    return const [];
  }

  ChannelModel _view(ChannelModel c, PatternModel p) {
    final d = p.dataFor(c.id);
    return identical(d.steps, c.steps) && identical(d.notes, c.notes)
        ? c
        : c.copyWith(steps: d.steps, notes: d.notes);
  }

  void _mirror() {
    final p = ref.read(patternsProvider).currentPattern;
    final next = [for (final c in state) _view(c, p)];
    for (var i = 0; i < next.length; i++) {
      if (!identical(next[i], state[i])) {
        state = next;
        return;
      }
    }
  }

  PatternModel get _cur => ref.read(patternsProvider).currentPattern;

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
      steps: _cur.dataFor(id).steps,
    );
    _engine.setChannelVolume(id, ch.volume);
    state = [...state, ch];
    ref.read(selectedChannelProvider.notifier).selectIfNone(id);
    return id;
  }

  int _newSynth() {
    final id = _engine.addSynthChannel();
    if (id < 0) throw StateError('musian_add_synth_channel failed ($id)');
    return id;
  }

  static const kSynthRejectedHint = 'Não foi possível aplicar o Musian Synth';

  void _synthRejected() => ref.read(hintProvider.notifier).show(kSynthRejectedHint);

  /// Sends [params] to a fresh synth (engine starts at the defaults); returns
  /// what the engine now holds: a refused value stays at its default.
  List<double> _sendSynthParams(int id, List<double> params) {
    final held = List<double>.of(kSynthDefaults);
    var refused = false;
    for (var i = 0; i < params.length && i < held.length; i++) {
      if (_engine.setSynthParam(id, i, params[i])) {
        held[i] = params[i];
      } else {
        refused = true;
      }
    }
    if (refused) _synthRejected();
    return List.unmodifiable(held);
  }

  /// One sampler setting to the engine: ids < 16 are plan 16 params, the
  /// rest INS (target, param) addresses (see [insAddress]).
  bool _sendSampler(int id, int n, double v) {
    if (n < kSamplerParams.length) return _engine.setSamplerParam(id, n, v);
    final (t, p) = insAddress(n);
    return _engine.setInsParam(id, t, p, v);
  }

  /// Sends the non-default [params] to a fresh sampler channel (engine
  /// starts at the defaults); returns what the engine holds.
  List<double> _sendSamplerParams(int id, List<double> params) {
    final held = List<double>.of(kSamplerDefaults);
    for (var i = 0; i < kAllSamplerParams.length && i < params.length; i++) {
      if (params[i] == held[i]) continue;
      if (_sendSampler(id, i, params[i])) held[i] = params[i];
    }
    return List.unmodifiable(held);
  }

  /// Sets sampler setting [param] live (no history); [v] is clamped (and
  /// rounded for whole params). False if rejected.
  bool applySamplerParam(int rawId, int param, double v) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c == null || c.isSynth || !v.isFinite || param < 0 || param >= kAllSamplerParams.length) {
      return false;
    }
    var x = kAllSamplerParams[param].clamp(v);
    // Loop start ≤ loop end on every path (the engine adds its 64-frame gap).
    if (param == SmP.loopStart && x > c.samplerParams[SmP.loopEnd]) x = c.samplerParams[SmP.loopEnd];
    if (param == SmP.loopEnd && x < c.samplerParams[SmP.loopStart]) x = c.samplerParams[SmP.loopStart];
    if (c.samplerParams[param] == x) return true;
    if (!_sendSampler(id, param, x)) return false;
    _update(id, (c) => c.copyWith(samplerParams: List.unmodifiable([...c.samplerParams]..[param] = x)));
    return true;
  }

  /// Records a sampler setting change from [from] (already applied live) to
  /// the current value (knob / marker mouse-up).
  bool commitSamplerParam(int rawId, int param, double from) {
    final c = byId(resolve(rawId));
    if (c == null || c.isSynth || param < 0 || param >= kAllSamplerParams.length) return false;
    final to = c.samplerParams[param];
    if (to == from) return false;
    return _history.run(_ValueCommand<double>(
        kAllSamplerParams[param].name, from, to, (x) => applySamplerParam(rawId, param, x)));
  }

  /// Sets sampler setting [param] to [v] as one undo step.
  bool setSamplerParam(int rawId, int param, double v) {
    final c = byId(resolve(rawId));
    if (c == null || c.isSynth || param < 0 || param >= kAllSamplerParams.length || !v.isFinite) {
      return false;
    }
    final from = c.samplerParams[param];
    var to = kAllSamplerParams[param].clamp(v);
    if (param == SmP.loopStart && to > c.samplerParams[SmP.loopEnd]) to = c.samplerParams[SmP.loopEnd];
    if (param == SmP.loopEnd && to < c.samplerParams[SmP.loopStart]) to = c.samplerParams[SmP.loopStart];
    if (from == to) return false;
    return _history.run(_ValueCommand<double>(
        kAllSamplerParams[param].name, from, to, (x) => applySamplerParam(rawId, param, x)));
  }

  /// Sends the non-default Misc [params] to a fresh channel; returns what
  /// the engine holds (refused → default).
  List<double> _sendMisc(int id, List<double> params) {
    final held = List<double>.of(kMiscDefaults);
    for (var i = 0; i < kMiscParams.length && i < params.length; i++) {
      if (params[i] == held[i]) continue;
      if (_engine.setMiscParam(id, i, params[i])) held[i] = params[i];
    }
    return List.unmodifiable(held);
  }

  bool _miscOk(ChannelModel? c, int param) =>
      c != null && param >= 0 && param < kMiscParams.length && !(c.isSynth && kMiscSamplerOnly.contains(param));

  void _checkNoteFx(int id) {
    if (_engine.noteFxDropped(id) == -2) ref.read(hintProvider.notifier).show(kNoteFxFullHint);
  }

  /// Sets Misc [param] live (no history); [v] is clamped (rounded for whole
  /// params). False if rejected (Mod X/Y on a synth channel).
  bool applyMiscParam(int rawId, int param, double v) {
    final id = resolve(rawId);
    final c = byId(id);
    if (!_miscOk(c, param) || !v.isFinite) return false;
    final x = kMiscParams[param].clamp(v);
    if (c!.misc[param] == x) return true;
    if (!_engine.setMiscParam(id, param, x)) return false;
    _update(id, (c) => c.copyWith(misc: List.unmodifiable([...c.misc]..[param] = x)));
    return true;
  }

  /// Records a Misc change from [from] (already applied live) to the current
  /// value (knob mouse-up).
  bool commitMiscParam(int rawId, int param, double from) {
    final c = byId(resolve(rawId));
    if (!_miscOk(c, param)) return false;
    final to = c!.misc[param];
    if (to == from) return false;
    final ok = _history.run(_ValueCommand<double>(
        kMiscParams[param].name, from, to, (x) => applyMiscParam(rawId, param, x)));
    _checkNoteFx(c.id);
    return ok;
  }

  /// Sets Misc [param] to [v] as one undo step.
  bool setMiscParam(int rawId, int param, double v) {
    final c = byId(resolve(rawId));
    if (!_miscOk(c, param) || !v.isFinite) return false;
    final from = c!.misc[param];
    final to = kMiscParams[param].clamp(v);
    if (from == to) return false;
    final ok = _history.run(_ValueCommand<double>(
        kMiscParams[param].name, from, to, (x) => applyMiscParam(rawId, param, x)));
    _checkNoteFx(c.id);
    return ok;
  }

  /// Adds a "Musian Synth" channel with the default params; returns its id.
  int addSynth() {
    final id = _newSynth();
    final ch = ChannelModel(
      id: id,
      name: kSynthChannelName,
      path: '',
      kind: ChannelKind.synth,
      synthParams: _sendSynthParams(id, kSynthDefaults),
      steps: _cur.dataFor(id).steps,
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

  /// Document channel id -> new id, from the last [loadFrom].
  Map<int, int> loadedIds = const {};

  /// Removes the channel and its automations (undoable).
  bool remove(int id) => _history.run(RemoveWithAutomationCommand(
      ref.read(automationsProvider.notifier),
      _RemoveCommand(this, id),
      (t) => t.onChannel && t.a == resolve(id)));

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

  /// Removes [id] from the rack and engine; returns the model, its index and
  /// its data in every pattern.
  (ChannelModel, int, Map<int, PatternData>)? applyRemove(int id) {
    final idx = state.indexWhere((c) => c.id == id);
    if (idx < 0) return null;
    final m = state[idx];
    _engine.removeChannel(id);
    final data = _pats.takeChannel(id);
    final wm = ref.read(windowManagerProvider.notifier);
    if (wm.synthTarget == id) wm.close(WindowKind.synth);
    if (wm.channelSettingsTarget case final t? when resolve(t) == id) wm.close(WindowKind.channelSettings);
    state = [for (final c in state) if (c.id != id) c];
    return (m, idx, data);
  }

  /// Re-adds a removed channel at [index] with its settings; returns its new id.
  Future<int> restore(ChannelModel m, int index, [Map<int, PatternData>? data]) async {
    final int id;
    var synthParams = m.synthParams;
    if (m.isSynth) {
      id = _newSynth();
      synthParams = _sendSynthParams(id, m.synthParams);
    } else {
      id = await _engine.addChannel(m.path);
      final bpm = bpmFromFileName(m.path);
      if (bpm != null) _engine.setOriginalBpm(id, isChannel: true, bpm: bpm);
    }
    _engine.setChannelVolume(id, m.volume);
    if (m.pan != 0) _engine.setChannelPan(id, m.pan);
    if (m.mute) _engine.setChannelMute(id, true);
    if (m.solo) _engine.setChannelSolo(id, true);
    if (m.insert != 0) _engine.routeChannel(id, m.insert);
    final samplerParams = m.isSynth ? m.samplerParams : _sendSamplerParams(id, m.samplerParams);
    final misc = _sendMisc(id, m.misc);
    _pats.putChannel(
        id, data ?? {_pats.currentId: PatternData(steps: m.steps, notes: m.notes)});
    final ch = ChannelModel(
        id: id, name: m.name, path: m.path, volume: m.volume, pan: m.pan,
        mute: m.mute, solo: m.solo, insert: m.insert,
        kind: m.kind, synthParams: synthParams, samplerParams: samplerParams, misc: misc);
    final list = [...state];
    list.insert(index.clamp(0, list.length), _view(ch, _cur));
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
    _pats.reset();
    ref.read(windowManagerProvider.notifier).close(WindowKind.synth);
    ref.read(windowManagerProvider.notifier).close(WindowKind.channelSettings);
    ref.read(selectedChannelProvider.notifier).select(null);
  }

  /// Adds [doc]'s channels (call after [reset]); [samples] maps sample keys
  /// to files. Returns the file names that could not be loaded (skipped).
  Future<List<String>> loadFrom(ProjectDocument doc, Map<String, String> samples) async {
    final failed = <String>[];
    final ids = loadedIds = <int, int>{}; // document id -> new id
    // Each channel enters the state as soon as the engine has it, so a throw
    // part-way leaves nothing [reset] cannot remove.
    for (final d in doc.channels) {
      final synth = d.kind == ChannelDoc.kSynth;
      final path = synth ? '' : samples[d.sample];
      if (path == null) continue;
      final int id;
      var params = synth ? normalisedSynthParams(d.synthParams) : const <double>[];
      if (synth) {
        id = _newSynth();
        params = _sendSynthParams(id, params);
      } else {
        try {
          id = await _engine.addChannel(path);
        } on MusianLoadException {
          failed.add(path.split(RegExp(r'[\\/]')).last);
          continue;
        }
      }
      ids[d.id] = id;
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
          insert: d.insert,
          kind: synth ? ChannelKind.synth : ChannelKind.sampler,
          synthParams: params,
          samplerParams: synth ? kSamplerDefaults : _sendSamplerParams(id, d.samplerParams),
          misc: _sendMisc(id, d.misc),
        ),
      ];
      if (!synth && d.originalBpm > 0) _engine.setOriginalBpm(id, isChannel: true, bpm: d.originalBpm);
      _engine.setChannelVolume(id, d.volume);
      if (d.pan != 0) _engine.setChannelPan(id, d.pan);
      if (d.mute) _engine.setChannelMute(id, true);
      if (d.solo) _engine.setChannelSolo(id, true);
      _engine.routeChannel(id, d.insert);
    }
    _pats.loadFrom(doc, ids);
    _mirror();
    if (state.isNotEmpty) ref.read(selectedChannelProvider.notifier).select(state.first.id);
    return failed;
  }

  void preview(int id) => _engine.previewChannel(id);

  /// Points sampler channel [rawId] at [path] (engine keeps its id, steps,
  /// notes and settings). False if the channel is gone or a synth. Throws
  /// [MusianLoadException].
  Future<bool> applySample(int rawId, String path) async {
    final id = resolve(rawId);
    final c = byId(id);
    if (c == null || c.isSynth) return false;
    await _engine.setChannelSample(id, path);
    if (byId(id) == null) return false;
    _update(id, (x) => x.copyWith(path: path));
    return true;
  }

  // ---- direct (non-recorded) edits ----

  /// Sets the whole step list, sending only changed steps to the engine.
  /// [pattern]: app pattern id (default: the current one).
  bool applySteps(int rawId, List<bool> steps, {int? pattern}) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    return _pats.applySteps(pattern ?? _pats.currentId, id, steps);
  }

  /// Replaces the channel's notes in [pattern] (default: current) and the engine.
  bool applyNotes(int rawId, List<NoteModel> notes, {int? pattern}) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    return _pats.applyNotes(pattern ?? _pats.currentId, id, notes);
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

  /// Sets synth param [param] live (no history). False if rejected.
  bool applySynthParam(int rawId, int param, double v) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c == null || !c.isSynth || !v.isFinite) return false;
    if (param < 0 || param >= c.synthParams.length) return false;
    final x = v.clamp(0.0, 1.0);
    if (!_engine.setSynthParam(id, param, x)) {
      _synthRejected();
      return false;
    }
    _update(id, (c) => c.copyWith(synthParams: List.unmodifiable([...c.synthParams]..[param] = x)));
    return true;
  }

  /// Replaces every synth param (sends only the changed ones).
  bool applySynthParams(int rawId, List<double> params) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c == null || !c.isSynth) return false;
    final want = normalisedSynthParams(params);
    final held = List<double>.of(normalisedSynthParams(c.synthParams));
    var refused = false;
    for (var i = 0; i < want.length; i++) {
      if (want[i] == held[i]) continue;
      if (_engine.setSynthParam(id, i, want[i])) {
        held[i] = want[i];
      } else {
        refused = true;
      }
    }
    if (refused) _synthRejected();
    _update(id, (c) => c.copyWith(synthParams: List.unmodifiable(held)));
    return true;
  }

  // ---- undoable edits ----

  /// Records a synth param change from [from] (already applied live) to the
  /// current value (knob mouse-up).
  bool commitSynthParam(int rawId, int param, double from) {
    final c = byId(resolve(rawId));
    if (c == null || !c.isSynth || param < 0 || param >= c.synthParams.length) return false;
    final to = c.synthParams[param];
    if (to == from) return false;
    return _history.run(
        _ValueCommand<double>('Synth parameter', from, to, (x) => applySynthParam(rawId, param, x)));
  }

  /// Sets synth param [param] to [v] as one undo step (selectors, toggles).
  bool setSynthParam(int rawId, int param, double v) {
    final c = byId(resolve(rawId));
    if (c == null || !c.isSynth || param < 0 || param >= c.synthParams.length) return false;
    final from = c.synthParams[param];
    if (from == v) return false;
    return _history.run(
        _ValueCommand<double>('Synth parameter', from, v, (x) => applySynthParam(rawId, param, x)));
  }

  /// Loads factory preset [name] (one undo step).
  bool loadSynthPreset(int rawId, String name) {
    final c = byId(resolve(rawId));
    final p = kSynthPresets[name];
    if (c == null || !c.isSynth || p == null) return false;
    return _history.run(_ValueCommand<List<double>>(
        'Synth preset', c.synthParams, p, (x) => applySynthParams(rawId, x)));
  }

  bool setInsert(int id, int insert, {int? from}) {
    final c = byId(resolve(id));
    if (c == null) return false;
    return _history.run(_ValueCommand<int>(
        'Route channel', from ?? c.insert, insert, (x) => applyInsert(id, x)));
  }

  /// Records a step-list change from [before] (already applied live, or the
  /// current list) to [after].
  bool commitSteps(int id, List<bool> before, List<bool> after) =>
      _history.run(_StepsCommand(this, id, _pats.currentId, List.of(before), List.of(after)));

  /// Records a note-list change (one undo step) from [before] to [after].
  bool commitNotes(int id, List<NoteModel> before, List<NoteModel> after,
          {String label = 'Edit notes'}) =>
      _history.run(
          _NotesCommand(this, id, _pats.currentId, List.of(before), List.of(after), label));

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
  _StepsCommand(this.rack, this.id, this.pattern, this.before, this.after);
  final ChannelRack rack;
  final int id, pattern;
  final List<bool> before, after;

  @override
  bool apply(ProjectState s) => rack.applySteps(id, after, pattern: pattern);

  @override
  void revert(ProjectState s) => rack.applySteps(id, before, pattern: pattern);

  @override
  String get label => 'Edit steps';
}

class _NotesCommand implements EditCommand {
  _NotesCommand(this.rack, this.id, this.pattern, this.before, this.after, this.label);
  final ChannelRack rack;
  final int id, pattern;
  final List<NoteModel> before, after;
  @override
  final String label;

  @override
  bool apply(ProjectState s) => rack.applyNotes(id, after, pattern: pattern);

  @override
  void revert(ProjectState s) => rack.applyNotes(id, before, pattern: pattern);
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
  Map<int, PatternData> _data = const {};
  int _index = 0;

  @override
  bool apply(ProjectState s) {
    final r = rack.applyRemove(rack.resolve(id));
    if (r == null) return false;
    _model = r.$1;
    _index = r.$2;
    _data = r.$3;
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    final m = _model;
    if (m != null) await rack.restore(m, _index, _data);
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

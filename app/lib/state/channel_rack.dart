import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter/foundation.dart' show immutable, listEquals, mapEquals;

import '../engine/engine_api.dart';
import '../project/document.dart';
import 'automation.dart';
import 'channel_groups.dart';
import 'channel_misc.dart';
import 'hint.dart';
import 'history.dart';
import 'instruments.dart';
import 'notes.dart';
import 'patterns.dart';
import 'project_state.dart';
import 'sampler_settings.dart';
import 'step_props.dart';
import 'synth.dart';
import '../ui/windows/window_manager.dart';

part 'channel_knobs.dart';
part 'instrument_rack.dart';

const kRackSteps = 16;
const kChannelDefaultVolume = 0.78;
const kChannelMaxVolume = 1.25;

enum ChannelKind { sampler, synth, layer, instrument }

const kSynthChannelName = 'Musian Synth';

/// Stable name of the Musian Synth in presets (see [InstrumentSpec.type]).
const kSynthType = 'synth';

/// One Channel Rack row: a sampler ([path]), a Musian Synth ([synthParams]), a
/// layer or an instrument ([instrumentType]).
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
    this.instrumentType = '',
    this.instrumentParams = const [],
    this.pads = const [],
    this.unknown = const {},
    this.unknownSamples = const {},
    this.samplerParams = kSamplerDefaults,
    this.misc = kMiscDefaults,
    this.props = const {},
    this.layerChildren = const [],
    this.colorIndex = 0,
    this.group = '',
    this.locked = false,
  });

  /// Current pattern's non-default step properties (Graph Editor; sparse).
  final Map<int, StepProps> props;
  StepProps propsAt(int i) => props[i] ?? kStepDefaults;

  /// Layer channels: the channels a trigger is forwarded to (ids).
  final List<int> layerChildren;
  bool get isLayer => kind == ChannelKind.layer;

  /// It makes no sound itself: a layer, or an instrument this version lacks.
  bool get isSilent => isLayer || isUnknown;
  bool get isSampler => kind == ChannelKind.sampler;

  /// Index into the palette's `trackStrip` colours (channel menu "Cor").
  final int colorIndex;

  /// Channel group name ('' = none; Alt+G, group filter).
  final String group;

  /// Shift+click on the LED: kept out of solo / group-mute toggles.
  final bool locked;

  /// Channel Misc params in engine units (see `kMiscParams`; both kinds).
  final List<double> misc;

  final int id;
  final ChannelKind kind;

  /// Normalised synth params (see `kSynthParams`); empty for samplers.
  final List<double> synthParams;
  bool get isSynth => kind == ChannelKind.synth;

  /// Instrument channels: its stable name, normalised params and, for Drum
  /// Pads, its [kPadCount] pads.
  final String instrumentType;
  final List<double> instrumentParams;
  final List<PadModel> pads;
  bool get isInstrument => kind == ChannelKind.instrument;

  /// Null for other channels, and for an instrument this version does not
  /// know (from a newer file): that one is silent and keeps its data.
  InstrumentSpec? get instrument => isInstrument ? instrumentOfType(instrumentType) : null;
  bool get isUnknown => isInstrument && instrument == null;

  /// What the project file holds of an unknown instrument, as read, and the
  /// samples it names (key -> file).
  final Map<String, Object?> unknown;
  final Map<String, String> unknownSamples;

  /// Sampler setting [n] works on this channel: all on samplers; the PITCH
  /// knob, the slide time and, with INS, the envelopes on instruments.
  bool takesSamplerParam(int n) {
    if (isSampler) return true;
    final spec = instrument;
    if (spec == null) return false;
    return n == SmP.pitchCents || n == SmP.slideMs || (spec.hasIns && n >= kSamplerParams.length);
  }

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
    List<double>? instrumentParams,
    List<PadModel>? pads,
    List<double>? samplerParams,
    List<double>? misc,
    String? path,
    Map<int, StepProps>? props,
    List<int>? layerChildren,
    int? colorIndex,
    String? group,
    bool? locked,
    int? id,
  }) =>
      ChannelModel(
        id: id ?? this.id,
        props: props ?? this.props,
        layerChildren: layerChildren ?? this.layerChildren,
        colorIndex: colorIndex ?? this.colorIndex,
        group: group ?? this.group,
        locked: locked ?? this.locked,
        misc: misc ?? this.misc,
        kind: kind,
        synthParams: synthParams ?? this.synthParams,
        instrumentType: instrumentType,
        instrumentParams: instrumentParams ?? this.instrumentParams,
        pads: pads ?? this.pads,
        unknown: unknown,
        unknownSamples: unknownSamples,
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
    ref.read(automationsProvider.notifier)
      ..liveChannel = live
      ..unknownInstrument = (id) => byId(id)?.isUnknown ?? false;
    return const [];
  }

  ChannelModel _view(ChannelModel c, PatternModel p) {
    final d = p.dataFor(c.id);
    return identical(d.steps, c.steps) && identical(d.notes, c.notes) && identical(d.props, c.props)
        ? c
        : c.copyWith(steps: d.steps, notes: d.notes, props: d.props);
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

  ProjectState get _project => ref.read(projectProvider.notifier);
  Automations get _autos => ref.read(automationsProvider.notifier);
  PadLoading get _padLoading => ref.read(padLoadingProvider.notifier);
  int get _revision => ref.read(historyProvider).revision;
  bool get _mounted => ref.mounted;
  void _say(String s) => ref.read(hintProvider.notifier).show(s);
  int _indexOf(int id) => state.indexWhere((c) => c.id == id);

  // Instrument edits that decode samples (see [InstrumentRack._edit]): the last
  // one asked for, and what the running one put in which slot (old, landed).
  Future<void>? _lastEdit;
  ({int channel, Map<(int, int), (PadLayer?, PadLayer)> slots})? _landing;

  // Knob gestures (see [ChannelKnobs]).
  ChannelKnobDrag? _knobDrag;
  _KnobCommand? _knobNudge;
  int _knobNudgeRev = -1;

  void _append(ChannelModel ch) {
    _engine.setChannelVolume(ch.id, ch.volume);
    state = [...state, ch];
    _selectIfNone(ch.id);
  }

  int get _atEnd => state.length;
  void _selectIfNone(int id) => ref.read(selectedChannelProvider.notifier).selectIfNone(id);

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

  /// Sends [m]'s non-default sampler settings to its fresh channel (engine
  /// starts at the defaults); returns what the engine holds.
  List<double> _sendSamplerParams(int id, ChannelModel m) {
    final params = m.samplerParams;
    if (m.isSilent || m.isSynth) return params;
    final held = List<double>.of(kSamplerDefaults);
    for (var i = 0; i < kAllSamplerParams.length && i < params.length; i++) {
      if (params[i] == held[i] || !m.takesSamplerParam(i)) continue;
      if (_sendSampler(id, i, params[i])) held[i] = params[i];
    }
    return List.unmodifiable(held);
  }

  /// Sets sampler setting [param] live (no history); [v] is clamped (and
  /// rounded for whole params). False if rejected.
  bool applySamplerParam(int rawId, int param, double v) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c == null || !v.isFinite || param < 0 || param >= kAllSamplerParams.length || !c.takesSamplerParam(param)) {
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

  /// Sets sampler setting [param] to [v] as one undo step.
  bool setSamplerParam(int rawId, int param, double v) {
    final c = byId(resolve(rawId));
    if (c == null || param < 0 || param >= kAllSamplerParams.length || !v.isFinite || !c.takesSamplerParam(param)) {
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
      c != null && !c.isSilent && param >= 0 && param < kMiscParams.length && !(c.isSynth && kMiscSamplerOnly.contains(param));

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

  /// Picks an audio file and adds it as one undo step; false if cancelled.
  Future<bool> addFromPicker() async {
    final path = await ref.read(audioPickerProvider)();
    if (path == null) return false;
    await _history.runLater(_AddedCommand(this, await add(path)));
    return true;
  }

  /// Adds [path] as one undo step; its id, or -1 when the project was replaced
  /// meanwhile. Throws [MusianLoadException].
  Future<int> addUndoable(String path) async {
    final project = ref.read(projectProvider.notifier);
    final gen = project.generation;
    final id = await add(path);
    if (gen != project.generation) {
      applyRemove(id);
      return -1;
    }
    await _history.runLater(_AddedCommand(this, id));
    return id;
  }

  /// Adds a Musian Synth as one undo step (menus); returns its id.
  int addSynthUndoable() {
    final id = addSynth();
    unawaited(_history.runLater(_AddedCommand(this, id)));
    return id;
  }

  /// Document channel id -> new id, from the last [loadFrom].
  Map<int, int> loadedIds = const {};

  /// Removes the channel and its automations (undoable).
  bool remove(int id) {
    endKnobDrag();
    return _history.run(RemoveWithAutomationCommand(
        ref.read(automationsProvider.notifier),
        _RemoveCommand(this, id),
        (t) => t.onChannel && t.a == resolve(id)));
  }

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
  /// its data in every pattern. The engine drops [id] from every layer; the
  /// layers' child lists before the delete go to [lastLayerLists].
  (ChannelModel, int, Map<int, PatternData>)? applyRemove(int id) {
    final idx = state.indexWhere((c) => c.id == id);
    if (idx < 0) return null;
    if (_knobDrag case final d? when resolve(d.channel) == resolve(id)) endKnobDrag(commit: false);
    final m = _settledModel(state[idx]);
    lastLayerLists = {
      for (final c in state)
        if (c.isLayer && c.layerChildren.contains(id)) c.id: List.of(c.layerChildren),
    };
    _engine.removeChannel(id);
    _engineSolo.remove(id);
    final data = _pats.takeChannel(id);
    final wm = ref.read(windowManagerProvider.notifier);
    if (wm.synthTarget == id) wm.close(WindowKind.synth);
    if (wm.instrumentTarget case final t? when t == id || resolve(t) == id) wm.close(WindowKind.instrument);
    if (wm.channelSettingsTarget case final t? when resolve(t) == id) wm.close(WindowKind.channelSettings);
    state = [
      for (final c in state)
        if (c.id != id)
          c.isLayer && c.layerChildren.contains(id)
              ? c.copyWith(layerChildren: List.unmodifiable([for (final x in c.layerChildren) if (x != id) x]))
              : c,
    ];
    ref.read(rackSelectionProvider.notifier).drop(id);
    return (m, idx, data);
  }

  /// Layer id -> child list, as they were before the last [applyRemove].
  Map<int, List<int>> lastLayerLists = const {};

  /// Puts the layers' child lists back (ids resolved; undo of a delete).
  void restoreLayerLists(Map<int, List<int>> lists) {
    for (final e in lists.entries) {
      applyLayerChildren(e.key, e.value);
    }
  }

  /// Re-adds a removed channel at [index] with its settings; returns its new
  /// id. [alias]: map [m]'s id to the new one (undo of a delete; not a clone).
  /// [swaps]: how many insert swaps had been made when [m] was taken (null: all).
  Future<int> restore(ChannelModel m, int index,
      [Map<int, PatternData>? data, bool alias = true, int? swaps]) async {
    final since = swaps ?? _insertSwaps.length;
    if (m.isSampler) {
      final project = ref.read(projectProvider.notifier);
      final epoch = project.loadEpoch;
      final id = await _engine.addChannel(m.path);
      if (epoch != project.loadEpoch) {
        _engine.removeChannel(id);
        throw const LoadAbandoned();
      }
      project.loadsDone++;
      final bpm = bpmFromFileName(m.path);
      if (bpm != null) _engine.setOriginalBpm(id, isChannel: true, bpm: bpm);
      return _putBack(id, _afterSwaps(m, since), index, data, alias);
    }
    if (m.instrument != null && m.pads.any((p) => p.hasSamples)) {
      final (id, params) = _newInstrument(m.instrumentType, m.instrumentParams);
      await _sendPadSamples(id, m.pads);
      return _putBack(id, _afterSwaps(m, since).copyWith(instrumentParams: params), index, data, alias);
    }
    return restoreNow(_afterSwaps(m, since), index, data, alias);
  }

  /// [restore] for a channel without samples to decode.
  int restoreNow(ChannelModel m, int index, [Map<int, PatternData>? data, bool alias = true]) {
    final int id;
    if (m.isSynth) {
      id = _newSynth();
      m = m.copyWith(synthParams: _sendSynthParams(id, m.synthParams));
    } else if (m.isInstrument) {
      final (made, params) = _newInstrument(m.instrumentType, m.instrumentParams);
      id = made;
      m = m.copyWith(instrumentParams: params);
    } else {
      id = _engine.addLayerChannel();
      if (id < 0) throw StateError('musian_add_layer_channel failed ($id)');
    }
    return _putBack(id, m, index, data, alias);
  }

  int _putBack(int id, ChannelModel m, int index, Map<int, PatternData>? data, bool alias) {
    _engine.setChannelVolume(id, m.volume);
    if (m.pan != 0) _engine.setChannelPan(id, m.pan);
    if (m.mute) _engine.setChannelMute(id, true);
    if (m.solo) _engine.setChannelSolo(id, true);
    if (m.insert != 0) _engine.routeChannel(id, m.insert);
    final samplerParams = _sendSamplerParams(id, m);
    final misc = m.isSilent ? m.misc : _sendMisc(id, m.misc);
    var children = const <int>[];
    if (m.isLayer) {
      final want = [for (final x in m.layerChildren) resolve(x)];
      if (_engine.setLayerChildren(id, want)) children = List.unmodifiable(want);
    }
    _pats.putChannel(
        id, data ?? {_pats.currentId: PatternData(steps: m.steps, notes: m.notes, props: m.props)});
    final ch = ChannelModel(
        id: id, name: m.name, path: m.path, volume: m.volume, pan: m.pan,
        mute: m.mute, solo: m.solo, insert: m.insert,
        kind: m.kind, synthParams: m.synthParams, samplerParams: samplerParams, misc: misc,
        instrumentType: m.instrumentType, instrumentParams: m.instrumentParams,
        pads: _sendPadInserts(id, m.pads), unknown: m.unknown, unknownSamples: m.unknownSamples,
        layerChildren: children, colorIndex: m.colorIndex, group: m.group, locked: m.locked);
    final list = [...state];
    list.insert(index.clamp(0, list.length), _view(ch, _cur));
    state = list;
    if (alias && id != m.id) _alias[m.id] = id;
    _syncSolo();
    return id;
  }

  /// Removes every channel from the rack and the engine.
  void reset() {
    _knobDrag = null;
    for (final c in state) {
      _engine.removeChannel(c.id);
    }
    _alias.clear();
    _engineSolo.clear();
    state = const [];
    ref.read(rackSelectionProvider.notifier).set(const {});
    _pats.reset();
    ref.read(windowManagerProvider.notifier).close(WindowKind.synth);
    ref.read(windowManagerProvider.notifier).close(WindowKind.instrument);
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
      final synth = d.kind == ChannelDoc.kSynth, layer = d.isLayer;
      final path = d.isSampler ? samples[d.sample] : '';
      if (path == null) continue;
      final spec = d.isInstrument ? instrumentOfType(d.instrument) : null;
      var instParams = d.instrumentParams;
      // Pads with files in the place of sample keys.
      var pads = <PadModel>[
        for (final p in spec?.hasPads ?? false ? d.pads : const <PadModel>[])
          PadModel(insert: p.insert, layers: List.unmodifiable([
            for (final l in p.layers)
              if (samples[l?.path] case final file?) l!.withPath(file) else null,
          ])),
      ];
      final int id;
      var params = synth ? normalisedSynthParams(d.synthParams) : const <double>[];
      if (layer) {
        id = _engine.addLayerChannel();
        if (id < 0) continue;
      } else if (synth) {
        id = _newSynth();
        params = _sendSynthParams(id, params);
      } else if (d.isInstrument) {
        final (made, held) = _newInstrument(d.instrument, instParams);
        id = made;
        instParams = held;
        if (spec == null) {
          _say(kUnknownInstrumentHint);
        } else {
          try {
            await _sendPadSamples(id, pads);
          } on MusianLoadException catch (e) {
            failed.add(e.path.split(RegExp(r'[\\/]')).last);
            continue;
          }
          pads = spec.hasPads ? _sendPadInserts(id, pads) : const [];
        }
      } else {
        try {
          id = await _engine.addChannel(path);
        } on MusianLoadException {
          failed.add(path.split(RegExp(r'[\\/]')).last);
          continue;
        }
      }
      ids[d.id] = id;
      var m = ChannelModel(
        id: id,
        name: d.name,
        path: path,
        volume: d.volume,
        pan: d.pan,
        mute: d.mute,
        solo: d.solo,
        insert: d.insert,
        kind: switch (d.kind) {
          ChannelDoc.kLayer => ChannelKind.layer,
          ChannelDoc.kSynth => ChannelKind.synth,
          ChannelDoc.kInstrument => ChannelKind.instrument,
          _ => ChannelKind.sampler,
        },
        synthParams: params,
        instrumentType: d.instrument,
        instrumentParams: List.unmodifiable(instParams),
        pads: List.unmodifiable(pads),
        unknown: d.unknown,
        unknownSamples: {for (final k in stringsIn(d.unknown)) k: ?samples[k]},
        samplerParams: d.samplerParams,
        misc: layer ? kMiscDefaults : d.misc,
        colorIndex: d.colorIndex,
        group: d.group,
        locked: d.locked,
      );
      m = m.copyWith(samplerParams: _sendSamplerParams(id, m), misc: m.isSilent ? m.misc : _sendMisc(id, m.misc));
      state = [...state, m];
      if (d.isSampler && d.originalBpm > 0) _engine.setOriginalBpm(id, isChannel: true, bpm: d.originalBpm);
      _engine.setChannelVolume(id, d.volume);
      if (d.pan != 0) _engine.setChannelPan(id, d.pan);
      if (d.mute) _engine.setChannelMute(id, true);
      if (d.solo) _engine.setChannelSolo(id, true);
      _engine.routeChannel(id, d.insert);
    }
    // Layer children once every channel exists (unknown / cyclic → none).
    for (final d in doc.channels) {
      final id = ids[d.id];
      if (!d.isLayer || id == null || d.layerChildren.isEmpty) continue;
      final kids = [for (final k in d.layerChildren) ?ids[k]];
      if (_engine.setLayerChildren(id, kids)) {
        _update(id, (c) => c.copyWith(layerChildren: List.unmodifiable(kids)));
      }
    }
    _syncSolo();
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
    if (c == null || !c.isSampler) return false;
    final project = ref.read(projectProvider.notifier);
    final gen = project.generation;
    await _engine.setChannelSample(id, path);
    if (gen != project.generation || byId(id) == null) return false;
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
    _engineSolo[id] = s;
    _update(id, (c) => c.copyWith(solo: s));
    _syncSolo();
    return true;
  }

  /// Routes the channel to mixer insert [insert] (0 = Master, 1..64).
  bool applyInsert(int rawId, int insert) {
    final id = resolve(rawId);
    if (byId(id) == null || insert < 0 || insert >= kInsertCount) return false;
    if (!_engine.routeChannel(id, insert)) return false;
    _update(id, (c) => c.copyWith(insert: insert));
    return true;
  }

  /// The inserts that changed places, in order: a channel still loading was
  /// taken with the numbers of before.
  final _insertSwaps = <(int, int)>[];

  /// Inserts [a] and [b] changed places: channels and pads routed to them follow.
  void applyInsertSwap(int a, int b) {
    _insertSwaps.add((a, b));
    for (final c in state) {
      final to = _afterSwaps(c, _insertSwaps.length - 1);
      if (to.insert != c.insert) applyInsert(c.id, to.insert);
      for (final (i, p) in to.pads.indexed) {
        if (p.insert != c.pads[i].insert && _engine.setPadInsert(c.id, i, p.insert)) {
          _setPad(c.id, i, byId(c.id)!.pads[i].withInsert(p.insert));
        }
      }
    }
  }

  /// [m] as routed when [since] swaps had been made, routed as now.
  ChannelModel _afterSwaps(ChannelModel m, int since) {
    if (since == _insertSwaps.length) return m;
    int map(int i) => _insertSwaps.skip(since).fold(i, (i, s) => i == s.$1 ? s.$2 : i == s.$2 ? s.$1 : i);
    return m.copyWith(
        insert: map(m.insert), pads: List.unmodifiable([for (final p in m.pads) p.withInsert(map(p.insert))]));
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
    return c != null && c.isSynth && p != null && _setSynthParams(rawId, p);
  }

  bool _setSynthParams(int rawId, List<double> p) {
    endKnobDrag();
    final from = byId(resolve(rawId))!.synthParams;
    return _history.run(_ValueCommand<List<double>>('Synth preset', from, p, (x) => applySynthParams(rawId, x)));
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

  /// The same for any pattern, as part of a larger step.
  EditCommand notesCommand(int pattern, int id, List<NoteModel> before, List<NoteModel> after) =>
      _NotesCommand(this, id, pattern, before, after, 'Edit notes');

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

  // ---- plan 21: step properties, LED gestures, menus, groups, layers ----

  /// Engine solo flags as last sent (a locked channel is forced audible
  /// while any channel is soloed).
  final _engineSolo = <int, bool>{};

  void _syncSolo() {
    final any = state.any((c) => c.solo);
    for (final c in state) {
      final want = c.solo || (any && c.locked);
      if ((_engineSolo[c.id] ?? c.solo) != want) _engine.setChannelSolo(c.id, want);
      _engineSolo[c.id] = want;
    }
  }

  /// Channel ids audible under the mute/solo/lock rules (LED colour): with
  /// a solo active only soloed, locked and soloed-layer children play.
  Set<int> audible() {
    final soloed = {for (final c in state) if (c.solo) c.id};
    if (soloed.isEmpty) return {for (final c in state) if (!c.mute) c.id};
    final out = <int>{};
    void add(int id, int depth) {
      final c = byId(id);
      if (c == null || depth > 16 || c.mute || !out.add(id)) return;
      for (final x in c.layerChildren) {
        add(x, depth + 1);
      }
    }

    for (final c in state) {
      if (c.solo || c.locked) add(c.id, 0);
    }
    return out;
  }

  bool applyLock(int rawId, bool locked) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    _update(id, (c) => c.copyWith(locked: locked));
    _syncSolo();
    return true;
  }

  /// Shift+click on the LED.
  bool toggleLock(int id) {
    final c = byId(resolve(id));
    if (c == null) return false;
    return _history.run(_ValueCommand<bool>(
        c.locked ? 'Unlock channel' : 'Lock channel', c.locked, !c.locked, (x) => applyLock(id, x)));
  }

  /// Alt+click on the LED: mutes every unlocked channel of the current group
  /// filter ("Todos" = every channel; the clicked channel's own group is not
  /// used — plan 21 rule), unmuting them when all are muted. One undo step.
  bool muteGroup() {
    final filter = ref.read(rackGroupFilterProvider);
    final targets = [
      for (final c in state)
        if (!c.locked && (filter == null || c.group == filter)) c,
    ];
    if (targets.isEmpty) return false;
    final mute = targets.any((c) => !c.mute);
    return _history.run(_MapCommand<bool>('Mute group', {for (final c in targets) c.id: c.mute},
        {for (final c in targets) c.id: mute}, applyMute));
  }

  // ---- step data (steps + properties) ----

  /// Sets [rawId]'s steps and step properties in [pattern] (default current).
  bool applyStepData(int rawId, List<bool> steps, Map<int, StepProps> props, {int? pattern}) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    final pt = pattern ?? _pats.currentId;
    return _pats.applySteps(pt, id, steps) && _pats.applyStepProps(pt, id, props);
  }

  /// Sets step properties live (Graph Editor drag; no history).
  bool applyStepProps(int rawId, Map<int, StepProps> props, {int? pattern}) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    return _pats.applyStepProps(pattern ?? _pats.currentId, id, props);
  }

  /// Records a step-properties change (one Graph Editor gesture) from
  /// [before] (already applied live) to the current properties.
  bool commitStepProps(int rawId, Map<int, StepProps> before, {String label = 'Graph Editor'}) {
    final c = byId(resolve(rawId));
    if (c == null || _propsEqual(before, c.props)) return false;
    return _history.run(_StepDataCommand(
        this, rawId, _pats.currentId, c.steps, Map.of(before), c.steps, Map.of(c.props), label));
  }

  static bool _propsEqual(Map<int, StepProps> a, Map<int, StepProps> b) {
    bool sub(Map<int, StepProps> x, Map<int, StepProps> y) =>
        x.entries.every((e) => e.value.isDefault ? (y[e.key] ?? kStepDefaults).isDefault : y[e.key] == e.value);
    return sub(a, b) && sub(b, a);
  }

  _StepDataCommand? _stepDataCmd(ChannelModel c, List<bool> steps, Map<int, StepProps> props, String label) {
    if (listEquals(steps, c.steps) && _propsEqual(props, c.props)) return null;
    return _StepDataCommand(this, c.id, _pats.currentId, c.steps, c.props, steps, props, label);
  }

  /// Rotates the steps (and their properties) one step left (-1) or right (+1).
  bool rotate(int id, int dir) {
    final c = byId(resolve(id));
    if (c == null || c.steps.isEmpty) return false;
    final n = c.steps.length;
    int to(int i) => (i + dir) % n < 0 ? (i + dir) % n + n : (i + dir) % n;
    final steps = List<bool>.filled(n, false);
    for (var i = 0; i < n; i++) {
      steps[to(i)] = c.steps[i];
    }
    final props = {for (final e in c.props.entries) if (e.key < n) to(e.key): e.value};
    final cmd = _stepDataCmd(c, steps, props, dir < 0 ? 'Rotate left' : 'Rotate right');
    return cmd != null && _history.run(cmd);
  }

  /// Transposes the target channels' steps (step pitch) and notes by
  /// [semitones] (clamped to 0..127). One undo step.
  bool transpose(int semitones) {
    final cmds = <EditCommand>[];
    for (final c in targets()) {
      final props = <int, StepProps>{...c.props};
      for (var i = 0; i < c.steps.length; i++) {
        final pr = c.propsAt(i);
        if (!c.steps[i] && pr.isDefault) continue;
        props[i] = pr.copyWith(pitch: (pr.pitch + semitones).clamp(0, 127));
      }
      if (_stepDataCmd(c, c.steps, props, 'Transpose') case final cmd?) cmds.add(cmd);
      if (c.notes.isNotEmpty) {
        final notes = [for (final n in c.notes) n.copyWith(pitch: (n.pitch + semitones).clamp(0, 127))];
        cmds.add(_NotesCommand(this, c.id, _pats.currentId, c.notes, notes, 'Transpose'));
      }
    }
    return cmds.isNotEmpty && _history.run(CompoundCommand('Transpose', cmds));
  }

  // ---- selection, order, sort, groups, colours ----

  /// Channels the rack commands act on: the selection (rack order), else
  /// the channel selected for the Piano Roll.
  List<ChannelModel> targets() {
    final sel = {for (final x in ref.read(rackSelectionProvider)) resolve(x)};
    final out = [for (final c in state) if (sel.contains(c.id)) c];
    if (out.isNotEmpty) return out;
    final sel1 = ref.read(selectedChannelProvider);
    final one = sel1 == null ? null : byId(resolve(sel1));
    return one == null ? const [] : [one];
  }

  /// Selects the channels with no steps or notes in any pattern.
  void selectUnused() {
    final pats = ref.read(patternsProvider).patterns;
    ref.read(rackSelectionProvider.notifier).set({
      for (final c in state)
        if (!c.isLayer && pats.every((p) => p.channels[c.id]?.isEmpty ?? true)) c.id,
    });
  }

  /// Reorders the rack to [ids] (resolved; unknown ids skipped, missing
  /// channels kept at the end).
  bool applyOrder(List<int> ids) {
    final want = [for (final x in ids) resolve(x)];
    final next = [
      for (final id in want) ?byId(id),
      for (final c in state) if (!want.contains(c.id)) c,
    ];
    state = next;
    return true;
  }

  bool _order(String label, List<ChannelModel> next) {
    final before = [for (final c in state) c.id];
    final after = [for (final c in next) c.id];
    if (listEquals(before, after)) return false;
    return _history.run(_ValueCommand<List<int>>(label, before, after, applyOrder));
  }

  /// Moves the target channels one row up (-1) or down (+1).
  bool moveTargets(int dir) {
    final t = {for (final c in targets()) c.id};
    if (t.isEmpty) return false;
    final list = [...state];
    if (dir < 0) {
      for (var i = 1; i < list.length; i++) {
        if (t.contains(list[i].id) && !t.contains(list[i - 1].id)) {
          final x = list[i - 1];
          list[i - 1] = list[i];
          list[i] = x;
        }
      }
    } else {
      for (var i = list.length - 2; i >= 0; i--) {
        if (t.contains(list[i].id) && !t.contains(list[i + 1].id)) {
          final x = list[i + 1];
          list[i + 1] = list[i];
          list[i] = x;
        }
      }
    }
    return _order(dir < 0 ? 'Move up' : 'Move down', list);
  }

  /// Stable sort of the rack ('Sort by …').
  bool sortBy(RackSort by) {
    final list = [...state];
    final pos = {for (final (i, c) in state.indexed) c.id: i};
    int key(ChannelModel a, ChannelModel b) => switch (by) {
          RackSort.color => a.colorIndex.compareTo(b.colorIndex),
          RackSort.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          RackSort.mixerTrack => a.insert.compareTo(b.insert),
          RackSort.type => a.kind.index.compareTo(b.kind.index),
        };
    list.sort((a, b) {
      final k = key(a, b);
      return k != 0 ? k : pos[a.id]!.compareTo(pos[b.id]!);
    });
    return _order('Sort channels', list);
  }

  bool applyGroup(int rawId, String group) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    _update(id, (c) => c.copyWith(group: group));
    return true;
  }

  /// Alt+G: puts the target channels into a new group "Grupo N" (or takes
  /// them out when they already share one). One undo step.
  bool groupTargets() {
    final t = targets();
    if (t.isEmpty) return false;
    final same = t.first.group.isNotEmpty && t.every((c) => c.group == t.first.group);
    final name = same ? '' : nextGroupName(state.map((c) => c.group));
    return _history.run(_MapCommand<String>(same ? 'Ungroup' : 'Group channels',
        {for (final c in t) c.id: c.group}, {for (final c in t) c.id: name}, applyGroup));
  }

  bool applyColor(int rawId, int colorIndex) {
    final id = resolve(rawId);
    if (byId(id) == null) return false;
    _update(id, (c) => c.copyWith(colorIndex: colorIndex));
    return true;
  }

  bool setColor(int id, int colorIndex) {
    final c = byId(resolve(id));
    if (c == null || c.colorIndex == colorIndex) return false;
    return _history.run(_ValueCommand<int>('Channel colour', c.colorIndex, colorIndex, (x) => applyColor(id, x)));
  }

  /// Channel menu "Cortar a si mesmo": sampler cut group = cut by = a free
  /// group (off again when already set). One undo step.
  bool toggleCutSelf(int id) {
    final c = byId(resolve(id));
    if (c == null || !c.isSampler) return false;
    final g = c.samplerParams[SmP.cutGroup], by = c.samplerParams[SmP.cutBy];
    final on = g != 0 && g == by;
    var to = 0.0;
    if (!on) {
      final used = {
        for (final x in state)
          if (x.isSampler && x.id != c.id) ...[x.samplerParams[SmP.cutGroup], x.samplerParams[SmP.cutBy]],
      };
      to = 1;
      while (used.contains(to) && to < 32) {
        to++;
      }
    }
    return _history.run(CompoundCommand('Cut itself', [
      _ValueCommand<double>('Cut itself', g, to, (x) => applySamplerParam(id, SmP.cutGroup, x)),
      _ValueCommand<double>('Cut itself', by, to, (x) => applySamplerParam(id, SmP.cutBy, x)),
    ]));
  }

  // ---- clone, insert, delete, layers, load sample ----

  Map<int, PatternData> _dataOf(int id) => {
        for (final p in ref.read(patternsProvider).patterns)
          if (p.channels.containsKey(id)) p.id: p.channels[id]!,
      };

  /// Clones [rawId] below itself (settings, steps, notes, properties in
  /// every pattern; new id). One undo step; returns the new id.
  Future<int?> clone(int rawId) async {
    final c = byId(resolve(rawId));
    if (c == null) return null;
    final int id;
    try {
      id = await _cloneOne(_settledModel(c), _insertSwaps.length);
    } on LoadAbandoned {
      return null;
    }
    await _history.runLater(_AddedCommand(this, id));
    return id;
  }

  /// [swaps]: as in [restore].
  Future<int> _cloneOne(ChannelModel c, int swaps) =>
      restore(c.copyWith(solo: false), state.indexWhere((x) => x.id == c.id) + 1, _dataOf(c.id), false, swaps);

  /// Alt+C: clones every target channel (one undo step).
  Future<bool> cloneTargets() async {
    final t = [for (final c in targets()) _settledModel(c)];
    if (t.isEmpty) return false;
    final cmds = <EditCommand>[], swaps = _insertSwaps.length;
    try {
      for (final c in t) {
        cmds.add(_AddedCommand(this, await _cloneOne(c, swaps)));
      }
    } on LoadAbandoned {
      return false;
    }
    return _history.runLater(CompoundCommand('Clone channels', cmds));
  }

  /// Alt+Del: deletes every target channel (one undo step).
  bool removeTargets() {
    endKnobDrag();
    final t = targets();
    if (t.isEmpty) return false;
    final autos = ref.read(automationsProvider.notifier);
    return _history.run(CompoundCommand('Delete channels', [
      for (final c in t)
        RemoveWithAutomationCommand(autos, _RemoveCommand(this, c.id), (x) => x.onChannel && x.a == resolve(c.id)),
    ]));
  }

  /// Adds a channel below [rawId] ('Inserir'): a picked sample or a synth.
  /// One undo step; false when cancelled. Throws [MusianLoadException].
  Future<bool> insertAfter(int rawId, {required bool synth}) async {
    final int id;
    if (synth) {
      id = addSynth();
    } else {
      final path = await ref.read(audioPickerProvider)();
      if (path == null) return false;
      id = await add(path);
    }
    _placeAfter(id, rawId);
    unawaited(_history.runLater(_AddedCommand(this, id)));
    return true;
  }

  /// Moves the fresh channel [id] right below [rawId].
  void _placeAfter(int id, int rawId) {
    final at = state.indexWhere((c) => c.id == resolve(rawId));
    if (at < 0) return;
    final list = [...state]..removeWhere((c) => c.id == id);
    list.insert(at + 1, byId(id)!);
    state = list;
  }

  /// Adds a Layer channel (children: the targets that are not layers). One
  /// undo step; returns its id.
  int addLayer() {
    final kids = [for (final c in targets()) if (!c.isLayer) c.id];
    final id = _engine.addLayerChannel();
    if (id < 0) {
      ref.read(hintProvider.notifier).show('Não foi possível adicionar o Layer');
      return -1;
    }
    final ok = kids.isNotEmpty && _engine.setLayerChildren(id, kids);
    final ch = ChannelModel(
        id: id, name: 'Layer', path: '', kind: ChannelKind.layer,
        layerChildren: ok ? List.unmodifiable(kids) : const [], steps: _cur.dataFor(id).steps);
    _engine.setChannelVolume(id, ch.volume);
    state = [...state, ch];
    unawaited(_history.runLater(_AddedCommand(this, id)));
    return id;
  }

  static const kLayerRejectedHint = 'Um Layer não pode conter a si mesmo';

  bool applyLayerChildren(int rawId, List<int> children) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c == null || !c.isLayer) return false;
    final want = [for (final x in children) resolve(x)];
    if (!_engine.setLayerChildren(id, want)) {
      ref.read(hintProvider.notifier).show(kLayerRejectedHint);
      return false;
    }
    _update(id, (c) => c.copyWith(layerChildren: List.unmodifiable(want)));
    return true;
  }

  /// Layer menu "Filhos: canais selecionados" (one undo step).
  bool setLayerChildren(int layerId, List<int> children) {
    final c = byId(resolve(layerId));
    if (c == null || !c.isLayer || listEquals(c.layerChildren, children)) return false;
    return _history.run(_ValueCommand<List<int>>(
        'Layer children', c.layerChildren, List.of(children), (x) => applyLayerChildren(layerId, x)));
  }

  /// Picks a new sample for sampler [rawId] (one undo step). Throws
  /// [MusianLoadException]; false if cancelled.
  Future<bool> loadSample(int rawId) async {
    final c = byId(resolve(rawId));
    if (c == null || !c.isSampler) return false;
    final path = await ref.read(audioPickerProvider)();
    return path != null && await replaceSample(rawId, path);
  }

  /// Points sampler [rawId] at [path] (one undo step). False if it is not a
  /// sampler or is gone. Throws [MusianLoadException].
  Future<bool> replaceSample(int rawId, String path) async {
    final c = byId(resolve(rawId));
    if (c == null || !await applySample(rawId, path)) return false;
    await _history.runLater(_SampleCommand(this, rawId, c.path, path));
    return true;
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

  /// The channel is out and not back yet.
  bool _out = false;

  @override
  bool apply(ProjectState s) {
    if (_out) return true;
    final r = rack.applyRemove(rack.resolve(id));
    if (r == null) return false;
    _out = true;
    _model = r.$1;
    _index = r.$2;
    _data = r.$3;
    _layers = rack.lastLayerLists;
    return true;
  }

  Map<int, List<int>> _layers = const {};

  @override
  Future<void> revert(ProjectState s) async {
    final m = _model;
    if (m == null || !_out) return;
    await rack.restore(m, _index, _data);
    _out = false;
    rack.restoreLayerLists(_layers);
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

enum RackSort { color, name, mixerTrack, type }

/// Several commands as one undo step (reverted in reverse order).
class CompoundCommand implements EditCommand, PendingCommand {
  CompoundCommand(this.label, this.parts);
  @override
  final String label;
  final List<EditCommand> parts;
  final _done = <EditCommand>[];

  /// The last [revert] got down to this one of [_done]: those before are still
  /// applied.
  int _from = 0;

  @override
  Future<void>? pending;

  @override
  bool apply(ProjectState s) {
    final again = _from == 0 ? parts : _done.sublist(_from);
    _done.removeRange(_from, _done.length);
    _from = 0;
    final waits = <Future<void>>[];
    for (final c in again) {
      if (c.apply(s)) _done.add(c);
      if (c is PendingCommand) {
        if ((c as PendingCommand).pending case final f?) waits.add(f);
      }
    }
    pending = waits.isEmpty ? null : Future.wait(waits);
    return _done.isNotEmpty;
  }

  @override
  Future<void> revert(ProjectState s) async {
    for (_from = _done.length; _from > 0;) {
      await _done[--_from].revert(s);
    }
  }
}

/// Per-channel values set at once ([before] / [after]: channel id -> value).
class _MapCommand<T> implements EditCommand {
  _MapCommand(this.label, this.before, this.after, this.set);
  @override
  final String label;
  final Map<int, T> before, after;
  final bool Function(int, T) set;

  @override
  bool apply(ProjectState s) {
    var any = false;
    for (final e in after.entries) {
      any = set(e.key, e.value) || any;
    }
    return any;
  }

  @override
  void revert(ProjectState s) {
    for (final e in before.entries) {
      set(e.key, e.value);
    }
  }
}

class _StepDataCommand implements EditCommand {
  _StepDataCommand(this.rack, this.id, this.pattern, this.steps0, this.props0, this.steps1, this.props1, this.label);
  final ChannelRack rack;
  final int id, pattern;
  final List<bool> steps0, steps1;
  final Map<int, StepProps> props0, props1;
  @override
  final String label;

  @override
  bool apply(ProjectState s) => rack.applyStepData(id, steps1, props1, pattern: pattern);

  @override
  void revert(ProjectState s) => rack.applyStepData(id, steps0, props0, pattern: pattern);
}

/// A channel the user just added (clone / insert / layer): the first apply
/// is a no-op; undo removes it, redo re-creates it (new id, aliased).
class _AddedCommand implements EditCommand, PendingCommand {
  _AddedCommand(this.rack, this.id);
  final ChannelRack rack;
  final int id;
  bool _first = true;
  ChannelModel? _model;
  int _index = 0;
  Map<int, PatternData> _data = const {};
  Map<int, List<int>> _layers = const {};

  @override
  Future<void>? pending;

  @override
  bool apply(ProjectState s) {
    if (_first) {
      _first = false;
      return rack.byId(id) != null;
    }
    final m = _model;
    if (m == null) return false;
    pending = rack.restore(m, _index, _data).then((_) => rack.restoreLayerLists(_layers));
    return true;
  }

  @override
  void revert(ProjectState s) {
    final r = rack.applyRemove(rack.resolve(id));
    if (r == null) return;
    _model = r.$1;
    _index = r.$2;
    _data = r.$3;
    _layers = rack.lastLayerLists;
  }

  @override
  String get label => 'Add channel';
}

class _SampleCommand implements EditCommand, PendingCommand {
  _SampleCommand(this.rack, this.id, this.from, this.to);
  final ChannelRack rack;
  final int id;
  final String from, to;
  bool _first = true;

  @override
  Future<void>? pending;

  @override
  bool apply(ProjectState s) {
    if (_first) {
      _first = false;
      return true;
    }
    pending = rack.applySample(id, to);
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    await rack.applySample(id, from);
  }

  @override
  String get label => 'Load sample';
}

part of 'channel_rack.dart';

const kInstrumentRejectedHint = 'Não foi possível aplicar o ajuste do instrumento';
const kUnknownInstrumentHint =
    'Este projeto usa um instrumento que esta versão não tem: o canal ficou mudo, com notas e passos guardados';

/// Drum Pads (channel, pad) whose sample is being decoded, one entry a load.
class PadLoading extends Notifier<List<(int, int)>> {
  @override
  List<(int, int)> build() => const [];

  void _add((int, int) x) => state = [...state, x];
  void _drop((int, int) x) => state = [...state]..remove(x);
}

final padLoadingProvider = NotifierProvider<PadLoading, List<(int, int)>>(PadLoading.new);

/// Instrument channels (Kick, Tri Osc, Drum Pads).
extension InstrumentRack on ChannelRack {
  // ---- engine channel ----

  /// An engine channel for instrument [type]; an unknown one gets a silent
  /// channel (an empty layer). Returns what the engine holds of [params].
  (int, List<double>) _newInstrument(String type, List<double> params) {
    final spec = instrumentOfType(type);
    final id = spec == null ? _engine.addLayerChannel() : _engine.addInstrumentChannel(spec.engineType);
    if (id < 0) throw StateError('could not add instrument "$type" ($id)');
    if (spec == null) return (id, params);
    final held = spec.defaults;
    var refused = false;
    for (final (i, v) in normalisedInstrumentParams(spec, params).indexed) {
      if (v == held[i]) continue;
      if (_engine.setInstrumentParam(id, i, v)) {
        held[i] = v;
      } else {
        refused = true;
      }
    }
    if (refused) _say(kInstrumentRejectedHint);
    return (id, List.unmodifiable(held));
  }

  /// Sends the pads' inserts to a fresh Drum Pads channel; returns [pads] with
  /// what the engine holds.
  List<PadModel> _sendPadInserts(int id, List<PadModel> pads) => List.unmodifiable([
        for (final (i, p) in pads.indexed)
          p.insert == -1 || _engine.setPadInsert(id, i, p.insert) ? p : p.withInsert(-1),
      ]);

  /// Decodes the pads' samples into fresh channel [id], which is removed when
  /// one fails or the load is given up.
  Future<void> _sendPadSamples(int id, List<PadModel> pads) async {
    final epoch = _project.loadEpoch;
    try {
      for (final (i, p) in pads.indexed) {
        for (final (k, l) in p.layers.indexed) {
          if (l == null) continue;
          await _engine.setPadLayer(id, i, k, l.path, l.lo, l.hi);
          if (epoch != _project.loadEpoch) throw const LoadAbandoned();
          _project.loadsDone++;
        }
      }
    } catch (_) {
      _engine.removeChannel(id);
      rethrow;
    }
  }

  // ---- add, insert, replace ----

  int _addInstrument(InstrumentSpec spec) {
    final (id, params) = _newInstrument(spec.type, spec.defaults);
    _append(ChannelModel(
      id: id,
      name: spec.name,
      path: '',
      kind: ChannelKind.instrument,
      instrumentType: spec.type,
      instrumentParams: params,
      pads: spec.hasPads ? kEmptyPads : const [],
      steps: _cur.dataFor(id).steps,
    ));
    return id;
  }

  /// Adds a [spec] channel as one undo step; returns its id.
  int addInstrumentUndoable(InstrumentSpec spec) {
    final id = _addInstrument(spec);
    unawaited(_history.runLater(_AddedCommand(this, id)));
    return id;
  }

  /// Adds a [spec] channel below [rawId] (one undo step); returns its id.
  int insertInstrumentAfter(int rawId, InstrumentSpec spec) {
    final id = _addInstrument(spec);
    _placeAfter(id, rawId);
    unawaited(_history.runLater(_AddedCommand(this, id)));
    return id;
  }

  /// Puts [spec] (null = Musian Synth) in channel [rawId]'s place, keeping its
  /// notes, steps, mixer, group and the settings and automations both have.
  /// One undo step.
  bool replaceInstrument(int rawId, InstrumentSpec? spec) {
    final c = byId(resolve(rawId));
    if (c == null || c.isLayer || (spec == null ? c.isSynth : c.instrument == spec)) return false;
    endInstrumentDrag();
    return _history.run(_ReplaceCommand(this, _autos, rawId, spec));
  }

  ChannelModel _replaced(ChannelModel c, InstrumentSpec? spec) {
    final old = c.isSampler ? _baseName(c.path) : (c.isSynth ? kSynthChannelName : c.instrument?.name);
    final out = ChannelModel(
      id: c.id,
      name: c.name == old ? spec?.name ?? kSynthChannelName : c.name,
      path: '',
      kind: spec == null ? ChannelKind.synth : ChannelKind.instrument,
      synthParams: spec == null ? kSynthDefaults : const [],
      instrumentType: spec?.type ?? '',
      instrumentParams: spec?.defaults ?? const [],
      pads: spec?.hasPads ?? false ? kEmptyPads : const [],
      volume: c.volume,
      pan: c.pan,
      mute: c.mute,
      solo: c.solo,
      insert: c.insert,
      misc: c.misc,
      colorIndex: c.colorIndex,
      group: c.group,
      locked: c.locked,
    );
    return out.copyWith(
        samplerParams: List.unmodifiable([
      for (final (i, v) in c.samplerParams.indexed) out.takesSamplerParam(i) ? v : kSamplerDefaults[i],
    ]));
  }

  // ---- params ----

  /// Sets param [param] live (no history). False if rejected.
  bool applyInstrumentParam(int rawId, int param, double v) {
    final id = resolve(rawId);
    final from = instrumentValue(id, param);
    if (from == null || !v.isFinite) return false;
    final x = v.clamp(0.0, 1.0);
    if (x == from) return true;
    if (!_engine.setInstrumentParam(id, param, x)) {
      _say(kInstrumentRejectedHint);
      return false;
    }
    _update(id, (c) => c.copyWith(instrumentParams: List.unmodifiable([...c.instrumentParams]..[param] = x)));
    return true;
  }

  /// Current value of [param]; null when the channel has no such param.
  double? instrumentValue(int rawId, int param) {
    final c = byId(resolve(rawId));
    if (c?.instrument == null || param < 0 || param >= c!.instrumentParams.length) return null;
    return c.instrumentParams[param];
  }

  /// Starts a drag on params of [rawId]. It lives here, not in the widget:
  /// closing the window, undo/redo or deleting the channel end it properly.
  InstrumentDrag beginInstrumentDrag(int rawId) {
    endInstrumentDrag();
    _history.cancelLive = () => endInstrumentDrag(commit: false);
    return _instDrag = InstrumentDrag._(this, rawId);
  }

  /// Closes the open drag: one undo step, or back to the values before it.
  void endInstrumentDrag({bool commit = true}) {
    final d = _instDrag;
    if (d == null || !_mounted) return;
    _instDrag = null;
    _history.cancelLive = null;
    final from = InstrumentPatch(params: d._from);
    final c = byId(resolve(d.channel));
    if (c == null || d._from.isEmpty) return;
    final to = _snapshot(c, from);
    if (mapEquals(to.params, from.params)) return;
    if (!commit) {
      _applyPatch(d.channel, from);
      return;
    }
    // An undo loading audio takes no steps: back to where the drag began.
    if (!_history.run(_PatchCommand(this, d.channel, _labelOf(c, d._from.keys), from, to))) {
      _applyPatch(d.channel, from);
    }
  }

  String _labelOf(ChannelModel c, Iterable<int> params) =>
      params.length == 1 ? c.instrument!.params[params.first].name : 'Instrument parameters';

  /// Undoable change without a drag (wheel notch, double-click reset). With
  /// [join] it extends the previous nudge of the same param, if that is still
  /// the newest undo step.
  bool nudgeInstrumentParam(int rawId, int param, double v, {bool join = false}) {
    final from = instrumentValue(rawId, param);
    if (from == null || !v.isFinite) return false;
    endInstrumentDrag();
    final x = v.clamp(0.0, 1.0);
    if (x == from) return false;
    final last = _instNudge, id = resolve(rawId);
    if (join && last != null && last.at == (id, param) && _revision == _instNudgeRev) {
      if (!applyInstrumentParam(rawId, param, x)) return false;
      last.to = x;
      _history.amended();
    } else {
      final cmd = _InstrumentNudge(this, (id, param), byId(id)!.instrument!.params[param].name, from, x);
      if (!_history.run(cmd)) return false;
      _instNudge = cmd;
    }
    _instNudgeRev = _revision;
    return true;
  }

  /// Sets param [param] as one undo step (choices, switches).
  bool setInstrumentParam(int rawId, int param, double v) => nudgeInstrumentParam(rawId, param, v);

  // ---- patches: presets, pads ----

  /// [c]'s own values of everything [like] holds.
  InstrumentPatch _snapshot(ChannelModel c, InstrumentPatch like) => InstrumentPatch(
        params: {for (final i in like.params.keys) i: c.instrumentParams[i]},
        pads: {for (final i in like.pads.keys) i: c.pads[i]},
      );

  /// Samples of [patch] that channel [c] does not have yet.
  List<(int, int, PadLayer)> _missingSamples(ChannelModel c, InstrumentPatch patch) => [
        for (final e in patch.pads.entries)
          for (final (k, l) in e.value.layers.indexed)
            if (l != null && l.path != c.pads[e.key].layers[k]?.path) (e.key, k, l),
      ];

  void _setPad(int id, int pad, PadModel m) =>
      _update(id, (c) => c.copyWith(pads: List.unmodifiable([...c.pads]..[pad] = m)));

  /// Decodes one sample into the engine and then the model. Returns the pad as
  /// it was right before, or null when the channel is gone (result dropped).
  Future<PadModel?> _loadLayer(int id, int pad, int layer, PadLayer l) async {
    final at = (id, pad);
    final loading = _padLoading.._add(at);
    try {
      await _engine.setPadLayer(id, pad, layer, l.path, l.lo, l.hi);
    } on MusianLoadException {
      if (!_mounted || byId(id) == null) return null;
      rethrow;
    } finally {
      if (_mounted) loading._drop(at);
    }
    final c = _mounted ? byId(id) : null;
    if (c == null) return null;
    _setPad(id, pad, c.pads[pad].withLayer(layer, l));
    return c.pads[pad];
  }

  /// Puts [patch] in the channel; asynchronous only when samples load. The
  /// model follows the engine sample by sample, so a load that fails half-way
  /// can be tried again.
  FutureOr<bool> _applyPatch(int rawId, InstrumentPatch patch) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c?.instrument == null) return false;
    final loads = _missingSamples(c!, patch);
    return loads.isEmpty ? _applyPatchNow(id, patch) : _loadPatch(id, patch, loads);
  }

  Future<bool> _loadPatch(int id, InstrumentPatch patch, List<(int, int, PadLayer)> loads) async {
    final epoch = _project.loadEpoch;
    for (final (pad, k, l) in loads) {
      final was = await _loadLayer(id, pad, k, l);
      if (was == null || epoch != _project.loadEpoch) throw const LoadAbandoned();
      _project.loadsDone++;
    }
    return _applyPatchNow(id, patch);
  }

  /// Everything of [patch] except samples still to decode.
  bool _applyPatchNow(int id, InstrumentPatch patch) {
    final c = byId(id);
    if (c?.instrument == null) return false;
    final params = [...c!.instrumentParams];
    var refused = false;
    patch.params.forEach((i, v) {
      if (params[i] == v) return;
      if (_engine.setInstrumentParam(id, i, v)) {
        params[i] = v;
      } else {
        refused = true;
      }
    });
    final pads = [...c.pads];
    patch.pads.forEach((i, want) {
      if (want.insert != pads[i].insert) {
        if (_engine.setPadInsert(id, i, want.insert)) {
          pads[i] = pads[i].withInsert(want.insert);
        } else {
          refused = true;
        }
      }
      for (final (k, l) in want.layers.indexed) {
        final has = pads[i].layers[k];
        if (has == l || (l != null && has?.path != l.path)) continue;
        final ok = l == null ? _engine.clearPadLayer(id, i, k) : _engine.setPadLayerRange(id, i, k, l.lo, l.hi);
        if (ok) {
          pads[i] = pads[i].withLayer(k, l);
        } else {
          refused = true;
        }
      }
    });
    if (refused) _say(kInstrumentRejectedHint);
    _update(id, (c) => c.copyWith(instrumentParams: List.unmodifiable(params), pads: List.unmodifiable(pads)));
    return true;
  }

  /// One undo step that sets [patchOf] the channel (asked again once samples
  /// are decoded, so edits made meanwhile stay). False when nothing changes or
  /// the channel is gone; throws [MusianLoadException], leaving it as it was.
  Future<bool> _edit(int rawId, String label, InstrumentPatch Function(ChannelModel c) patchOf) async {
    endInstrumentDrag();
    final id = resolve(rawId);
    final c = byId(id);
    if (c?.instrument == null) return false;
    final patch = patchOf(c!);
    final loads = _missingSamples(c, patch);
    if (loads.isEmpty) return _editNow(id, label, patch);
    final before = <int, PadModel>{}; // pads as they were when first touched
    try {
      for (final (pad, k, l) in loads) {
        final was = await _loadLayer(id, pad, k, l);
        if (was == null) return false;
        before.putIfAbsent(pad, () => was);
      }
    } on MusianLoadException {
      if (before.isNotEmpty) {
        try {
          await _applyPatch(id, InstrumentPatch(pads: before));
        } on Exception {
          _say(kUndoIncompleteHint);
        }
      }
      rethrow;
    }
    endInstrumentDrag();
    final now = byId(id)!, want = patchOf(now);
    final from = _snapshot(now, want);
    _applyPatchNow(id, want);
    return _history.runLater(_PatchCommand(this, id, label,
        InstrumentPatch(params: from.params, pads: {...from.pads, ...before}), _snapshot(byId(id)!, want),
        done: true));
  }

  bool _editNow(int id, String label, InstrumentPatch patch) {
    final from = _snapshot(byId(id)!, patch);
    if (mapEquals(from.params, patch.params) && mapEquals(from.pads, patch.pads)) return false;
    return _history.run(_PatchCommand(this, id, label, from, patch));
  }

  /// Loads factory preset or kit [name] (one undo step). A kit empties the
  /// pads' sample slots and keeps their inserts.
  Future<bool> applyInstrumentPreset(int rawId, String name) async {
    final p = byId(resolve(rawId))?.instrument?.presets[name];
    if (p == null) return false;
    return _edit(rawId, 'Instrument preset',
        (c) => InstrumentPatch(params: p.params, pads: {
              for (final (i, x) in c.pads.indexed) i: PadModel(insert: x.insert),
            }));
  }

  /// Puts what [exportInstrument] wrote into the channel (one undo step).
  /// Throws [FormatException] or [MusianLoadException].
  Future<bool> importInstrumentState(int rawId, Map json) async {
    final spec = byId(resolve(rawId))?.instrument;
    if (spec == null) return false;
    final patch = importInstrument(spec, json);
    return _edit(rawId, 'Instrument preset', (_) => patch);
  }

  /// Decodes [path] into sample [layer] of [pad]: the pad then plays its
  /// samples, untuned (one undo step). Throws [MusianLoadException].
  Future<bool> loadPadSample(int rawId, int pad, String path, {int layer = 0}) async {
    if (!_isPad(rawId, pad, layer)) return false;
    return _edit(rawId, 'Load sample', (c) {
      final old = c.pads[pad].layers[layer];
      // A pad that played a piece starts on its samples as they were made.
      final at = pad * PadP.count;
      return InstrumentPatch(
        params: {at + PadP.source: PadP.samples, at + PadP.tune: .5},
        pads: {pad: c.pads[pad].withLayer(layer, old?.withPath(path) ?? PadLayer(path))},
      );
    });
  }

  bool _isPad(int rawId, int pad, int layer) =>
      (byId(resolve(rawId))?.instrument?.hasPads ?? false) &&
      pad >= 0 && pad < kPadCount && layer >= 0 && layer < kPadLayers;

  bool _editPad(int rawId, int pad, String label, PadModel Function(PadModel p) f) {
    if (!_isPad(rawId, pad, 0)) return false;
    endInstrumentDrag();
    final id = resolve(rawId);
    return _editNow(id, label, InstrumentPatch(pads: {pad: f(byId(id)!.pads[pad])}));
  }

  bool clearPadLayer(int rawId, int pad, int layer) =>
      _isPad(rawId, pad, layer) && _editPad(rawId, pad, 'Remove sample', (p) => p.withLayer(layer, null));

  /// Velocities layer [layer] plays for, as one undo step.
  bool setPadLayerRange(int rawId, int pad, int layer, double lo, double hi) {
    if (!_isPad(rawId, pad, layer) || !(lo >= 0 && hi <= 1 && hi - lo >= kPadMinRange)) return false;
    return _editPad(
        rawId, pad, 'Velocity range', (p) => p.withLayer(layer, p.layers[layer]?.withRange(lo, hi)));
  }

  /// Shares the velocities evenly between the pad's samples, in slot order.
  bool splitPadLayers(int rawId, int pad) => _editPad(rawId, pad, 'Velocity range', (p) {
        final n = p.layers.nonNulls.length;
        var i = 0;
        return PadModel(insert: p.insert, layers: List.unmodifiable([
          for (final l in p.layers) l?.withRange(i / n, ++i / n),
        ]));
      });

  /// Mixer insert of [pad]; -1 = the channel's.
  bool setPadInsert(int rawId, int pad, int insert) =>
      insert >= -1 && insert < kInsertCount && _editPad(rawId, pad, 'Route pad', (p) => p.withInsert(insert));

  void previewPad(int id, int pad, double velocity) => _engine.previewPad(resolve(id), pad, velocity);
}

/// An open drag on instrument params (see [InstrumentRack.beginInstrumentDrag]).
/// Once ended or cancelled, by anyone, [set] and [end] do nothing.
class InstrumentDrag {
  InstrumentDrag._(this._rack, this.channel);
  final ChannelRack _rack;
  final int channel;
  final _from = <int, double>{};

  bool get active => identical(_rack._instDrag, this);

  void set(int param, double v) {
    if (!active) return;
    final before = _rack.instrumentValue(channel, param);
    if (before == null) return;
    _from.putIfAbsent(param, () => before);
    _rack.applyInstrumentParam(channel, param, v);
  }

  /// Records the drag as one undo step.
  void end() {
    if (active) _rack.endInstrumentDrag();
  }

  /// [end] for a widget that goes away: after the tree has settled.
  void endLater() => Future.microtask(end);
}

class _InstrumentNudge implements EditCommand {
  _InstrumentNudge(this.rack, this.at, this.label, this.from, this.to);
  final ChannelRack rack;
  final (int, int) at; // channel, param
  final double from;
  double to;
  @override
  final String label;

  @override
  bool apply(ProjectState s) => rack.applyInstrumentParam(at.$1, at.$2, to);

  @override
  void revert(ProjectState s) => rack.applyInstrumentParam(at.$1, at.$2, from);
}

/// [done]: the first apply finds it already in the project (samples decoded).
class _PatchCommand implements EditCommand, PendingCommand {
  _PatchCommand(this.rack, this.id, this.label, this.from, this.to, {this.done = false});
  final ChannelRack rack;
  final int id;
  final InstrumentPatch from, to;
  bool done;
  @override
  final String label;

  @override
  Future<void>? pending;

  @override
  bool apply(ProjectState s) {
    pending = null;
    if (done) {
      done = false;
      return true;
    }
    final r = rack._applyPatch(id, to);
    if (r is bool) return r;
    pending = r;
    return true;
  }

  @override
  FutureOr<void> revert(ProjectState s) {
    final r = rack._applyPatch(id, from);
    if (r is Future<bool>) return r.then((_) {});
  }
}

/// Another instrument in a channel's place. The new channel is made before the
/// old one goes, so a failure leaves the old one.
class _ReplaceCommand implements EditCommand {
  _ReplaceCommand(this.rack, this.autos, this.id, this.spec);
  final ChannelRack rack;
  final Automations autos;
  final int id;
  final InstrumentSpec? spec;

  ChannelModel? _old;
  List<TakenAutomation> _taken = const [];

  /// The old channel is out and not back yet.
  bool _out = false;

  /// Puts [next] in the place of the channel [m] that is there now.
  void _swapOut(ChannelModel m, int next) {
    rack.applyRemove(m.id);
    rack.restoreLayerLists({
      for (final e in rack.lastLayerLists.entries) e.key: [for (final x in e.value) x == m.id ? next : x],
    });
  }

  bool _on(AutoTarget t) => t.onChannel && t.a == rack.resolve(id);

  /// The new instrument has [t] too.
  bool _keeps(AutoTarget t) => switch (t.kind) {
        kAutoSynthParam || kAutoInstrumentParam => false,
        kAutoModX || kAutoModY => spec?.hasIns ?? false,
        kAutoLevelModX || kAutoLevelModY => spec != null,
        _ => true,
      };

  @override
  bool apply(ProjectState s) {
    if (_out) return true;
    final c = rack.byId(rack.resolve(id));
    if (c == null) return false;
    final taken = autos.takeWhere(_on);
    final int next;
    try {
      next = rack.restoreNow(rack._replaced(c, spec), rack._indexOf(c.id) + 1, rack._dataOf(c.id));
    } on StateError {
      autos.restore(taken);
      return false;
    }
    _old = c;
    _taken = taken;
    _swapOut(c, next);
    autos.restore([for (final t in taken) if (_keeps(t.model.target)) t]);
    _out = true;
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    final now = rack.byId(rack.resolve(id));
    if (now == null || !_out) return;
    final back = await rack.restore(_old!.copyWith(id: now.id), rack._indexOf(now.id) + 1, rack._dataOf(now.id));
    final kept = autos.takeWhere((t) => t.onChannel && (t.a == now.id || t.a == back));
    assert(kept.length <= _taken.length);
    _swapOut(now, back);
    autos.restore(_taken);
    _out = false;
  }

  @override
  String get label => 'Replace instrument';
}

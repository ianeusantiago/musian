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
    endKnobDrag();
    return _history.run(_ReplaceCommand(this, _autos, rawId, spec));
  }

  /// An engine channel of [spec] (null = Musian Synth) with [params] and the
  /// samples of [pads], in no rack yet; and the params it holds.
  Future<(int, List<double>)> _makeReady(InstrumentSpec? spec, List<double> params, List<PadModel> pads) async {
    if (spec == null) {
      final id = _newSynth();
      return (id, _sendSynthParams(id, params));
    }
    final made = _newInstrument(spec.type, params);
    if (pads.any((p) => p.hasSamples)) await _sendPadSamples(made.$1, pads);
    return made;
  }

  /// Opens a preset of instrument [type] (or [kSynthType]), [json] as
  /// [exportInstrument] writes it, as one undo step: in channel [channel],
  /// whose instrument it replaces if that is another one, or in a new channel
  /// (null). Its samples are decoded first, so a failure changes nothing. Returns
  /// the channel; -1 when it is gone or takes no instrument. Throws
  /// [FormatException] or [MusianLoadException].
  Future<int> openInstrumentPreset(String type, Map json, {int? channel}) async {
    final spec = instrumentOfType(type);
    if (spec == null && type != kSynthType) return -1;
    final patch = spec == null ? null : importInstrument(spec, json);
    final params = patch == null
        ? normalisedSynthParams(instrumentParamsFromJson(json['params']))
        : List<double>.unmodifiable(patch.params.values);
    // Where a preset's pads went in the Mixer was another project's matter.
    final pads = List<PadModel>.unmodifiable([for (final p in patch?.pads.values ?? const <PadModel>[]) p.withInsert(-1)]);
    ChannelModel? taker() {
      final c = byId(resolve(channel!));
      return c == null || c.isLayer ? null : c;
    }

    if (channel != null) {
      final c = taker();
      if (c == null) return -1;
      if (spec != null && c.instrument == spec) {
        await importInstrumentState(channel, json);
        return _mounted && taker() != null ? resolve(channel) : -1;
      }
      if (spec == null && c.isSynth) {
        return listEquals(c.synthParams, params) || _setSynthParams(channel, params) ? c.id : -1;
      }
    }
    endKnobDrag();
    if (_history.busy) await _history.settled();
    final gen = _project.generation;
    final int made;
    final List<double> held;
    try {
      (made, held) = await _makeReady(spec, params, pads);
    } on LoadAbandoned {
      return -1;
    }
    if (!_mounted) return -1;
    if (gen != _project.generation || (channel != null && taker() == null)) {
      _engine.removeChannel(made);
      return -1;
    }
    if (channel == null) {
      final id = _putBack(
          made,
          ChannelModel(
            id: made,
            name: spec?.name ?? kSynthChannelName,
            path: '',
            kind: spec == null ? ChannelKind.synth : ChannelKind.instrument,
            synthParams: spec == null ? held : const [],
            instrumentType: spec?.type ?? '',
            instrumentParams: spec == null ? const [] : held,
            pads: pads,
            steps: _cur.dataFor(made).steps,
          ),
          _atEnd,
          null,
          false);
      _selectIfNone(id);
      await _history.runLater(_AddedCommand(this, id));
      return id;
    }
    final cmd = _ReplaceCommand(this, _autos, channel, spec, params: held, pads: pads, made: made);
    if (await _history.runLater(cmd)) return resolve(channel);
    if (_mounted) _engine.removeChannel(made);
    return -1;
  }

  ChannelModel _replaced(ChannelModel c, InstrumentSpec? spec, {List<double>? params, List<PadModel>? pads}) {
    final old = c.isSampler ? _baseName(c.path) : (c.isSynth ? kSynthChannelName : c.instrument?.name);
    final out = ChannelModel(
      id: c.id,
      name: c.name == old ? spec?.name ?? kSynthChannelName : c.name,
      path: '',
      kind: spec == null ? ChannelKind.synth : ChannelKind.instrument,
      synthParams: spec == null ? params ?? kSynthDefaults : const [],
      instrumentType: spec?.type ?? '',
      instrumentParams: spec == null ? const [] : params ?? spec.defaults,
      pads: spec?.hasPads ?? false ? pads ?? kEmptyPads : const [],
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
    final from = knobValue(id, ChannelParam.instrument(param));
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

  /// Sets param [param] as one undo step (choices, switches).
  bool setInstrumentParam(int rawId, int param, double v) =>
      nudgeKnob(rawId, ChannelParam.instrument(param), v);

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

  /// Puts [patch] in the channel; asynchronous only when samples load, which
  /// come last: what is edited meanwhile stays. The model follows the engine
  /// sample by sample, so a load that fails half-way can be tried again.
  FutureOr<bool> _applyPatch(int rawId, InstrumentPatch patch) {
    final id = resolve(rawId);
    final c = byId(id);
    if (c?.instrument == null) return false;
    final loads = _missingSamples(c!, patch);
    final ok = _applyPatchNow(id, patch);
    return loads.isEmpty ? ok : _loadAll(id, loads);
  }

  Future<bool> _loadAll(int id, List<(int, int, PadLayer)> loads) async {
    final epoch = _project.loadEpoch;
    for (final (pad, k, l) in loads) {
      final was = await _loadLayer(id, pad, k, l);
      if (was == null || epoch != _project.loadEpoch) throw const LoadAbandoned();
      _project.loadsDone++;
      _setByStep(id, pad, k, l);
    }
    return true;
  }

  /// An undo step put [l] in a slot: if an edit still running landed a sample
  /// there, [l] is what that edit found.
  void _setByStep(int id, int pad, int layer, PadLayer? l) {
    final e = _landing;
    if (e == null || e.channel != id) return;
    if (e.slots[(pad, layer)] case (_, final landed)?) e.slots[(pad, layer)] = (l, landed);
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
        if (l != null && has?.path != l.path) continue;
        _setByStep(id, i, k, l);
        if (has == l) continue;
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

  /// [m] as its undo steps know it: without the samples that landed for an edit
  /// still running, which has no step yet.
  ChannelModel _settledModel(ChannelModel m) {
    final l = _landing;
    if (l == null || l.channel != m.id) return m;
    final pads = [...m.pads];
    for (final MapEntry(key: (pad, k), value: (old, landed)) in l.slots.entries) {
      if (pads[pad].layers[k] == landed) pads[pad] = pads[pad].withLayer(k, old);
    }
    return m.copyWith(pads: List.unmodifiable(pads));
  }

  /// One undo step that sets [patchOf] the channel (asked again once samples
  /// are decoded, so edits made meanwhile stay). False when nothing changes or
  /// the channel is gone; throws [MusianLoadException], leaving it as it was.
  /// Runs after the edits asked for before it, so none sees or puts back the
  /// samples of another half-way. [pad] shows as loading while it waits.
  Future<bool> _edit(int rawId, String label, InstrumentPatch Function(ChannelModel c) patchOf, {int? pad}) {
    endKnobDrag();
    final spec = byId(resolve(rawId))?.instrument;
    final last = _lastEdit;
    final Future<bool> work;
    if (last == null) {
      work = _editInTurn(rawId, spec, label, patchOf);
    } else {
      final at = pad == null ? null : (resolve(rawId), pad);
      if (at != null) _padLoading._add(at);
      work = last.then((_) {
        if (at != null && _mounted) _padLoading._drop(at);
        return _editInTurn(rawId, spec, label, patchOf);
      });
    }
    late final Future<void> turn;
    turn = work.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_lastEdit, turn)) _lastEdit = null;
    });
    _lastEdit = turn;
    return work;
  }

  /// [spec]: what the patch is for; another instrument there by now drops it.
  Future<bool> _editInTurn(
      int rawId, InstrumentSpec? spec, String label, InstrumentPatch Function(ChannelModel c) patchOf) async {
    if (!_mounted) return false;
    // An undo or redo still loading may bring other samples: this comes after.
    if (_history.busy) await _history.settled();
    ChannelModel? live(int id) => _mounted ? byId(id) : null;
    if (!_mounted) return false;
    final id = resolve(rawId);
    if (spec == null || live(id)?.instrument != spec) return false;
    final slots = <(int, int), (PadLayer?, PadLayer)>{};
    _landing = (channel: id, slots: slots);
    try {
      while (true) {
        final c = live(id);
        if (c == null) return false;
        final loads = _missingSamples(c, patchOf(c));
        if (loads.isEmpty) break;
        for (final (pad, k, l) in loads) {
          final was = await _loadLayer(id, pad, k, l);
          if (was == null) return false;
          slots[(pad, k)] = (was.layers[k], l);
        }
        // An undo or a pad edit made meanwhile may have taken some out: look
        // again.
        if (_history.busy) await _history.settled();
      }
      final now = byId(id)!, want = patchOf(now);
      final from = _snapshot(_settledModel(now), want);
      _applyPatchNow(id, want);
      final to = _snapshot(byId(id)!, want);
      if (mapEquals(from.params, to.params) && mapEquals(from.pads, to.pads)) return false;
      final params = {...from.params};
      // A knob held meanwhile stays held: its own step begins at the new value.
      if (_knobDrag case final d? when resolve(d.channel) == id && d.param._kind == _ParamKind.instrument) {
        if (to.params[d.param.index] case final v?) {
          params[d.param.index] = d.from;
          d.from = v;
        }
      }
      final cmd = _PatchCommand(this, id, label, InstrumentPatch(params: params, pads: from.pads), to, done: true);
      return await _history.runLater(cmd);
    } on MusianLoadException {
      if (live(id) case final now? when slots.isNotEmpty) {
        final old = _settledModel(now);
        try {
          await _applyPatch(id, InstrumentPatch(pads: {for (final (pad, _) in slots.keys) pad: old.pads[pad]}));
        } on Exception {
          _say(kUndoIncompleteHint);
        }
      }
      rethrow;
    } finally {
      _landing = null;
    }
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

  /// Puts what [exportInstrument] wrote into the channel (one undo step); its
  /// pads keep their inserts.
  /// Throws [FormatException] or [MusianLoadException].
  Future<bool> importInstrumentState(int rawId, Map json) async {
    final spec = byId(resolve(rawId))?.instrument;
    if (spec == null) return false;
    final patch = importInstrument(spec, json);
    return _edit(rawId, 'Instrument preset', (c) => InstrumentPatch(params: patch.params, pads: {
          for (final MapEntry(key: i, value: p) in patch.pads.entries) i: p.withInsert(c.pads[i].insert),
        }));
  }

  /// Decodes [path] into sample [layer] of [pad]: the pad then plays its
  /// samples, and one that did not before plays them whole and untuned (one
  /// undo step). Throws [MusianLoadException].
  Future<bool> loadPadSample(int rawId, int pad, String path, {int layer = 0}) async {
    if (!_isPad(rawId, pad, layer)) return false;
    return _edit(rawId, 'Load sample', (c) {
      final old = c.pads[pad].layers[layer];
      final at = pad * PadP.count;
      return InstrumentPatch(
        params: {
          at + PadP.source: PadP.samples,
          // Tune and decay were the piece's; a short decay would cut the sample.
          if (padSource(c.instrumentParams, pad) != kPadSamplesSource) ...{at + PadP.tune: .5, at + PadP.decay: .5},
        },
        pads: {pad: c.pads[pad].withLayer(layer, old?.withPath(path) ?? PadLayer(path))},
      );
    }, pad: pad);
  }

  bool _isPad(int rawId, int pad, int layer) =>
      (byId(resolve(rawId))?.instrument?.hasPads ?? false) &&
      pad >= 0 && pad < kPadCount && layer >= 0 && layer < kPadLayers;

  bool _editPad(int rawId, int pad, String label, PadModel Function(PadModel p) f) {
    if (!_isPad(rawId, pad, 0)) return false;
    endKnobDrag();
    final id = resolve(rawId);
    // A sample that landed for an import still running is not part of this
    // step; the import decodes it again if this takes it out.
    final from = _settledModel(byId(id)!).pads[pad], to = f(from);
    if (from == to) return false;
    return _history.run(_PatchCommand(
        this, id, label, InstrumentPatch(pads: {pad: from}), InstrumentPatch(pads: {pad: to})));
  }

  bool clearPadLayer(int rawId, int pad, int layer) =>
      _isPad(rawId, pad, layer) && _editPad(rawId, pad, 'Remove sample', (p) => p.withLayer(layer, null));

  /// Velocities layer [layer] plays for, as one undo step.
  bool setPadLayerRange(int rawId, int pad, int layer, double lo, double hi) {
    if (!_isPad(rawId, pad, layer) || !(lo >= 0 && hi <= 1 && hi - lo >= kPadMinRange - 1e-9)) return false;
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
class _ReplaceCommand implements EditCommand, PendingCommand {
  _ReplaceCommand(this.rack, this.autos, this.id, this.spec, {this.params, this.pads, this.made});
  final ChannelRack rack;
  final Automations autos;
  final int id;
  final InstrumentSpec? spec;

  /// Of a preset; null = the instrument's defaults.
  final List<double>? params;
  final List<PadModel>? pads;

  /// The engine channel the first [apply] puts in, with the samples of [pads]
  /// already decoded; null = made then.
  int? made;

  @override
  Future<void>? pending;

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

  /// The new instrument has [t] too.
  bool _keeps(AutoTarget t) => switch (t.kind) {
        kAutoSynthParam || kAutoInstrumentParam => false,
        kAutoModX || kAutoModY => spec?.hasIns ?? false,
        kAutoLevelModX || kAutoLevelModY => spec != null,
        _ => true,
      };

  @override
  bool apply(ProjectState s) {
    pending = null;
    if (_out) return true;
    final c = rack.byId(rack.resolve(id));
    if (c == null) return false;
    final next = rack._replaced(c, spec, params: params, pads: pads);
    final at = rack._indexOf(c.id) + 1, data = rack._dataOf(c.id);
    if (made case final ready?) {
      made = null;
      _swap(c, () => rack._putBack(ready, next, at, data, true));
      return true;
    }
    if (next.pads.any((p) => p.hasSamples)) {
      pending = rack.restore(next, at, data).then((id) => _swap(c, () => id));
      return true;
    }
    try {
      _swap(c, () => rack.restoreNow(next, at, data));
    } on StateError {
      return false;
    }
    return true;
  }

  /// [c] goes out and what [put] adds comes in.
  void _swap(ChannelModel c, int Function() put) {
    final taken = autos.takeWhere((t) => t.onChannel && t.a == c.id);
    final int next;
    try {
      next = put();
    } catch (_) {
      autos.restore(taken);
      rethrow;
    }
    _old = rack._settledModel(c);
    _taken = taken;
    _swapOut(c, next);
    autos.restore([for (final t in taken) if (_keeps(t.model.target)) t]);
    _out = true;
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
  String get label => params == null ? 'Replace instrument' : 'Instrument preset';
}

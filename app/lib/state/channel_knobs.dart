part of 'channel_rack.dart';

enum _ParamKind { volume, pan, sampler, misc, synth, instrument }

/// Address of one continuous setting of a channel: what a knob turns.
@immutable
class ChannelParam {
  const ChannelParam._(this._kind, [this.index = 0]);

  /// Sampler or INS setting (see `kAllSamplerParams`).
  const ChannelParam.sampler(int n) : this._(_ParamKind.sampler, n);
  const ChannelParam.misc(int n) : this._(_ParamKind.misc, n);
  const ChannelParam.synth(int n) : this._(_ParamKind.synth, n);
  const ChannelParam.instrument(int n) : this._(_ParamKind.instrument, n);
  static const volume = ChannelParam._(_ParamKind.volume);
  static const pan = ChannelParam._(_ParamKind.pan);
  static const pitch = ChannelParam.sampler(SmP.pitchCents);

  final _ParamKind _kind;
  final int index;

  @override
  bool operator ==(Object other) => other is ChannelParam && other._kind == _kind && other.index == index;
  @override
  int get hashCode => Object.hash(_kind, index);

  /// Its value in [c]; null when [c] has no such setting.
  double? of(ChannelModel c) => switch (_kind) {
        _ParamKind.volume => c.volume,
        _ParamKind.pan => c.pan,
        _ParamKind.sampler => c.takesSamplerParam(index) ? c.samplerParams.elementAtOrNull(index) : null,
        _ParamKind.misc => c.misc.elementAtOrNull(index),
        _ParamKind.synth => c.isSynth ? c.synthParams.elementAtOrNull(index) : null,
        _ParamKind.instrument => c.instrument == null ? null : c.instrumentParams.elementAtOrNull(index),
      };

  /// Its range, default and undo label in [c] (which has it).
  ({double min, double max, double initial, String label}) rangeIn(ChannelModel c) {
    switch (_kind) {
      case _ParamKind.volume:
        return (min: 0, max: kChannelMaxVolume, initial: kChannelDefaultVolume, label: 'Channel volume');
      case _ParamKind.pan:
        return (min: -1, max: 1, initial: 0, label: 'Channel pan');
      case _ParamKind.sampler:
        final s = kAllSamplerParams[index];
        return (min: s.min, max: s.max, initial: s.defaultValue, label: s.name);
      case _ParamKind.misc:
        final s = kMiscParams[index];
        return (min: s.min, max: s.max, initial: s.defaultValue, label: s.name);
      case _ParamKind.synth:
        return (min: 0, max: 1, initial: kSynthParams[index].defaultValue, label: 'Synth parameter');
      case _ParamKind.instrument:
        final s = c.instrument!.params[index];
        return (min: 0, max: 1, initial: s.defaultValue, label: s.name);
    }
  }

  /// Automation target and name of the setting in [c]; null = none.
  (AutoTarget, String)? automationIn(ChannelModel c) {
    final found = switch (_kind) {
      _ParamKind.volume => (kAutoChannelVolume, 'Volume'),
      _ParamKind.pan => (kAutoChannelPan, 'Pan'),
      _ParamKind.synth => (kAutoSynthParam, kSynthParams[index].name),
      _ParamKind.instrument => (kAutoInstrumentParam, c.instrument!.params[index].name),
      _ParamKind.sampler when index == SmP.pitchCents => (kAutoChannelPitch, 'Pitch'),
      _ParamKind.sampler when index == insFilter(InsP.modX) => (kAutoModX, 'Mod X'),
      _ParamKind.sampler when index == insFilter(InsP.modY) => (kAutoModY, 'Mod Y'),
      _ParamKind.sampler => null,
      _ParamKind.misc => switch (index) {
          MiP.levelPan => (kAutoLevelPan, 'Nível ${kMiscParams[index].name}'),
          MiP.levelVol => (kAutoLevelVol, 'Nível ${kMiscParams[index].name}'),
          MiP.levelModX => (kAutoLevelModX, 'Nível ${kMiscParams[index].name}'),
          MiP.levelModY => (kAutoLevelModY, 'Nível ${kMiscParams[index].name}'),
          _ => null,
        },
    };
    if (found == null) return null;
    final (kind, name) = found;
    final numbered = _kind == _ParamKind.synth || _kind == _ParamKind.instrument;
    return (AutoTarget(kind, c.id, numbered ? index : 0), name);
  }
}

/// Gestures on [ChannelParam]s, one undo step each (as [Mixer.beginFxDrag]).
extension ChannelKnobs on ChannelRack {
  /// Sets [p] with no undo step (a gesture's own command follows).
  bool applyKnob(int rawId, ChannelParam p, double v) => _applyKnob(rawId, p, v);

  bool _applyKnob(int rawId, ChannelParam p, double v) => switch (p._kind) {
        _ParamKind.volume => applyVolume(rawId, v),
        _ParamKind.pan => applyPan(rawId, v),
        _ParamKind.sampler => applySamplerParam(rawId, p.index, v),
        _ParamKind.misc => applyMiscParam(rawId, p.index, v),
        _ParamKind.synth => applySynthParam(rawId, p.index, v),
        _ParamKind.instrument => applyInstrumentParam(rawId, p.index, v),
      };

  /// Current value of [p]; null when the channel is gone or has no such param.
  double? knobValue(int rawId, ChannelParam p) {
    final c = byId(resolve(rawId));
    return c == null ? null : p.of(c);
  }

  /// Starts a drag; null when the channel has no [p]. It lives here, not in the
  /// widget: closing the window, undo/redo or deleting the channel end it
  /// properly.
  ChannelKnobDrag? beginKnobDrag(int rawId, ChannelParam p) {
    endKnobDrag();
    _history.closeTurn(); // it may be of this control
    final from = knobValue(rawId, p);
    if (from == null) return null;
    _history.cancelLive = () => endKnobDrag(commit: false);
    return _knobDrag = ChannelKnobDrag._(this, rawId, p, from);
  }

  /// Closes the open drag, if any: one undo step, or back to the value before.
  void endKnobDrag({bool commit = true}) {
    final d = _knobDrag;
    if (d == null || !_mounted) return;
    _knobDrag = null;
    _history.cancelLive = null;
    final to = knobValue(d.channel, d.param);
    if (to == null || to == d.from) return;
    // An undo loading audio takes no steps: back to where the drag began.
    if (!commit || !_runKnob(_knobCommand(d.channel, d.param, d.from, to))) {
      _applyKnob(d.channel, d.param, d.from);
    }
  }

  /// [endKnobDrag] if the open drag moves [t].
  void endKnobDragOf(AutoTarget t) {
    final d = _knobDrag, c = d == null ? null : byId(resolve(d.channel));
    if (c != null && d!.param.automationIn(c)?.$1 == t) endKnobDrag();
  }

  _KnobCommand _knobCommand(int rawId, ChannelParam p, double from, double to) => _KnobCommand(
      rawId, p, p.rangeIn(byId(resolve(rawId))!).label, from, to, (v) => _applyKnob(rawId, p, v), [
        ControlPart(p.automationIn(byId(resolve(rawId))!)?.$1 ?? (resolve(rawId), p),
            before: from, read: () => knobValue(rawId, p), write: (v) => _applyKnob(rawId, p, v as double)),
      ]);

  bool _runKnob(_KnobCommand cmd) {
    if (!_history.run(cmd)) return false;
    if (cmd.param._kind == _ParamKind.misc) _checkNoteFx(resolve(cmd.id));
    return true;
  }

  /// Undoable change without a drag (wheel notch, double-click reset). With
  /// [join] it extends the previous nudge of the same param, if that is still
  /// the newest undo step.
  bool nudgeKnob(int rawId, ChannelParam p, double v, {bool join = false}) {
    endKnobDrag();
    final id = resolve(rawId), from = knobValue(id, p);
    if (from == null || !v.isFinite) return false;
    final last = _knobNudge;
    if (join && last != null && last.id == id && last.param == p && _revision == _knobNudgeRev) {
      if (!_applyKnob(id, p, v)) return false;
      final to = knobValue(id, p)!;
      if (to == from) return false;
      last.to = to;
      _history.amended();
    } else {
      // Applied first: the setting clamps, and rounds when it is whole.
      if (!_applyKnob(id, p, v)) return false;
      final to = knobValue(id, p)!;
      if (to == from) return false;
      final cmd = _knobCommand(id, p, from, to);
      if (!_runKnob(cmd)) {
        _applyKnob(id, p, from);
        return false;
      }
      _knobNudge = cmd;
    }
    _knobNudgeRev = _revision;
    return true;
  }
}

/// An open drag (see [ChannelKnobs.beginKnobDrag]). Once ended or cancelled, by
/// anyone, [set] and [end] do nothing.
class ChannelKnobDrag {
  ChannelKnobDrag._(this._rack, this.channel, this.param, this.from);
  final ChannelRack _rack;
  final int channel;
  final ChannelParam param;

  /// Where its undo step goes back to.
  double from;

  bool get active => identical(_rack._knobDrag, this);

  void set(double v) {
    if (active) _rack._applyKnob(channel, param, v);
  }

  /// Records the drag as one undo step.
  void end() {
    if (active) _rack.endKnobDrag();
  }

  /// [end] for a widget that goes away: after the tree has settled.
  void endLater() => Future.microtask(end);
}

class _KnobCommand implements ControlMove {
  _KnobCommand(this.id, this.param, this.label, this.from, this.to, this.set, this.controls);
  @override
  final List<ControlPart> controls;
  final int id;
  final ChannelParam param;
  final double from;
  double to;
  final bool Function(double) set;
  @override
  final String label;

  @override
  bool apply(ProjectState s) => set(to);

  @override
  void revert(ProjectState s) => set(from);
}

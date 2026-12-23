part of 'channel_rack.dart';

/// The channel's own knobs, in the rack row and the settings window.
enum ChannelKnobParam {
  volume(0, kChannelMaxVolume, kChannelDefaultVolume, 'Channel volume'),
  pan(-1, 1, 0, 'Channel pan'),
  pitch(-200, 200, 0, 'Pitch');

  const ChannelKnobParam(this.min, this.max, this.defaultValue, this.label);
  final double min, max, defaultValue;

  /// Of its undo steps.
  final String label;

  double of(ChannelModel c) => switch (this) {
        volume => c.volume,
        pan => c.pan,
        pitch => c.samplerParams[SmP.pitchCents],
      };
}

/// Gestures on [ChannelKnobParam]s, one undo step each (as [Mixer.beginFxDrag]).
extension ChannelKnobs on ChannelRack {
  bool _applyKnob(int rawId, ChannelKnobParam p, double v) => switch (p) {
        ChannelKnobParam.volume => applyVolume(rawId, v),
        ChannelKnobParam.pan => applyPan(rawId, v),
        ChannelKnobParam.pitch => applySamplerParam(rawId, SmP.pitchCents, v),
      };

  /// Starts a drag. It lives here, not in the widget: closing the window,
  /// undo/redo or deleting the channel end it properly.
  ChannelKnobDrag? beginKnobDrag(int rawId, ChannelKnobParam p) {
    endDrags();
    final c = byId(resolve(rawId));
    if (c == null) return null;
    _history.cancelLive = () => _endKnobDrag(commit: false);
    return _knobDrag = ChannelKnobDrag._(this, rawId, p, p.of(c));
  }

  /// Closes the open drag on a knob of a channel or an instrument, if any, as
  /// one undo step.
  void endDrags() {
    endInstrumentDrag();
    _endKnobDrag();
  }

  void _endKnobDrag({bool commit = true}) {
    final d = _knobDrag;
    if (d == null || !_mounted) return;
    _knobDrag = null;
    _history.cancelLive = null;
    final c = byId(resolve(d.channel));
    if (c == null) return;
    final to = d.param.of(c);
    if (to == d.from) return;
    // An undo loading audio takes no steps: back to where the drag began.
    if (!commit || !_history.run(_knobCommand(d.channel, d.param, d.from, to))) {
      _applyKnob(d.channel, d.param, d.from);
    }
  }

  _KnobCommand _knobCommand(int rawId, ChannelKnobParam p, double from, double to) =>
      _KnobCommand(rawId, p, from, to, (v) => _applyKnob(rawId, p, v));

  /// Undoable change without a drag (wheel notch, double-click reset). With
  /// [join] it extends the previous nudge of the same knob, if that is still
  /// the newest undo step.
  bool nudgeKnob(int rawId, ChannelKnobParam p, double v, {bool join = false}) {
    endDrags();
    final id = resolve(rawId), c = byId(id);
    if (c == null || !v.isFinite) return false;
    final from = p.of(c), to = v.clamp(p.min, p.max);
    if (from == to) return false;
    final last = _knobNudge;
    if (join && last != null && last.id == id && last.param == p && _revision == _knobNudgeRev) {
      if (!_applyKnob(id, p, to)) return false;
      last.to = to;
      _history.amended();
    } else {
      final cmd = _knobCommand(id, p, from, to);
      if (!_history.run(cmd)) return false;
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
  final ChannelKnobParam param;
  final double from;

  bool get active => identical(_rack._knobDrag, this);

  void set(double v) {
    if (active) _rack._applyKnob(channel, param, v);
  }

  /// Records the drag as one undo step.
  void end() {
    if (active) _rack._endKnobDrag();
  }

  /// [end] for a widget that goes away: after the tree has settled.
  void endLater() => Future.microtask(end);
}

class _KnobCommand implements EditCommand {
  _KnobCommand(this.id, this.param, this.from, this.to, this.set);
  final int id;
  final ChannelKnobParam param;
  final double from;
  double to;
  final bool Function(double) set;
  @override
  String get label => param.label;

  @override
  bool apply(ProjectState s) => set(to);

  @override
  void revert(ProjectState s) => set(from);
}

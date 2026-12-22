import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import '../ui/windows/window_manager.dart';
import 'automation.dart';
import 'effects.dart';
import 'hint.dart';
import 'history.dart';
import 'project_state.dart';

/// Insert 0 = Master, 1..32 = Insert 1..32.
const kInsertCount = 33;
const kInsertDefaultVolume = 0.8;
const kInsertMaxVolume = 1.25;
const kEqMinFreq = 20.0, kEqMaxFreq = 20000.0, kEqMaxGain = 18.0;

/// Meter fall-off: full scale to zero in this time.
const kMeterFallMs = 300.0;

@immutable
class EqBand {
  const EqBand(this.freq, this.gain);
  final double freq;
  final double gain;
}

const kEqDefaults = [EqBand(100, 0), EqBand(1000, 0), EqBand(8000, 0)];

const kSendMaxLevel = 1.25;
const kLoopHint = 'Esse envio criaria um loop';

/// One link from an insert to another (1..32). [sidechain]: no audio, only
/// feeds the destination's sidechain input (level stored as 0).
@immutable
class SendLink {
  const SendLink(this.level, {this.sidechain = false});
  final double level;
  final bool sidechain;

  @override
  bool operator ==(Object other) =>
      other is SendLink && other.level == level && other.sidechain == sidechain;

  @override
  int get hashCode => Object.hash(level, sidechain);

  @override
  String toString() => 'SendLink($level${sidechain ? ', sc' : ''})';
}

String insertDefaultName(int i) => i == 0 ? 'Master' : 'Insert $i';

/// One mixer strip.
@immutable
class InsertModel {
  const InsertModel({
    required this.index,
    required this.name,
    this.color,
    this.volume = kInsertDefaultVolume,
    this.pan = 0,
    this.mute = false,
    this.solo = false,
    this.stereoSep = 0,
    this.phase = false,
    this.swap = false,
    this.eq = kEqDefaults,
    this.slots = kEmptySlots,
    this.slotsOn = true,
    this.sends = const {},
    this.toMaster = true,
  });

  final int index;
  final String name;
  final Color? color;
  final double volume;
  final double pan;
  final bool mute;
  final bool solo;

  /// -1 mono .. 0 .. +1 wider.
  final double stereoSep;
  final bool phase;
  final bool swap;
  final List<EqBand> eq;

  /// [kFxSlots] effect slots, top → bottom.
  final List<FxSlot> slots;

  /// Insert-wide effect switch.
  final bool slotsOn;

  /// Links to other inserts (destination index → link).
  final Map<int, SendLink> sends;

  /// Master link (inserts 1..32; ignored for Master).
  final bool toMaster;

  InsertModel copyWith({
    Map<int, SendLink>? sends,
    bool? toMaster,
    List<FxSlot>? slots,
    bool? slotsOn,
    String? name,
    double? volume,
    double? pan,
    bool? mute,
    bool? solo,
    double? stereoSep,
    bool? phase,
    bool? swap,
    List<EqBand>? eq,
  }) =>
      InsertModel(
        index: index,
        name: name ?? this.name,
        color: color,
        volume: volume ?? this.volume,
        pan: pan ?? this.pan,
        mute: mute ?? this.mute,
        solo: solo ?? this.solo,
        stereoSep: stereoSep ?? this.stereoSep,
        phase: phase ?? this.phase,
        swap: swap ?? this.swap,
        eq: eq ?? this.eq,
        slots: slots ?? this.slots,
        slotsOn: slotsOn ?? this.slotsOn,
        sends: sends ?? this.sends,
        toMaster: toMaster ?? this.toMaster,
      );
}

/// Mixer state. `apply*` change model + engine directly (live drags, commands);
/// the other edits are recorded in [historyProvider].
class Mixer extends Notifier<List<InsertModel>> {
  EngineApi get _engine => ref.read(engineProvider);
  History get _history => ref.read(historyProvider.notifier);

  @override
  List<InsertModel> build() {
    final list = [
      for (var i = 0; i < kInsertCount; i++) InsertModel(index: i, name: insertDefaultName(i)),
    ];
    // Engine inserts start at unity; match the model default.
    for (final m in list) {
      _engine.setInsertVolume(m.index, m.volume);
    }
    return list;
  }

  bool _valid(int i) => i >= 0 && i < kInsertCount;

  void _update(int i, InsertModel Function(InsertModel) f) =>
      state = [for (final m in state) m.index == i ? f(m) : m];

  // ---- direct edits ----

  bool applyVolume(int i, double v) {
    if (!_valid(i) || !v.isFinite) return false;
    final x = v.clamp(0.0, kInsertMaxVolume);
    _engine.setInsertVolume(i, x);
    _update(i, (m) => m.copyWith(volume: x));
    return true;
  }

  bool applyPan(int i, double p) {
    if (!_valid(i) || !p.isFinite) return false;
    final x = p.clamp(-1.0, 1.0);
    _engine.setInsertPan(i, x);
    _update(i, (m) => m.copyWith(pan: x));
    return true;
  }

  bool applyStereoSep(int i, double s) {
    if (!_valid(i) || !s.isFinite) return false;
    final x = s.clamp(-1.0, 1.0);
    _engine.setInsertStereoSep(i, x);
    _update(i, (m) => m.copyWith(stereoSep: x));
    return true;
  }

  bool applyMute(int i, bool on) {
    if (!_valid(i)) return false;
    _engine.setInsertMute(i, on);
    _update(i, (m) => m.copyWith(mute: on));
    return true;
  }

  bool applySolo(int i, bool on) {
    if (!_valid(i)) return false;
    _engine.setInsertSolo(i, on);
    _update(i, (m) => m.copyWith(solo: on));
    return true;
  }

  bool applyPhase(int i, bool on) {
    if (!_valid(i)) return false;
    _engine.setInsertPhaseInvert(i, on);
    _update(i, (m) => m.copyWith(phase: on));
    return true;
  }

  bool applySwap(int i, bool on) {
    if (!_valid(i)) return false;
    _engine.setInsertSwap(i, on);
    _update(i, (m) => m.copyWith(swap: on));
    return true;
  }

  bool applyRename(int i, String name) {
    if (!_valid(i)) return false;
    _update(i, (m) => m.copyWith(name: name));
    return true;
  }

  /// Sets one EQ band (clamped to 20..20000 Hz, ±18 dB).
  bool applyEq(int i, int band, EqBand b) {
    if (!_valid(i) || band < 0 || band > 2 || !b.freq.isFinite || !b.gain.isFinite) {
      return false;
    }
    final x = EqBand(b.freq.clamp(kEqMinFreq, kEqMaxFreq), b.gain.clamp(-kEqMaxGain, kEqMaxGain));
    _engine.setInsertEq(i, band, x.freq, x.gain);
    _update(i, (m) => m.copyWith(eq: [...m.eq]..[band] = x));
    return true;
  }

  /// Restores every insert to its defaults in the model and the engine
  /// (every effect slot is cleared in the engine).
  void reset() {
    _endDrag(commit: false);
    _wm.close(WindowKind.effect);
    for (var i = 0; i < kInsertCount; i++) {
      _applyAll(InsertModel(index: i, name: insertDefaultName(i)));
      // The model mirrors the engine: only touch slots that hold something,
      // so a reset never floods the engine's control queue.
      for (var k = 0; k < kFxSlots; k++) {
        if (state[i].slots[k] != FxSlot.empty) applyFxSlot(i, k, FxSlot.empty);
      }
      if (!state[i].slotsOn) applySlotsOn(i, true);
    }
    for (var i = 1; i < kInsertCount; i++) {
      for (final d in [...state[i].sends.keys]) {
        applySend(i, d, null);
      }
      if (!state[i].toMaster) applyToMaster(i, true);
    }
  }

  /// Applies [doc]'s inserts (call after [reset]).
  void loadFrom(ProjectDocument doc) {
    final unknown = <String>[], refused = <String>[];
    for (final d in doc.mixer) {
      if (!_valid(d.index)) continue;
      _applyAll(InsertModel(
        index: d.index,
        name: d.name,
        volume: d.volume,
        pan: d.pan,
        mute: d.mute,
        solo: d.solo,
        stereoSep: d.stereoSep,
        phase: d.phase,
        swap: d.swap,
        eq: [
          for (var b = 0; b < 3; b++)
            b < d.eq.length ? EqBand(d.eq[b].$1, d.eq[b].$2) : kEqDefaults[b],
        ],
      ));
      applySlotsOn(d.index, d.slotsOn);
      for (final f in d.fx) {
        if (f.slot < 0 || f.slot >= kFxSlots) continue;
        final spec = fxType(f.type);
        if (spec == null) {
          unknown.add('${insertDefaultName(d.index)}, slot ${f.slot + 1}');
          continue;
        }
        final ok = applyFxSlot(d.index, f.slot, FxSlot(
          type: f.type,
          name: f.name,
          enabled: f.enabled,
          mix: f.mix.isFinite ? f.mix.clamp(0.0, 1.0) : 1,
          params: [
            for (var p = 0; p < spec.params.length; p++)
              p < f.params.length && f.params[p].isFinite
                  ? f.params[p].clamp(0.0, 1.0)
                  : spec.params[p].defaultValue,
          ],
        ));
        if (!ok) refused.add('${insertDefaultName(d.index)}, slot ${f.slot + 1}');
      }
    }
    final skipped = <String>[];
    for (final d in doc.mixer) {
      if (d.index < 1 || d.index >= kInsertCount) continue;
      if (!d.toMaster) applyToMaster(d.index, false);
      for (final s in d.sends) {
        final name = '${insertDefaultName(d.index)} → ${s.to >= 0 && s.to < kInsertCount ? insertDefaultName(s.to) : s.to}';
        final level = s.sidechain ? 0.0 : s.level;
        final bad = !_validSend(d.index, s.to) || !level.isFinite || level < 0 ||
            level > kSendMaxLevel || state[d.index].sends.containsKey(s.to) || wouldLoop(d.index, s.to);
        if (bad || !applySend(d.index, s.to, SendLink(level, sidechain: s.sidechain))) {
          skipped.add(name);
        }
      }
    }
    if (skipped.isNotEmpty) {
      ref.read(hintProvider.notifier).show('Envio ignorado (${skipped.join('; ')})');
    } else if (refused.isNotEmpty) {
      ref.read(hintProvider.notifier).show('Efeito não carregado (${refused.join('; ')})');
    } else if (unknown.isNotEmpty) {
      ref.read(hintProvider.notifier).show('Efeito desconhecido ignorado (${unknown.join('; ')})');
    }
  }

  // ---- routing (direct) ----

  bool _validSend(int src, int dst) =>
      src >= 1 && src < kInsertCount && dst >= 1 && dst < kInsertCount && src != dst;

  /// True if a new link [src] → [dst] would close a loop (mirrors the
  /// engine: audio and sidechain links together, any path length).
  bool wouldLoop(int src, int dst) {
    if (src == dst) return true;
    final seen = <int>{};
    final stack = [dst];
    while (stack.isNotEmpty) {
      final n = stack.removeLast();
      if (n == src) return true;
      if (!seen.add(n)) continue;
      stack.addAll(state[n].sends.keys);
    }
    return false;
  }

  /// Sets ([link]) or removes (null) the link [src] → [dst].
  bool applySend(int src, int dst, SendLink? link) {
    if (!_validSend(src, dst)) return false;
    final x = link == null
        ? null
        : SendLink(link.sidechain ? 0 : link.level.clamp(0.0, kSendMaxLevel), sidechain: link.sidechain);
    if (!_engine.setSend(src, dst, x?.level ?? -1, x?.sidechain ?? false)) return false;
    _update(src, (m) {
      final s = {...m.sends};
      x == null ? s.remove(dst) : s[dst] = x;
      return m.copyWith(sends: s);
    });
    return true;
  }

  /// Live level change of an existing audio send.
  bool applySendLevel(int src, int dst, double v) {
    if (!_validSend(src, dst) || !v.isFinite) return false;
    final l = state[src].sends[dst];
    if (l == null || l.sidechain) return false;
    return applySend(src, dst, SendLink(v));
  }

  bool applyToMaster(int i, bool on) {
    if (i < 1 || i >= kInsertCount || !_engine.setToMaster(i, on)) return false;
    _update(i, (m) => m.copyWith(toMaster: on));
    return true;
  }

  // ---- effect slots (direct) ----

  bool _validSlot(int i, int k) => _valid(i) && k >= 0 && k < kFxSlots;

  void _setSlot(int i, int k, FxSlot x) =>
      _update(i, (m) => m.copyWith(slots: [...m.slots]..[k] = x));

  WindowManager get _wm => ref.read(windowManagerProvider.notifier);

  /// Loads [x] (type, params, mix, enable) into the slot; empty clears it.
  /// The effect window on this slot closes (its effect is gone).
  bool applyFxSlot(int i, int k, FxSlot x) {
    if (!_validSlot(i, k)) return false;
    if (!_engine.setFx(i, k, x.type)) return false;
    if (_wm.effectTarget == (i, k)) _wm.close(WindowKind.effect);
    for (var p = 0; p < x.params.length; p++) {
      _engine.setFxParam(i, k, p, x.params[p]);
    }
    _engine.setFxMix(i, k, x.mix);
    _engine.setFxEnabled(i, k, x.enabled);
    _setSlot(i, k, x);
    return true;
  }

  bool applyFxParam(int i, int k, int param, double v) {
    if (!_validSlot(i, k) || !v.isFinite) return false;
    final s = state[i].slots[k];
    if (param < 0 || param >= s.params.length) return false;
    final x = v.clamp(0.0, 1.0);
    if (!_engine.setFxParam(i, k, param, x)) return false;
    _setSlot(i, k, s.copyWith(params: [...s.params]..[param] = x));
    return true;
  }

  bool applyFxMix(int i, int k, double v) {
    if (!_validSlot(i, k) || !v.isFinite) return false;
    final x = v.clamp(0.0, 1.0);
    if (!_engine.setFxMix(i, k, x)) return false;
    _setSlot(i, k, state[i].slots[k].copyWith(mix: x));
    return true;
  }

  bool applyFxEnabled(int i, int k, bool on) {
    if (!_validSlot(i, k) || !_engine.setFxEnabled(i, k, on)) return false;
    _setSlot(i, k, state[i].slots[k].copyWith(enabled: on));
    return true;
  }

  bool applyFxName(int i, int k, String? name) {
    if (!_validSlot(i, k)) return false;
    _setSlot(i, k, state[i].slots[k].copyWith(name: name, clearName: name == null));
    return true;
  }

  bool applySlotsOn(int i, bool on) {
    if (!_valid(i) || !_engine.setFxSlotsEnabled(i, on)) return false;
    _update(i, (m) => m.copyWith(slotsOn: on));
    return true;
  }

  /// Slot [from] moves to [to]; the slots between shift by one.
  bool applyFxMove(int i, int from, int to) {
    if (!_validSlot(i, from) || !_validSlot(i, to) || from == to) return false;
    if (!_engine.moveFx(i, from, to)) return false;
    final t = _wm.effectTarget;
    if (t != null && t.$1 == i) {
      final k = t.$2;
      final n = k == from
          ? to
          : (from < to && k > from && k <= to)
              ? k - 1
              : (to < from && k >= to && k < from)
                  ? k + 1
                  : k;
      if (n != k) _wm.retargetEffect((i, n));
    }
    _update(i, (m) {
      final list = [...m.slots];
      list.insert(to, list.removeAt(from));
      return m.copyWith(slots: list);
    });
    return true;
  }

  void _applyAll(InsertModel m) {
    final i = m.index;
    applyVolume(i, m.volume);
    applyPan(i, m.pan);
    applyStereoSep(i, m.stereoSep);
    applyMute(i, m.mute);
    applySolo(i, m.solo);
    applyPhase(i, m.phase);
    applySwap(i, m.swap);
    applyRename(i, m.name);
    for (var b = 0; b < 3; b++) {
      applyEq(i, b, m.eq[b]);
    }
  }

  // ---- undoable edits ----

  bool _run<T>(String label, T from, T to, bool Function(T) set) =>
      _history.run(_ValueCommand<T>(label, from, to, set));

  bool setVolume(int i, double v, {double? from}) => _valid(i) &&
      _run('Insert volume', from ?? state[i].volume, v, (x) => applyVolume(i, x));

  bool setPan(int i, double p, {double? from}) =>
      _valid(i) && _run('Insert pan', from ?? state[i].pan, p, (x) => applyPan(i, x));

  bool setStereoSep(int i, double s, {double? from}) => _valid(i) &&
      _run('Stereo separation', from ?? state[i].stereoSep, s, (x) => applyStereoSep(i, x));

  bool toggleMute(int i) =>
      _valid(i) && _run('Mute insert', state[i].mute, !state[i].mute, (x) => applyMute(i, x));

  bool toggleSolo(int i) =>
      _valid(i) && _run('Solo insert', state[i].solo, !state[i].solo, (x) => applySolo(i, x));

  bool togglePhase(int i) =>
      _valid(i) && _run('Invert phase', state[i].phase, !state[i].phase, (x) => applyPhase(i, x));

  bool toggleSwap(int i) =>
      _valid(i) && _run('Swap L/R', state[i].swap, !state[i].swap, (x) => applySwap(i, x));

  bool rename(int i, String name) {
    if (!_valid(i) || name.isEmpty || state[i].name == name) return false;
    return _run('Rename insert', state[i].name, name, (x) => applyRename(i, x));
  }

  // ---- routing (undoable) ----

  bool _setLink(String label, int src, int dst, SendLink? to) {
    final from = state[src].sends[dst];
    if (from == null && to != null && wouldLoop(src, dst)) {
      ref.read(hintProvider.notifier).show(kLoopHint);
      return false;
    }
    return _run<SendLink?>(label, from, to, (x) => applySend(src, dst, x));
  }

  /// No link → audio send at 100 %; any link → removed.
  bool toggleSend(int src, int dst) {
    if (!_validSend(src, dst)) return false;
    final has = state[src].sends.containsKey(dst);
    return _setLink(has ? 'Remove send' : 'Add send', src, dst, has ? null : const SendLink(1.0));
  }

  /// Sidechain link → removed; otherwise becomes a sidechain link.
  bool toggleSidechain(int src, int dst) {
    if (!_validSend(src, dst)) return false;
    final sc = state[src].sends[dst]?.sidechain ?? false;
    return _setLink(sc ? 'Remove sidechain' : 'Sidechain', src, dst,
        sc ? null : const SendLink(0, sidechain: true));
  }

  /// Records a send level change from [from] (already applied live).
  bool commitSendLevel(int src, int dst, double from) {
    if (!_validSend(src, dst)) return false;
    final l = state[src].sends[dst];
    if (l == null || l.sidechain || l.level == from) return false;
    return _run('Send level', SendLink(from), l, (x) => applySend(src, dst, x));
  }

  bool toggleToMaster(int i) => i >= 1 && i < kInsertCount &&
      _run('Master link', state[i].toMaster, !state[i].toMaster, (x) => applyToMaster(i, x));

  // ---- effect slots (undoable) ----

  /// Loads a fresh [type] (0 = Nenhum) into the slot.
  bool setFx(int i, int k, int type) {
    if (!_validSlot(i, k) || (type != 0 && fxType(type) == null)) return false;
    _endDrag(commit: false); // the step below must hold the values before it
    final old = state[i].slots[k];
    final label = type == 0 ? 'Remove effect' : (old.isEmpty ? 'Add effect' : 'Replace effect');
    final cmd = _ValueCommand<FxSlot>(
        label, old, type == 0 ? FxSlot.empty : FxSlot.fresh(type), (x) => applyFxSlot(i, k, x));
    // The slot's effect goes: so do its automations (same undo step).
    if (old.isEmpty) return _history.run(cmd);
    return _history.run(RemoveWithAutomationCommand(ref.read(automationsProvider.notifier), cmd,
        (t) => t.kind == kAutoFxParam && t.a == i && t.b == k));
  }

  bool removeFx(int i, int k) => _validSlot(i, k) && !state[i].slots[k].isEmpty && setFx(i, k, 0);

  /// Empty / same-as-default name clears the custom name.
  bool renameFx(int i, int k, String name) {
    if (!_validSlot(i, k) || state[i].slots[k].isEmpty) return false;
    final s = state[i].slots[k];
    final to = name.isEmpty || name == s.spec?.name ? null : name;
    if (to == s.name) return false;
    return _run<String?>('Rename effect', s.name, to, (x) => applyFxName(i, k, x));
  }

  bool toggleFxEnabled(int i, int k) {
    if (!_validSlot(i, k)) return false;
    final on = state[i].slots[k].enabled;
    return _run('Effect on/off', on, !on, (x) => applyFxEnabled(i, k, x));
  }

  bool toggleSlotsOn(int i) =>
      _valid(i) && _run('Effects on/off', state[i].slotsOn, !state[i].slotsOn, (x) => applySlotsOn(i, x));

  /// Records a parameter change from [from] (already applied live) to the current value.
  bool commitFxParam(int i, int k, int param, double from) {
    if (!_validSlot(i, k)) return false;
    final ps = state[i].slots[k].params;
    if (param < 0 || param >= ps.length || ps[param] == from) return false;
    return _run('Effect parameter', from, ps[param], (x) => applyFxParam(i, k, param, x));
  }

  double? _fxValue(int i, int k, int param) {
    if (!_validSlot(i, k)) return null;
    final s = state[i].slots[k];
    if (param == kFxMixParam) return s.isEmpty ? null : s.mix;
    return param >= 0 && param < s.params.length ? s.params[param] : null;
  }

  bool _applyFxValue(int i, int k, int param, double v) =>
      param == kFxMixParam ? applyFxMix(i, k, v) : applyFxParam(i, k, param, v);

  /// Records a gesture on several parameters ([kFxMixParam] = the slot's mix),
  /// already applied live, as one step. [from] maps parameter → value before it.
  bool commitFxParams(int i, int k, Map<int, double> from) {
    final old = <int, double>{}, now = <int, double>{};
    from.forEach((p, v) {
      final x = _fxValue(i, k, p);
      if (x == null || x == v) return;
      old[p] = v;
      now[p] = x;
    });
    if (old.isEmpty) return false;
    return _run('Effect parameter', old, now, (m) {
      var ok = true;
      m.forEach((p, v) => ok = _applyFxValue(i, k, p, v) && ok);
      return ok;
    });
  }

  FxDrag? _drag;

  /// Starts a drag on parameters of a slot. It lives here, not in the widget:
  /// closing the window, undo/redo or changing the slot end it properly.
  FxDrag beginFxDrag(int i, int k) {
    _endDrag(commit: true);
    _history.cancelLive = () => _endDrag(commit: false);
    return _drag = FxDrag._(this, i, k);
  }

  /// Closes the open drag: one undo step, or back to the values before it.
  void _endDrag({required bool commit}) {
    final d = _drag;
    if (d == null || !ref.mounted) return;
    _drag = null;
    _history.cancelLive = null;
    if (commit) {
      commitFxParams(d.insert, d.slot, d._from);
    } else {
      d._from.forEach((p, v) => _applyFxValue(d.insert, d.slot, p, v));
    }
  }

  _NudgeCommand? _nudge;
  int _nudgeRev = -1;

  /// Undoable change without a drag (wheel notch, double-click reset). With
  /// [join] it extends the previous nudge of the same parameter, if that is
  /// still the newest undo step.
  bool nudgeFxParam(int i, int k, int param, double v, {bool join = false}) {
    final from = _fxValue(i, k, param);
    if (from == null || !v.isFinite) return false;
    final x = v.clamp(0.0, 1.0);
    if (x == from) return false;
    final last = _nudge;
    if (join && last != null && last.at == (i, k, param) && ref.read(historyProvider).revision == _nudgeRev) {
      if (!_applyFxValue(i, k, param, x)) return false;
      last.to = x;
      _history.amended();
    } else {
      final cmd = _NudgeCommand((i, k, param), from, x, (y) => _applyFxValue(i, k, param, y));
      if (!_history.run(cmd)) return false;
      _nudge = cmd;
    }
    _nudgeRev = ref.read(historyProvider).revision;
    return true;
  }

  bool commitFxMix(int i, int k, double from) {
    if (!_validSlot(i, k) || state[i].slots[k].mix == from) return false;
    return _run('Effect mix', from, state[i].slots[k].mix, (x) => applyFxMix(i, k, x));
  }

  bool moveFx(int i, int from, int to) {
    if (!_validSlot(i, from) || !_validSlot(i, to) || from == to) return false;
    _endDrag(commit: true); // slot numbers change
    final autos = ref.read(automationsProvider.notifier);
    // Automations of the moved slots follow them (and back on undo).
    bool move(int a, int b) {
      if (!applyFxMove(i, a, b)) return false;
      autos.applyFxMove(i, a, b);
      return true;
    }

    return _history.run(_MoveCommand(() => move(from, to), () => move(to, from)));
  }

  /// Records an EQ band change from [from] (already applied live) to [to].
  bool commitEq(int i, int band, EqBand from, EqBand to) {
    if (!_valid(i) || band < 0 || band > 2) return false;
    return _run('Insert EQ', from, to, (x) => applyEq(i, band, x));
  }
}

final mixerProvider = NotifierProvider<Mixer, List<InsertModel>>(Mixer.new);

class SelectedInsert extends Notifier<int> {
  @override
  int build() => 0;
  void select(int i) => state = i.clamp(0, kInsertCount - 1);
}

final selectedInsertProvider = NotifierProvider<SelectedInsert, int>(SelectedInsert.new);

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

/// An open drag on effect parameters (see [Mixer.beginFxDrag]). Once ended or
/// cancelled, by anyone, [set] and [end] do nothing.
class FxDrag {
  FxDrag._(this._mx, this.insert, this.slot);
  final Mixer _mx;
  final int insert, slot;
  final _from = <int, double>{};

  bool get active => identical(_mx._drag, this);

  void set(int param, double v) {
    if (!active) return;
    final before = _mx._fxValue(insert, slot, param);
    if (before == null) return;
    _from.putIfAbsent(param, () => before);
    _mx._applyFxValue(insert, slot, param, v);
  }

  /// Records the drag as one undo step.
  void end() {
    if (active) _mx._endDrag(commit: true);
  }

  /// [end] for a widget that goes away: after the tree has settled.
  void endLater() => Future.microtask(end);
}

class _NudgeCommand implements EditCommand {
  _NudgeCommand(this.at, this.from, this.to, this.set);
  final (int, int, int) at; // insert, slot, param
  final double from;
  double to;
  final bool Function(double) set;
  @override
  String get label => 'Effect parameter';

  @override
  bool apply(ProjectState s) => set(to);

  @override
  void revert(ProjectState s) => set(from);
}

class _MoveCommand implements EditCommand {
  _MoveCommand(this.fwd, this.back);
  final bool Function() fwd, back;
  @override
  String get label => 'Move effect';
  @override
  bool apply(ProjectState s) => fwd();
  @override
  void revert(ProjectState s) => back();
}

/// Per-insert L/R meter levels with instant attack and a linear fall from
/// full scale to zero over [kMeterFallMs]. Fed from the app tick.
class MixerMeters extends ChangeNotifier {
  final _levels = Float64List(kInsertCount * 2);

  (double, double) level(int insert) => (_levels[insert * 2], _levels[insert * 2 + 1]);

  void update(Float32List peaks, Duration dt) {
    final fall = dt.inMicroseconds / 1000 / kMeterFallMs;
    for (var k = 0; k < _levels.length; k++) {
      final raw = k < peaks.length ? peaks[k].toDouble() : 0.0;
      final p = raw.isFinite && raw > 0 ? raw : 0.0;
      final decayed = _levels[k] - fall;
      _levels[k] = math.max(p, decayed > 0 ? decayed : 0.0);
    }
    notifyListeners();
  }

  void reset() {
    _levels.fillRange(0, _levels.length, 0);
    notifyListeners();
  }
}

final mixerMetersProvider = Provider<MixerMeters>((ref) {
  final m = MixerMeters();
  ref.onDispose(m.dispose);
  return m;
});

// ---- EQ curve (mirrors engine/src/core/biquad.h + mixer.cpp) ----

const _kShelfCorner = 2.5;
const _kPeakQ = 0.7;

typedef _Coeffs = (double b0, double b1, double b2, double a1, double a2);

_Coeffs _norm(double b0, double b1, double b2, double a0, double a1, double a2) =>
    (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0);

double _clampFreq(double f, double rate) => f.clamp(10.0, 0.45 * rate);

_Coeffs _lowShelf(double f, double g, double rate) {
  final a = math.pow(10, g / 40).toDouble();
  final w = 2 * math.pi * _clampFreq(f, rate) / rate;
  final cw = math.cos(w), alpha = math.sin(w) / 2 * math.sqrt2;
  final sa = 2 * math.sqrt(a) * alpha;
  return _norm(a * ((a + 1) - (a - 1) * cw + sa), 2 * a * ((a - 1) - (a + 1) * cw),
      a * ((a + 1) - (a - 1) * cw - sa), (a + 1) + (a - 1) * cw + sa,
      -2 * ((a - 1) + (a + 1) * cw), (a + 1) + (a - 1) * cw - sa);
}

_Coeffs _highShelf(double f, double g, double rate) {
  final a = math.pow(10, g / 40).toDouble();
  final w = 2 * math.pi * _clampFreq(f, rate) / rate;
  final cw = math.cos(w), alpha = math.sin(w) / 2 * math.sqrt2;
  final sa = 2 * math.sqrt(a) * alpha;
  return _norm(a * ((a + 1) + (a - 1) * cw + sa), -2 * a * ((a - 1) + (a + 1) * cw),
      a * ((a + 1) + (a - 1) * cw - sa), (a + 1) - (a - 1) * cw + sa,
      2 * ((a - 1) - (a + 1) * cw), (a + 1) - (a - 1) * cw - sa);
}

_Coeffs _peak(double f, double g, double q, double rate) {
  final a = math.pow(10, g / 40).toDouble();
  final w = 2 * math.pi * _clampFreq(f, rate) / rate;
  final cw = math.cos(w), alpha = math.sin(w) / (2 * q);
  return _norm(1 + alpha * a, -2 * cw, 1 - alpha * a, 1 + alpha / a, -2 * cw, 1 - alpha / a);
}

double _magDb(_Coeffs c, double f, double rate) {
  final (b0, b1, b2, a1, a2) = c;
  final w = 2 * math.pi * f / rate;
  final c1 = math.cos(w), s1 = math.sin(w), c2 = math.cos(2 * w), s2 = math.sin(2 * w);
  final nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2);
  final dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2);
  final num = nr * nr + ni * ni, den = dr * dr + di * di;
  if (den <= 0 || num <= 0) return 0;
  return 10 * math.log(num / den) / math.ln10;
}

/// Combined EQ magnitude (dB) at [f] Hz, using the engine's exact mapping:
/// shelf corners at freq×2.5 (low) and freq÷2.5 (high), peak Q 0.7, bands
/// with 0 dB gain bypassed.
double eqResponseDb(List<EqBand> bands, double f, double rate) {
  var db = 0.0;
  for (var k = 0; k < bands.length && k < 3; k++) {
    final b = bands[k];
    if (b.gain == 0) continue;
    final c = switch (k) {
      0 => _lowShelf(b.freq * _kShelfCorner, b.gain, rate),
      1 => _peak(b.freq, b.gain, _kPeakQ, rate),
      _ => _highShelf(b.freq / _kShelfCorner, b.gain, rate),
    };
    db += _magDb(c, f, rate);
  }
  return db;
}

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import '../ui/windows/window_manager.dart';
import 'automation.dart';
import 'channel_groups.dart';
import 'channel_rack.dart';
import 'effects.dart';
import 'hint.dart';
import 'history.dart';
import 'last_touched.dart';
import 'project_state.dart';
import 'recording.dart';

export '../engine/engine_api.dart' show kInsertCount;

const kInsertDefaultVolume = 0.8;
const kInsertMaxVolume = 1.25;
const kEqMinQ = 0.3, kEqMaxQ = 8.0;
const kMaxDelayMs = 500.0;
const kEqMinFreq = 20.0, kEqMaxFreq = 20000.0, kEqMaxGain = 18.0;

/// Meter fall-off: full scale to zero in this time.
const kMeterFallMs = 300.0;

/// Updates kept for the waveform view (30 per second).
const kWaveLength = 96;

@immutable
class EqBand {
  const EqBand(this.freq, this.gain, [this.q]);
  final double freq;
  final double gain;

  /// Width; null = the band's default ([kEqDefaultQ]).
  final double? q;

  @override
  bool operator ==(Object other) => other is EqBand && other.freq == freq && other.gain == gain && other.q == q;

  @override
  int get hashCode => Object.hash(freq, gain, q);
}

/// The engine's Q of each band when none is set.
const kEqDefaultQ = [0.70710678, 0.7, 0.70710678];

/// Where a strip stands: the centre scrolls, the docks stay.
enum InsertDock { left, centre, right }

const kEqDefaults = [EqBand(100, 0), EqBand(1000, 0), EqBand(8000, 0)];

const kSendMaxLevel = 1.25;
const kMoveRecordingHint = 'Pare a gravação para mover o insert';
const kLoopHint = 'Esse envio criaria um loop';

/// One link from an insert to another (1..64). [sidechain]: no audio, only
/// feeds the destination's sidechain input (level stored as 0).
@immutable
class SendLink {
  const SendLink(this.level, {this.sidechain = false, this.pre = false});
  final double level;
  final bool sidechain;

  /// Taps the source before its fader and pan.
  final bool pre;

  @override
  bool operator ==(Object other) =>
      other is SendLink && other.level == level && other.sidechain == sidechain && other.pre == pre;

  @override
  int get hashCode => Object.hash(level, sidechain, pre);

  @override
  String toString() => 'SendLink($level${sidechain ? ', sc' : ''}${pre ? ', pre' : ''})';
}

String insertDefaultName(int i) => i == 0 ? 'Master' : 'Insert $i';

/// One mixer strip.
@immutable
class InsertModel {
  const InsertModel({
    required this.index,
    required this.name,
    this.colorIndex,
    this.icon,
    this.locked = false,
    this.delayMs = 0,
    this.dock = InsertDock.centre,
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

  /// Index into the palette's `trackStrip`; null = none.
  final int? colorIndex;

  /// Icon id (see ui/mixer/insert_icons.dart), or null.
  final String? icon;

  /// Mute lock: another insert's solo does not silence this one.
  final bool locked;

  /// Track delay, 0..[kMaxDelayMs].
  final double delayMs;
  final InsertDock dock;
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

  /// Master link (inserts 1..64; ignored for Master).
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
    bool? locked,
    double? delayMs,
    InsertDock? dock,
  }) =>
      InsertModel(
        index: index,
        name: name ?? this.name,
        colorIndex: colorIndex,
        icon: icon,
        locked: locked ?? this.locked,
        delayMs: delayMs ?? this.delayMs,
        dock: dock ?? this.dock,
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

  InsertLook get look => (name: name, colorIndex: colorIndex, icon: icon);
  InsertModel withLook(InsertLook l) => _copy(index, l, sends);

  /// This strip standing at [to]: a default name follows the number.
  InsertModel at(int to, Map<int, SendLink> sends) => _copy(
      to, name == insertDefaultName(index) ? (name: insertDefaultName(to), colorIndex: colorIndex, icon: icon) : look, sends);

  InsertModel _copy(int index, InsertLook l, Map<int, SendLink> sends) => InsertModel(
        index: index,
        name: l.name,
        colorIndex: l.colorIndex,
        icon: l.icon,
        locked: locked,
        delayMs: delayMs,
        dock: dock,
        volume: volume,
        pan: pan,
        mute: mute,
        solo: solo,
        stereoSep: stereoSep,
        phase: phase,
        swap: swap,
        eq: eq,
        slots: slots,
        slotsOn: slotsOn,
        sends: sends,
        toMaster: toMaster,
      );
}

typedef InsertLook = ({String name, int? colorIndex, String? icon});

/// What a track preset holds: the sound of an insert, not its routing.
typedef InsertSound = ({double volume, double pan, double stereoSep, List<EqBand> eq, List<FxSlot> slots, bool slotsOn});

/// Inserts heard while something is soloed, or null when nothing is. Mirrors
/// the engine: a soloed (or locked) insert keeps those it sends audio to and
/// those that send audio to it.
Set<int>? soloHeard(List<InsertModel> inserts) {
  if (!inserts.any((m) => m.solo)) return null;
  final roots = {for (final m in inserts) if (m.solo || m.locked) m.index};
  final feeds = {for (final m in inserts) m.index: [for (final e in m.sends.entries) if (!e.value.sidechain) e.key]};
  final fedBy = <int, List<int>>{};
  feeds.forEach((s, ds) {
    for (final d in ds) {
      (fedBy[d] ??= []).add(s);
    }
  });
  Set<int> walk(Map<int, List<int>> next) {
    final out = <int>{}, stack = [...roots];
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      if (out.add(i)) stack.addAll(next[i] ?? const []);
    }
    return out;
  }

  return {0, ...walk(feeds), ...walk(fedBy)};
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
    _update(i, (m) => m.copyWith(solo: on));
    _syncSolo(also: i);
    return true;
  }

  /// Engine solo flags as last sent: a locked insert is kept audible through
  /// its solo while another is soloed.
  final _engineSolo = <int, bool>{};

  void _syncSolo({int? also}) {
    final any = state.any((m) => m.solo);
    for (final m in state) {
      final want = m.solo || (any && m.locked);
      if (m.index == also || (_engineSolo[m.index] ?? false) != want) _engine.setInsertSolo(m.index, want);
      _engineSolo[m.index] = want;
    }
  }

  bool applyLock(int i, bool on) {
    if (!_valid(i)) return false;
    _update(i, (m) => m.copyWith(locked: on));
    _syncSolo();
    return true;
  }

  bool applyDelay(int i, double ms) {
    if (!_valid(i) || !ms.isFinite) return false;
    final x = ms.clamp(0.0, kMaxDelayMs);
    if (!_engine.setInsertDelay(i, x)) return false;
    _update(i, (m) => m.copyWith(delayMs: x));
    return true;
  }

  bool applyLook(int i, InsertLook l) {
    if (!_valid(i)) return false;
    _update(i, (m) => m.withLook(l));
    return true;
  }

  bool applyDock(int i, InsertDock d) {
    if (i < 1 || !_valid(i)) return false;
    _update(i, (m) => m.copyWith(dock: d));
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
    final q = b.q == null || !b.q!.isFinite ? null : b.q!.clamp(kEqMinQ, kEqMaxQ);
    final x = EqBand(b.freq.clamp(kEqMinFreq, kEqMaxFreq), b.gain.clamp(-kEqMaxGain, kEqMaxGain), q);
    _engine.setInsertEqQ(i, band, q ?? kEqDefaultQ[band]);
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
        colorIndex: d.colorIndex,
        icon: d.icon,
        locked: d.locked,
        delayMs: d.delayMs.isFinite ? d.delayMs : 0,
        dock: d.dock >= 0 && d.dock < InsertDock.values.length ? InsertDock.values[d.dock] : InsertDock.centre,
        volume: d.volume,
        pan: d.pan,
        mute: d.mute,
        solo: d.solo,
        stereoSep: d.stereoSep,
        phase: d.phase,
        swap: d.swap,
        eq: [
          for (var b = 0; b < 3; b++)
            b < d.eq.length ? EqBand(d.eq[b].$1, d.eq[b].$2, b < d.eqQ.length ? d.eqQ[b] : null) : kEqDefaults[b],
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
        final ok = applyFxSlot(d.index, f.slot, slotFromDoc(f)!);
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
        if (bad || !applySend(d.index, s.to, SendLink(level, sidechain: s.sidechain, pre: s.pre))) {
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
        : SendLink(link.sidechain ? 0 : link.level.clamp(0.0, kSendMaxLevel), sidechain: link.sidechain, pre: link.pre);
    if (!_engineSend(src, dst, x)) return false;
    _update(src, (m) {
      final s = {...m.sends};
      x == null ? s.remove(dst) : s[dst] = x;
      return m.copyWith(sends: s);
    });
    return true;
  }

  /// A removed link forgets its tap in the engine, so it goes with every set.
  bool _engineSend(int src, int dst, SendLink? l) {
    if (!_engine.setSend(src, dst, l?.level ?? -1, l?.sidechain ?? false)) return false;
    if (l != null) _engine.setSendPre(src, dst, l.pre);
    return true;
  }

  /// Live level change of an existing audio send.
  bool applySendLevel(int src, int dst, double v) {
    if (!_validSend(src, dst) || !v.isFinite) return false;
    final l = state[src].sends[dst];
    if (l == null || l.sidechain) return false;
    return applySend(src, dst, SendLink(v, pre: l.pre));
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
    if (!_engineSlot(i, k, x)) return false;
    if (_wm.effectTarget == (i, k)) _wm.close(WindowKind.effect);
    _setSlot(i, k, x);
    return true;
  }

  bool _engineSlot(int i, int k, FxSlot x) {
    if (!_engine.setFx(i, k, x.type)) return false;
    _engineSlotValues(i, k, x);
    return true;
  }

  void _engineSlotValues(int i, int k, FxSlot x) {
    for (var p = 0; p < x.params.length; p++) {
      _engine.setFxParam(i, k, p, x.params[p]);
    }
    _engine.setFxMix(i, k, x.mix);
    _engine.setFxEnabled(i, k, x.enabled);
  }

  /// Everything of the slot but its effect, which goes on sounding (presets,
  /// A/B, defaults). False when the effect in it is another one.
  bool applyFxValues(int i, int k, FxSlot x) {
    if (!_validSlot(i, k) || x.isEmpty || state[i].slots[k].type != x.type) return false;
    _engineSlotValues(i, k, x);
    _setSlot(i, k, x);
    return true;
  }

  /// All slots of an insert, or none: when the engine refuses one, those
  /// already set go back. The effect window is the caller's.
  bool _engineSlots(int i, List<FxSlot> from, List<FxSlot> to) {
    for (var k = 0; k < kFxSlots; k++) {
      if (from[k] == to[k] || _engineSlot(i, k, to[k])) continue;
      for (var b = 0; b < k; b++) {
        if (from[b] != to[b]) _engineSlot(i, b, from[b]);
      }
      return false;
    }
    return true;
  }

  /// Sets the sound of insert [i] (track preset); routing, name, mute and the
  /// rest stay.
  bool applySound(int i, InsertSound s) {
    if (!_valid(i) || !_engineSlots(i, state[i].slots, s.slots)) return false;
    if (_wm.effectTarget case (final a, final k) when a == i && state[i].slots[k].type != s.slots[k].type) {
      _wm.close(WindowKind.effect);
    }
    _update(i, (m) => m.copyWith(slots: s.slots));
    applyVolume(i, s.volume);
    applyPan(i, s.pan);
    applyStereoSep(i, s.stereoSep);
    for (var b = 0; b < 3; b++) {
      applyEq(i, b, s.eq[b]);
    }
    applySlotsOn(i, s.slotsOn);
    return true;
  }

  /// Inserts [a] and [b] change places with all that points at them: sends and
  /// sidechains both ways, recording inputs, channels, pads and tracks routed
  /// to them, automations, the selection and the effect window. Its own inverse.
  bool applyInsertSwap(int a, int b) {
    if (a < 1 || b < 1 || !_valid(a) || !_valid(b) || a == b) return false;
    int map(int i) => i == a ? b : i == b ? a : i;
    final old = state;
    if (!_engineSlots(a, old[a].slots, old[b].slots)) return false;
    if (!_engineSlots(b, old[b].slots, old[a].slots)) {
      _engineSlots(a, old[b].slots, old[a].slots);
      return false;
    }
    // Out before the inserts change, so none writes to the wrong one.
    final autos = ref.read(automationsProvider.notifier);
    final taken = autos.takeWhere((t) => t.mapInserts(map) != t);
    Iterable<(int, int, SendLink)> links(List<InsertModel> l) => [
          for (final m in l)
            for (final e in m.sends.entries)
              if (m.index == a || m.index == b || e.key == a || e.key == b) (m.index, e.key, e.value),
        ];
    for (final (s, d, _) in links(old)) {
      _engineSend(s, d, null);
    }
    InsertModel moved(int i) => old[map(i)].at(i, {for (final e in old[map(i)].sends.entries) map(e.key): e.value});
    state = [for (var i = 0; i < old.length; i++) moved(i)];
    for (final i in [a, b]) {
      _applyAll(state[i]);
      _engine.setFxSlotsEnabled(i, state[i].slotsOn);
      _engine.setToMaster(i, state[i].toMaster);
    }
    for (final (s, d, l) in links(state)) {
      _engineSend(s, d, l);
    }
    ref.read(recordingProvider.notifier).applySwap(a, b);
    ref.read(channelRackProvider.notifier).applyInsertSwap(a, b);
    final project = ref.read(projectProvider.notifier);
    for (final t in ref.read(projectProvider).tracks) {
      if (map(t.insert) != t.insert) project.applyTrackInsert(t.id, map(t.insert));
    }
    // Last out, first in: every one gets its place in the list back.
    autos.restore([
      for (final t in taken.reversed)
        (model: t.model.copyWith(target: t.model.target.mapInserts(map)), index: t.index, clips: t.clips, link: t.link, moved: t.moved),
    ]);
    final sel = ref.read(selectedInsertProvider);
    if (map(sel) != sel) ref.read(selectedInsertProvider.notifier).select(map(sel));
    ref.read(lastTouchedProvider.notifier).mapInserts(map);
    if (_wm.effectTarget case (final i, final k) when map(i) != i) _wm.retargetEffect((map(i), k));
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
    applyLock(i, m.locked);
    applyPhase(i, m.phase);
    applySwap(i, m.swap);
    applyLook(i, m.look);
    applyDelay(i, m.delayMs);
    applyDock(i, m.dock);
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

  /// Alt+click: only this insert soloed, together with its routing (the engine
  /// keeps what it sends to and what feeds it). Again: solo off.
  bool toggleSoloRouting(int i) {
    if (!_valid(i)) return false;
    final from = {for (final m in state) if (m.solo) m.index};
    final to = from.length == 1 && from.contains(i) ? const <int>{} : {i};
    return _run('Solo with routing', from, to, (s) {
      for (final m in state) {
        if (m.solo != s.contains(m.index)) applySolo(m.index, s.contains(m.index));
      }
      return true;
    });
  }

  bool toggleLock(int i) => _valid(i) &&
      _run(state[i].locked ? 'Unlock mute' : 'Lock mute', state[i].locked, !state[i].locked, (x) => applyLock(i, x));

  /// "Atraso" typed in: one undo step.
  bool setDelay(int i, double ms) {
    if (!_valid(i) || !ms.isFinite) return false;
    final to = ms.clamp(0.0, kMaxDelayMs);
    return to != state[i].delayMs && _run('Track delay', state[i].delayMs, to, (x) => applyDelay(i, x));
  }

  /// Name, colour and icon together; an empty name keeps the old one.
  bool setLook(int i, InsertLook l) {
    if (!_valid(i)) return false;
    final to = l.name.trim().isEmpty ? (name: state[i].name, colorIndex: l.colorIndex, icon: l.icon) : l;
    return to != state[i].look && _run('Insert name, colour and icon', state[i].look, to, (x) => applyLook(i, x));
  }

  bool setDock(int i, InsertDock d) =>
      i >= 1 && _valid(i) && d != state[i].dock && _run('Dock insert', state[i].dock, d, (x) => applyDock(i, x));

  /// Moves insert [i] one place to the left (-1) or right (1) among the strips
  /// beside it (same dock). Master stays.
  bool moveInsert(int i, int dir) {
    if (i < 1 || !_valid(i)) return false;
    var j = i + dir;
    while (_valid(j) && j >= 1 && state[j].dock != state[i].dock) {
      j += dir;
    }
    if (j < 1 || !_valid(j)) return false;
    if (!_mayMoveInserts()) return false;
    _endDrag(commit: true);
    return _history.run(_MoveInsertCommand(this, i, j));
  }

  /// [applyInsertSwap], and automations still called after an insert get its new
  /// name. Returns the names they had, by id; null when refused.
  Map<int, String>? _swapRenaming(int a, int b) {
    String nameOf(int i) => state[i].name;
    final old = {
      for (final x in ref.read(automationsProvider))
        if (insertAutoName(x.target, nameOf) == x.name) x.id: x.name,
    };
    if (!applyInsertSwap(a, b)) return null;
    ref.read(automationsProvider.notifier).applyNames({
      for (final x in ref.read(automationsProvider))
        if (old.containsKey(x.id)) x.id: insertAutoName(x.target, nameOf)!,
    });
    return old;
  }

  void _swapBack(int a, int b, Map<int, String> names) {
    if (applyInsertSwap(a, b)) ref.read(automationsProvider.notifier).applyNames(names);
  }

  /// False, with a hint, while a take is being recorded: its input would move.
  bool _mayMoveInserts() {
    if (!ref.read(recordingProvider.notifier).live) return true;
    ref.read(hintProvider.notifier).show(kMoveRecordingHint);
    return false;
  }

  /// Ctrl+Shift+L: routes the channels selected in the rack, or else all from
  /// the selected one on, to inserts [first], [first] + 1, ... (one step).
  /// Layers have no sound of their own and are passed over. Returns how many
  /// got an insert and how many were left without.
  ({int routed, int left}) routeChannels(int first) {
    final rack = ref.read(channelRackProvider.notifier);
    final all = ref.read(channelRackProvider);
    final marked = {for (final id in ref.read(rackSelectionProvider)) rack.resolve(id)};
    var list = [for (final c in all) if (marked.contains(c.id)) c];
    if (list.isEmpty) {
      final sel = ref.read(selectedChannelProvider);
      final at = sel == null ? -1 : all.indexWhere((c) => c.id == rack.resolve(sel));
      if (at >= 0) list = all.sublist(at);
    }
    list = [for (final c in list) if (!c.isLayer) c];
    final start = math.max(1, first);
    final fit = [...list.take(kInsertCount - start)];
    final from = {for (final c in fit) c.id: c.insert};
    final to = {for (final (k, c) in fit.indexed) c.id: start + k};
    if (!mapEquals(from, to)) {
      _run('Route channels', from, to, (m) {
        var ok = true;
        m.forEach((id, i) => ok = rack.applyInsert(id, i) && ok);
        return ok;
      });
    }
    return (routed: fit.length, left: list.length - fit.length);
  }

  /// Applies a track preset as one step. Automations of effects that go away
  /// go with them.
  bool setSound(int i, InsertSound s) {
    if (!_valid(i)) return false;
    _endDrag(commit: true);
    final m = state[i];
    final from = (volume: m.volume, pan: m.pan, stereoSep: m.stereoSep, eq: m.eq, slots: m.slots, slotsOn: m.slotsOn);
    return _history.run(RemoveWithAutomationCommand(
        ref.read(automationsProvider.notifier),
        _ValueCommand<InsertSound>('Load track preset', from, s, (x) => applySound(i, x)),
        (t) => t.kind == kAutoFxParam && t.a == i && m.slots[t.b].type != s.slots[t.b].type));
  }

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
    final cmd = _ValueCommand<SendLink?>(label, from, to, (x) => applySend(src, dst, x));
    if (to != null || from == null) return _history.run(cmd);
    // Its level goes: so do the automations of it (same undo step).
    return _history.run(RemoveWithAutomationCommand(ref.read(automationsProvider.notifier), cmd,
        (t) => t.kind == kAutoSendLevel && t.a == src && t.b == dst));
  }

  /// Pre-fader ↔ post-fader tap of an existing link.
  bool toggleSendPre(int src, int dst) {
    final l = _validSend(src, dst) ? state[src].sends[dst] : null;
    return l != null &&
        _setLink(l.pre ? 'Post-fader send' : 'Pre-fader send', src, dst,
            SendLink(l.level, sidechain: l.sidechain, pre: !l.pre));
  }

  /// An existing link: audio send ↔ sidechain (back at 100 %).
  bool toggleSendKind(int src, int dst) {
    final l = _validSend(src, dst) ? state[src].sends[dst] : null;
    return l != null &&
        _setLink(l.sidechain ? 'Audio send' : 'Sidechain', src, dst,
            SendLink(l.sidechain ? 1 : 0, sidechain: !l.sidechain, pre: l.pre));
  }

  bool removeSend(int src, int dst) =>
      _validSend(src, dst) && state[src].sends.containsKey(dst) && _setLink('Remove send', src, dst, null);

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
        sc ? null : SendLink(0, sidechain: true, pre: state[src].sends[dst]?.pre ?? false));
  }

  /// Records a send level change from [from] (already applied live).
  bool commitSendLevel(int src, int dst, double from) {
    if (!_validSend(src, dst)) return false;
    final l = state[src].sends[dst];
    if (l == null || l.sidechain || l.level == from) return false;
    return _run('Send level', SendLink(from, pre: l.pre), l, (x) => applySend(src, dst, x));
  }

  bool toggleToMaster(int i) => i >= 1 && i < kInsertCount &&
      _run('Master link', state[i].toMaster, !state[i].toMaster, (x) => applyToMaster(i, x));

  // ---- effect slots (undoable) ----

  /// Loads a fresh [type] (0 = Nenhum) into the slot.
  bool setFx(int i, int k, int type) {
    if (!_validSlot(i, k) || (type != 0 && fxType(type) == null)) return false;
    // A drag on this slot is taken back (the step below must hold the values
    // before it); one elsewhere is recorded.
    _endDrag(commit: _drag?.insert != i || _drag?.slot != k);
    final old = state[i].slots[k];
    final label = type == 0 ? 'Remove effect' : (old.isEmpty ? 'Add effect' : 'Replace effect');
    final cmd = _ValueCommand<FxSlot>(
        label, old, type == 0 ? FxSlot.empty : FxSlot.fresh(type), (x) => applyFxSlot(i, k, x));
    // The slot's effect goes: so do its automations (same undo step).
    if (old.isEmpty) return _history.run(cmd);
    return _history.run(RemoveWithAutomationCommand(ref.read(automationsProvider.notifier), cmd,
        (t) => t.kind == kAutoFxParam && t.a == i && t.b == k));
  }

  /// Puts [to] in the slot as one step (paste, preset, A/B, defaults). The same
  /// effect keeps sounding, its window open and its automations.
  bool putFx(int i, int k, FxSlot to, String label) {
    if (!_validSlot(i, k) || (!to.isEmpty && to.spec == null)) return false;
    _endDrag(commit: true);
    final old = state[i].slots[k];
    if (to == old) return false;
    if (to.type == old.type) return _run(label, old, to, (x) => applyFxValues(i, k, x));
    final cmd = _ValueCommand<FxSlot>(label, old, to, (x) => applyFxSlot(i, k, x));
    if (old.isEmpty) return _history.run(cmd);
    return _history.run(RemoveWithAutomationCommand(ref.read(automationsProvider.notifier), cmd,
        (t) => t.kind == kAutoFxParam && t.a == i && t.b == k));
  }

  /// Parameters and mix from a preset; false when the slot holds another effect.
  bool loadFxState(int i, int k, int type, FxState s, {String label = 'Load preset'}) =>
      _validSlot(i, k) && type != 0 && state[i].slots[k].type == type && putFx(i, k, state[i].slots[k].withState(s), label);

  bool resetFx(int i, int k) => _validSlot(i, k) && !state[i].slots[k].isEmpty &&
      loadFxState(i, k, state[i].slots[k].type, FxState(state[i].slots[k].spec!.defaults, 1), label: 'Reset effect');

  /// "Comparar": hears the other state (A ↔ B).
  bool compareFx(int i, int k) =>
      _validSlot(i, k) && !state[i].slots[k].isEmpty && _withDragEnded(() => putFx(i, k, state[i].slots[k].swapped, 'Compare A/B'));

  /// Copies the state heard now over the other one.
  bool copyFxState(int i, int k) => _validSlot(i, k) && !state[i].slots[k].isEmpty &&
      _withDragEnded(() => putFx(i, k, state[i].slots[k].withOther(state[i].slots[k].state), 'Copy A/B state'));

  /// [f] reads the slot after an open drag has been recorded.
  bool _withDragEnded(bool Function() f) {
    _endDrag(commit: true);
    return f();
  }

  bool setFxColor(int i, int k, int? color) {
    if (!_validSlot(i, k) || state[i].slots[k].isEmpty || state[i].slots[k].colorIndex == color) return false;
    FxSlot tint(FxSlot s, int? c) => FxSlot(type: s.type, name: s.name, enabled: s.enabled, mix: s.mix,
        params: s.params, colorIndex: c, other: s.other, onB: s.onB);
    return _run<int?>('Effect colour', state[i].slots[k].colorIndex, color, (c) {
      _setSlot(i, k, tint(state[i].slots[k], c));
      return true;
    });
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
    return _history.run(_FxCommand(this, i, k, {param: from}, {param: ps[param]}));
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
    return _history.run(_FxCommand(this, i, k, old, now));
  }

  FxDrag? _drag;

  /// Starts a drag on parameters of a slot. It lives here, not in the widget:
  /// closing the window, undo/redo or changing the slot end it properly.
  FxDrag beginFxDrag(int i, int k) {
    _endDrag(commit: true);
    _history.closeTurn(); // it may be of this control
    _history.cancelLive = () => _endDrag(commit: false);
    return _drag = FxDrag._(this, i, k);
  }

  // ---- any other continuous control (faders, knobs, delay, EQ, sends) ----

  LiveParam<double> volumeParam(int i) =>
      LiveParam(AutoTarget(kAutoInsertVolume, i), 'Insert volume', () => state[i].volume, (v) => applyVolume(i, v));
  LiveParam<double> panParam(int i) =>
      LiveParam(AutoTarget(kAutoInsertPan, i), 'Insert pan', () => state[i].pan, (v) => applyPan(i, v));
  LiveParam<double> sepParam(int i) =>
      LiveParam(('sep', i), 'Stereo separation', () => state[i].stereoSep, (v) => applyStereoSep(i, v));
  LiveParam<double> delayParam(int i) =>
      LiveParam(('delay', i), 'Track delay', () => state[i].delayMs, (v) => applyDelay(i, v));
  LiveParam<EqBand> eqParam(int i, int band) =>
      LiveParam(('eq', i, band), 'Insert EQ', () => state[i].eq[band], (v) => applyEq(i, band, v));
  LiveParam<double> sendParam(int src, int dst) => LiveParam(AutoTarget(kAutoSendLevel, src, dst), 'Send level', () {
        final l = state[src].sends[dst];
        return l == null || l.sidechain ? null : l.level;
      }, (v) => applySendLevel(src, dst, v));

  LiveDrag? _live;

  /// Starts a drag on [p]. Like [beginFxDrag], it lives here: undo, closing
  /// the window or scrolling the strip away end it properly.
  LiveDrag<T> beginDrag<T>(LiveParam<T> p) {
    _endDrag(commit: true);
    _history.closeTurn();
    _history.cancelLive = () => _endDrag(commit: false);
    final d = LiveDrag<T>._(this, p);
    _live = d;
    return d;
  }

  SlotDrag? _slotDrag;

  /// Starts dragging the effect of slot [k]. Undo, redo or any other edit of
  /// the slots cancels it; [onEnd] is called however it ends.
  SlotDrag beginSlotDrag(int i, int k, void Function() onEnd) {
    _endDrag(commit: true);
    _history.cancelLive = () => _endDrag(commit: false);
    return _slotDrag = SlotDrag._(this, i, k, onEnd);
  }

  _LiveNudge? _liveNudge;
  int _liveNudgeRev = -1;

  /// Undoable change without a drag (wheel notch, double-click). With [join]
  /// it extends the previous one of the same control, if still the newest step.
  bool nudge<T>(LiveParam<T> p, T v, {bool join = false}) {
    _endDrag(commit: true);
    final from = p.read();
    if (from == null || from == v) return false;
    final last = _liveNudge;
    if (join && last is _LiveNudge<T> && last.param.id == p.id && ref.read(historyProvider).revision == _liveNudgeRev) {
      if (!p.apply(v)) return false;
      last.to = p.read() as T;
      _history.amended();
    } else {
      final cmd = _LiveNudge<T>(p, from, v);
      if (!_history.run(cmd)) return false;
      _liveNudge = cmd;
    }
    _liveNudgeRev = ref.read(historyProvider).revision;
    return true;
  }

  /// Records an open drag of a control now.
  void endDrags() {
    if (_slotDrag == null) _endDrag(commit: true);
  }

  /// [endDrags] if the open drag moves [t].
  void endDragOf(AutoTarget t) {
    final d = _drag;
    if (_live?.param.id == t ||
        d != null && t.kind == kAutoFxParam && (t.a, t.b) == (d.insert, d.slot) && d._from.containsKey(t.c)) {
      _endDrag(commit: true);
    }
  }

  /// Closes the open drag: one undo step, or back to the values before it.
  void _endDrag({required bool commit}) {
    final live = _live;
    if (live != null && ref.mounted) {
      _live = null;
      _history.cancelLive = null;
      commit ? live._commit(_history) : live._cancel();
    }
    final slot = _slotDrag;
    if (slot != null && ref.mounted) {
      _slotDrag = null;
      _history.cancelLive = null;
      slot._onEnd();
    }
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
      final cmd = _NudgeCommand(this, (i, k, param), from, x);
      if (!_history.run(cmd)) return false;
      _nudge = cmd;
    }
    _nudgeRev = ref.read(historyProvider).revision;
    return true;
  }

  bool moveFx(int i, int from, int to) {
    if (!_validSlot(i, from) || !_validSlot(i, to) || from == to) return false;
    _endDrag(commit: true); // slot numbers change
    return _history.run(_MoveCommand(() => _moveSlot(i, from, to), () => _moveSlot(i, to, from)));
  }

  /// Automations of the moved slots follow them (and back on undo).
  bool _moveSlot(int i, int from, int to) {
    if (!applyFxMove(i, from, to)) return false;
    ref.read(automationsProvider.notifier).applyFxMove(i, from, to);
    return true;
  }

  _SlotRun? _slotRun;
  int _slotRunRev = -1;

  /// One wheel notch over slot [k]: its effect goes one slot up (-1) or down
  /// (1). With [join] the effect the last notch took from there goes on, in the
  /// same undo step, if that is still the newest.
  bool nudgeSlot(int i, int k, int dir, {bool join = false}) {
    _history.closeTurn(); // it is on a slot number
    _endDrag(commit: true);
    final last = _slotRun;
    if (join && last != null && last.insert == i && last.from == k && ref.read(historyProvider).revision == _slotRunRev) {
      if (!_moveSlot(i, last.to, last.to + dir)) return false;
      last.to += dir;
      _history.amended();
    } else {
      if (!_validSlot(i, k) || !_validSlot(i, k + dir)) return false;
      final cmd = _SlotRun(i, k, k + dir, (a, b) => _moveSlot(i, a, b));
      if (!_history.run(cmd)) return false;
      _slotRun = cmd;
    }
    _slotRunRev = ref.read(historyProvider).revision;
    return true;
  }

  /// Records an EQ band change from [from] (already applied live) to [to].
  bool commitEq(int i, int band, EqBand from, EqBand to) {
    if (!_valid(i) || band < 0 || band > 2) return false;
    return _run('Insert EQ', from, to, (x) => applyEq(i, band, x));
  }
}

final mixerProvider = NotifierProvider<Mixer, List<InsertModel>>(Mixer.new);

/// [soloHeard] of the mixer now.
final soloHeardProvider = Provider<Set<int>?>((ref) => soloHeard(ref.watch(mixerProvider)));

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

/// A continuous control of the Mixer: how to read and set it live.
class LiveParam<T> {
  const LiveParam(this.id, this.label, this.read, this.apply);

  /// Equal for the same control.
  final Object id;
  final String label;

  /// Null when it is gone (a removed send).
  final T? Function() read;
  final bool Function(T) apply;
}

/// An open drag on a [LiveParam] (see [Mixer.beginDrag]). Once ended or
/// cancelled, by anyone, [set] and [end] do nothing.
class LiveDrag<T> {
  LiveDrag._(this._mx, this.param) : _from = param.read();
  final Mixer _mx;
  final LiveParam<T> param;
  final T? _from;

  bool get active => identical(_mx._live, this);

  void set(T v) {
    if (active && _from != null) param.apply(v);
  }

  /// Records the drag as one undo step.
  void end() {
    if (active) _mx._endDrag(commit: true);
  }

  /// [end] for a widget that goes away: after the tree has settled.
  void endLater() => Future.microtask(end);

  void _commit(History h) {
    final from = _from, now = param.read();
    if (from == null || now == null || now == from) return;
    h.run(_LiveCommand<T>(param, from, now));
  }

  void _cancel() {
    if (_from case final from? when param.read() != from) param.apply(from);
  }
}

class _LiveNudge<T> extends _LiveCommand<T> {
  _LiveNudge(super.param, super.from, super.to);
}

/// A control taken from one value to another.
class _LiveCommand<T> implements ControlMove {
  _LiveCommand(this.param, this.from, this.to);
  final LiveParam<T> param;
  final T from;
  T to;
  @override
  String get label => param.label;

  @override
  List<ControlPart> get controls =>
      [ControlPart(param.id, before: from, read: param.read, write: (v) => param.apply(v as T))];

  @override
  bool apply(ProjectState s) => param.apply(to);

  @override
  void revert(ProjectState s) => param.apply(from);
}

/// Inserts [a] and [b] change places. Automations still called after the
/// insert ("Volume (Insert 3)") are renamed with it.
class _MoveInsertCommand implements EditCommand, GuardedCommand {
  _MoveInsertCommand(this._mx, this.a, this.b);
  final Mixer _mx;
  final int a, b;
  var _oldNames = <int, String>{};

  @override
  String get label => 'Move insert';

  @override
  bool mayStep() => _mx._mayMoveInserts();

  @override
  bool apply(ProjectState s) {
    final old = _mx._swapRenaming(a, b);
    if (old == null) return false;
    _oldNames = old;
    return true;
  }

  @override
  void revert(ProjectState s) => _mx._swapBack(a, b, _oldNames);
}

/// A run of wheel notches that moves the effect of slot [from] to [to].
class _SlotRun implements EditCommand {
  _SlotRun(this.insert, this.from, this.to, this.move);
  final int insert, from;
  int to;
  final bool Function(int from, int to) move;
  @override
  String get label => 'Move effect';
  @override
  bool apply(ProjectState s) => from == to || move(from, to);
  @override
  void revert(ProjectState s) {
    if (from != to) move(to, from);
  }
}

/// An open drag of an effect to another slot (see [Mixer.beginSlotDrag]).
/// Nothing moves before [drop]; once ended, by anyone, it does nothing.
class SlotDrag {
  SlotDrag._(this._mx, this.insert, this.slot, this._onEnd);
  final Mixer _mx;
  final int insert, slot;
  final void Function() _onEnd;

  bool get active => identical(_mx._slotDrag, this);

  void drop(int to) {
    if (!active) return;
    cancel();
    _mx.moveFx(insert, slot, to);
  }

  void cancel() {
    if (active) _mx._endDrag(commit: false);
  }

  /// [cancel] for a widget that goes away: after the tree has settled.
  void cancelLater() => Future.microtask(cancel);
}

/// The slot saved as [f], with values the engine accepts; null for an unknown effect.
FxSlot? slotFromDoc(FxDoc f) {
  final spec = fxType(f.type);
  if (spec == null) return null;
  FxState clean(List<double> ps, double mix) => FxState([
        for (var p = 0; p < spec.params.length; p++)
          p < ps.length && ps[p].isFinite ? ps[p].clamp(0.0, 1.0) : spec.params[p].defaultValue,
      ], mix.isFinite ? mix.clamp(0.0, 1.0) : 1);
  final s = clean(f.params, f.mix);
  return FxSlot(
    type: f.type,
    name: f.name,
    enabled: f.enabled,
    mix: s.mix,
    params: s.params,
    colorIndex: f.colorIndex,
    other: f.other == null ? null : clean(f.other!.$1, f.other!.$2),
    onB: f.onB,
  );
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

ControlPart _fxPart(Mixer mx, int i, int k, int param, double before) => ControlPart(
      AutoTarget(kAutoFxParam, i, k, param),
      before: before,
      read: () => mx._fxValue(i, k, param),
      write: (v) => mx._applyFxValue(i, k, param, v as double),
    );

/// Parameters of a slot taken from one value to another ([kFxMixParam]: mix).
class _FxCommand implements ControlMove {
  _FxCommand(this._mx, this.insert, this.slot, this.from, this.to);
  final Mixer _mx;
  final int insert, slot;
  final Map<int, double> from, to;

  bool _set(Map<int, double> m) {
    var ok = true;
    m.forEach((p, v) => ok = _mx._applyFxValue(insert, slot, p, v) && ok);
    return ok;
  }

  @override
  List<ControlPart> get controls => [for (final e in from.entries) _fxPart(_mx, insert, slot, e.key, e.value)];

  @override
  String get label => 'Effect parameter';

  @override
  bool apply(ProjectState s) => _set(to);

  @override
  void revert(ProjectState s) => _set(from);
}

class _NudgeCommand implements ControlMove {
  _NudgeCommand(this._mx, this.at, this.from, this.to);
  final Mixer _mx;
  final (int, int, int) at; // insert, slot, param
  final double from;
  double to;
  bool set(double v) => _mx._applyFxValue(at.$1, at.$2, at.$3, v);

  @override
  List<ControlPart> get controls => [_fxPart(_mx, at.$1, at.$2, at.$3, from)];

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

  /// Recent peaks (mono, 0..1) of every insert, for the waveform view.
  final _wave = Float32List(kInsertCount * kWaveLength);
  int _waveAt = 0;

  /// Peak of [insert] [ago] updates ago (0 = the latest).
  double wave(int insert, int ago) => _wave[insert * kWaveLength + (_waveAt - 1 - ago) % kWaveLength];

  (double, double) level(int insert) => (_levels[insert * 2], _levels[insert * 2 + 1]);

  void update(Float32List peaks, Duration dt) {
    final fall = dt.inMicroseconds / 1000 / kMeterFallMs;
    for (var k = 0; k < _levels.length; k++) {
      final raw = k < peaks.length ? peaks[k].toDouble() : 0.0;
      final p = raw.isFinite && raw > 0 ? raw : 0.0;
      final decayed = _levels[k] - fall;
      _levels[k] = math.max(p, decayed > 0 ? decayed : 0.0);
    }
    for (var i = 0; i < kInsertCount; i++) {
      final l = i * 2 + 1 < peaks.length ? math.max(peaks[i * 2], peaks[i * 2 + 1]) : 0.0;
      _wave[i * kWaveLength + _waveAt] = l.isFinite && l > 0 ? math.min(l, 1.0) : 0;
    }
    _waveAt = (_waveAt + 1) % kWaveLength;
    notifyListeners();
  }

  void reset() {
    _levels.fillRange(0, _levels.length, 0);
    _wave.fillRange(0, _wave.length, 0);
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

/// Without a Q: slope 1, as in the engine.
double _shelfAlpha(double w, double? q) =>
    q == null ? math.sin(w) / 2 * math.sqrt2 : math.sin(w) / (2 * q);

_Coeffs _lowShelf(double f, double g, double rate, double? q) {
  final a = math.pow(10, g / 40).toDouble();
  final w = 2 * math.pi * _clampFreq(f, rate) / rate;
  final cw = math.cos(w), alpha = _shelfAlpha(w, q);
  final sa = 2 * math.sqrt(a) * alpha;
  return _norm(a * ((a + 1) - (a - 1) * cw + sa), 2 * a * ((a - 1) - (a + 1) * cw),
      a * ((a + 1) - (a - 1) * cw - sa), (a + 1) + (a - 1) * cw + sa,
      -2 * ((a - 1) + (a + 1) * cw), (a + 1) + (a - 1) * cw - sa);
}

_Coeffs _highShelf(double f, double g, double rate, double? q) {
  final a = math.pow(10, g / 40).toDouble();
  final w = 2 * math.pi * _clampFreq(f, rate) / rate;
  final cw = math.cos(w), alpha = _shelfAlpha(w, q);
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
/// shelf corners at freq×2.5 (low) and freq÷2.5 (high), Q 0.71 / 0.7 unless set, bands
/// with 0 dB gain bypassed.
double eqResponseDb(List<EqBand> bands, double f, double rate) {
  var db = 0.0;
  for (var k = 0; k < bands.length && k < 3; k++) {
    final b = bands[k];
    if (b.gain == 0) continue;
    final c = switch (k) {
      0 => _lowShelf(b.freq * _kShelfCorner, b.gain, rate, b.q),
      1 => _peak(b.freq, b.gain, b.q ?? _kPeakQ, rate),
      _ => _highShelf(b.freq / _kShelfCorner, b.gain, rate, b.q),
    };
    db += _magDb(c, f, rate);
  }
  return db;
}

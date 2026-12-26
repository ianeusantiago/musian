import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import 'app_settings.dart';
import 'automation.dart';
import 'automation_recording.dart';
import 'channel_misc.dart';
import 'channel_rack.dart';
import 'effects.dart' show kFxMixParam;
import 'hint.dart';
import 'history.dart';
import 'midi_input.dart';
import 'mixer.dart';
import 'project_state.dart';
import 'sampler_settings.dart';

/// A knob of a MIDI controller that moves a control of the project.
@immutable
class ControllerLink {
  const ControllerLink(
      {required this.device, required this.channel, required this.cc, required this.target, required this.name});

  /// Id of the input it was made with, its MIDI channel (0-15) and controller.
  final String device;
  final int channel, cc;

  /// The control, addressed as an automation of it; one link each.
  final AutoTarget target;
  final String name;

  ControllerLink at(AutoTarget t) => ControllerLink(device: device, channel: channel, cc: cc, target: t, name: name);

  @override
  bool operator ==(Object other) =>
      other is ControllerLink &&
      other.device == device &&
      other.channel == channel &&
      other.cc == cc &&
      other.target == target &&
      other.name == name;
  @override
  int get hashCode => Object.hash(device, channel, cc, target, name);
}

@immutable
class ControllerLinksState {
  const ControllerLinksState({this.links = const [], this.learning, this.several = false});
  final List<ControllerLink> links;

  /// The control that the next controller moved is linked to.
  final ({AutoTarget target, String name})? learning;

  /// Linking one control after another (Ctrl+J).
  final bool several;

  ControllerLink? of(AutoTarget t) => links.where((l) => l.target == t).firstOrNull;
}

/// The project's controller links. They are kept by automation target and go
/// where the automations go ([Automations.takeWhere] and `restore`).
class ControllerLinks extends Notifier<ControllerLinksState> {
  static const gestureEnd = Duration(milliseconds: 400);
  static const learnTime = Duration(seconds: 15);

  /// A controller that stays within this much for a second is at rest.
  static const _tremble = .012;

  /// How near its control a controller has to be to take it over.
  static const _near = .02;

  History get _history => ref.read(historyProvider.notifier);
  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  Mixer get _mixer => ref.read(mixerProvider.notifier);

  /// Last value each controller sent, and the value each control got from it.
  final _last = <(String, int, int), double>{};
  final _given = <AutoTarget, double>{};

  /// Where each control's controller came to rest or was last on the move, and when.
  final _rest = <AutoTarget, (double, int)>{};

  /// Of the running gesture: values to set after this poll (0..1), and those
  /// before it.
  final _next = <AutoTarget, double>{};
  final _from = <AutoTarget, double>{};
  Timer? _timer;

  /// The controller linked last, and when it was heard.
  (String, int, int)? _linked;
  int _linkedClock = 0;

  Timer? _learnTimer;

  @override
  ControllerLinksState build() {
    final inputs = ref.read(midiInputsProvider.notifier)
      ..addListener(_event)
      ..addPolled(_apply);
    ref.onDispose(() {
      _timer?.cancel();
      _stopLearning();
      inputs
        ..removeListener(_event)
        ..removePolled(_apply);
    });
    return const ControllerLinksState();
  }

  void _set({List<ControllerLink>? links, ({AutoTarget target, String name})? learning, bool? several}) =>
      state = ControllerLinksState(
          links: links == null ? state.links : List.unmodifiable(links),
          learning: learning,
          several: several ?? state.several);

  // ---- making links ----

  /// The next controller moved is linked to [t]; Esc or [learnTime] without one
  /// give up.
  void learn(AutoTarget t, String name) {
    _stopLearning();
    _set(learning: (target: t, name: name));
    _learnTimer = Timer(learnTime, cancelLearning);
    FocusManager.instance.addEarlyKeyEventHandler(_escape);
    ref.read(hintProvider.notifier).show(
        ref.read(projectProvider).audioOk
            ? 'Mova um botão do controlador para vincular a $name (Esc cancela)'
            : 'Para vincular $name, ligue o áudio: sem ele os controladores não chegam',
        duration: learnTime);
  }

  KeyEventResult _escape(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    cancelLearning();
    return KeyEventResult.handled;
  }

  void _stopLearning() {
    if (_learnTimer == null) return;
    _learnTimer!.cancel();
    _learnTimer = null;
    FocusManager.instance.removeEarlyKeyEventHandler(_escape);
  }

  void cancelLearning() {
    _stopLearning();
    if (state.learning == null) return;
    _set();
    ref.read(hintProvider.notifier).clear();
  }

  /// [l]'s control as it is called now.
  String nameOf(ControllerLink l) {
    final t = l.target;
    final inserts = ref.read(mixerProvider);
    if (insertAutoName(t, (i) => inserts.elementAtOrNull(i)?.name ?? '') case final name?) return name;
    if (t.kind == kAutoFxParam) {
      final s = inserts.elementAtOrNull(t.a)?.slots.elementAtOrNull(t.b);
      final p = s?.spec?.params.elementAtOrNull(t.c);
      return p == null ? l.name : automationName(p.fullName, s!.displayName);
    }
    final p = _param(t);
    final c = p == null ? null : _rack.byId(_rack.resolve(t.a));
    final auto = c == null || p!.of(c) == null ? null : p.automationIn(c);
    return auto == null ? l.name : automationName(auto.$2, c!.name);
  }

  /// Ctrl+J: click a control, move its controller, and so on; again to end.
  void toggleSeveral() {
    final on = !state.several;
    _stopLearning();
    _set(several: on);
    ref.read(hintProvider.notifier).show(on
        ? 'Vincular vários: clique em um controle e mova o botão do controlador. Ctrl+J termina'
        : 'Vincular vários: terminado', duration: Duration(seconds: on ? 30 : 4));
  }

  /// The user pressed the control of [t] on screen.
  void touched(AutoTarget t, String name) {
    if (state.several) learn(t, name);
  }

  void unlink(AutoTarget t) => _change([for (final l in state.links) if (l.target != t) l], 'Desvincular controlador');

  bool _change(List<ControllerLink> links, String label) =>
      _history.run(_LinksCommand(this, state.links, List.unmodifiable(links), label));

  /// [links] as they are now: channels follow undo's new ids.
  void applyLinks(List<ControllerLink> links) {
    _set(links: [for (final l in links) ?_live(l)], learning: state.learning);
  }

  ControllerLink? _live(ControllerLink l) {
    if (!l.target.onChannel) return l;
    final id = _rack.resolve(l.target.a);
    return _rack.byId(id) == null ? null : l.at(l.target.withA(id));
  }

  // ---- called by [Automations] ----

  /// Takes out the links whose target matches [test].
  List<ControllerLink> take(bool Function(AutoTarget) test) {
    _given.removeWhere((t, _) => test(t));
    _rest.removeWhere((t, _) => test(t));
    if (state.learning case final l? when test(l.target)) cancelLearning();
    final out = [for (final l in state.links) if (test(l.target)) l];
    if (out.isNotEmpty) {
      _set(links: [for (final l in state.links) if (!test(l.target)) l], learning: state.learning);
    }
    return out;
  }

  /// Puts [l] back, on its channel as it is called now.
  void restore(ControllerLink l) {
    final live = _live(l);
    if (live == null) return;
    _set(links: [for (final x in state.links) if (x.target != live.target) x, live], learning: state.learning);
  }

  void reset() {
    _linked = null;
    _stopLearning();
    _timer?.cancel();
    _rest.clear();
    _from.clear();
    _next.clear();
    _given.clear();
    _history.openTurn = null;
    state = const ControllerLinksState();
  }

  void loadFrom(ProjectDocument doc, Map<int, int> channelIds) {
    final out = <AutoTarget, ControllerLink>{};
    for (final d in doc.controllerLinks) {
      var t = AutoTarget(d.kind, d.a, d.b, d.c);
      if (t.onChannel) {
        final ch = channelIds[d.a];
        if (ch == null) continue;
        t = t.withA(ch);
      }
      out[t] = ControllerLink(device: d.device, channel: d.channel, cc: d.cc, target: t, name: d.name);
    }
    _set(links: [...out.values]);
  }

  // ---- moving controls ----

  bool get pickup => ref.read(appSettingsProvider).get(kMidiSettings, 'pickup', true);
  void setPickup(bool on) => ref.read(appSettingsProvider.notifier).set(kMidiSettings, 'pickup', on);

  void _event(MidiEvent e) {
    if (e.type != MidiEventType.controller || e.data >= 120) return; // 120+: not knobs
    final inputs = ref.read(midiInputsProvider);
    final device = inputs.where((d) => d.handle == e.device).firstOrNull?.id ?? '';
    final key = (device, e.midiChannel, e.data);
    final before = _last[key];
    _last[key] = e.value;
    if (state.learning case final want?) {
      // The turn that made the last link may still go on: it is not for this one.
      if (key == _linked && e.clock - _linkedClock < ref.read(projectProvider).sampleRate ~/ 2) {
        _linkedClock = e.clock;
        return;
      }
      _linked = key;
      _linkedClock = e.clock;
      final link = ControllerLink(
          device: device, channel: e.midiChannel, cc: e.data, target: want.target, name: want.name);
      _stopLearning();
      _set();
      if (valueOf(want.target) == null) return; // its control went away
      _change([for (final l in state.links) if (l.target != want.target) l, link], 'Vincular controlador');
      ref.read(hintProvider.notifier).show('${want.name}: vinculado ao controlador ${e.data}');
      return;
    }
    for (final l in state.links) {
      if (l.cc != e.data || l.channel != e.midiChannel) continue;
      if (l.device != device && inputs.any((d) => d.id == l.device)) continue;
      if (_atRest(l.target, e)) continue;
      final now = _next[l.target] ?? valueOf(l.target);
      if (now == null) continue;
      if (pickup && !_caught(l.target, now, before, e.value)) continue;
      if (!_from.containsKey(l.target)) {
        ref.read(mixerProvider.notifier).endDragOf(l.target); // the controller takes it from the mouse
        ref.read(channelRackProvider.notifier).endKnobDragOf(l.target);
        _from[l.target] = rawOf(l.target)!;
      }
      _next[l.target] = _given[l.target] = e.value;
      ref.read(automationRecorderProvider).moved(l.target, nameOf(l), now, e.value,
          tick: e.state == MidiEventState.playing ? e.tick : null, open: true);
    }
  }

  /// A worn controller keeps sending values around one: after a second of that
  /// it is taken as still, and its turn can end.
  bool _atRest(AutoTarget t, MidiEvent e) {
    final at = _rest[t];
    if (at == null || (e.value - at.$1).abs() > _tremble) {
      _rest[t] = (e.value, e.clock);
      return false;
    }
    if (e.clock - at.$2 <= ref.read(projectProvider).sampleRate) return false;
    if (_from.containsKey(t)) endGesture();
    return true;
  }

  /// Whether the controller has the control at [now]: it moved it last, stands
  /// near it or just passed it.
  bool _caught(AutoTarget t, double now, double? before, double v) =>
      ((_given[t] ?? -1) - now).abs() <= _near ||
      (v - now).abs() <= _near ||
      before != null && (before - now) * (v - now) <= 0;

  /// After each poll: only the last value of each control is set.
  void _apply() {
    if (_next.isEmpty) return;
    _flush();
    _history.openTurn = endGesture; // before any other step, undo or redo
    _timer?.cancel();
    _timer = Timer(gestureEnd, endGesture);
  }

  void _flush() {
    final next = Map.of(_next);
    _next.clear();
    for (final e in next.entries) {
      _write(e.key, e.value);
      _given[e.key] = valueOf(e.key) ?? e.value; // whole values are rounded
    }
  }

  /// Ends the running turn: one undo step, or back to where it began when an
  /// undo is loading.
  void endGesture() {
    _timer?.cancel();
    if (_from.isEmpty) return;
    _flush();
    if (_history.openTurn == endGesture) _history.openTurn = null;
    final from = Map.of(_from), to = <AutoTarget, double>{};
    _from.clear();
    for (final t in from.keys) {
      if (rawOf(t) case final v? when v != from[t]) to[t] = v;
    }
    if (to.isEmpty) return;
    if (!_history.run(_MoveCommand(this, from, to))) {
      for (final t in to.keys) {
        writeRaw(t, from[t]!);
      }
    }
  }

  // ---- the controls by their address ----

  static ChannelParam? _param(AutoTarget t) => switch (t.kind) {
        kAutoChannelVolume => ChannelParam.volume,
        kAutoChannelPan => ChannelParam.pan,
        kAutoChannelPitch => ChannelParam.pitch,
        kAutoSynthParam => ChannelParam.synth(t.b),
        kAutoInstrumentParam => ChannelParam.instrument(t.b),
        kAutoModX => ChannelParam.sampler(insFilter(InsP.modX)),
        kAutoModY => ChannelParam.sampler(insFilter(InsP.modY)),
        kAutoLevelPan => const ChannelParam.misc(MiP.levelPan),
        kAutoLevelVol => const ChannelParam.misc(MiP.levelVol),
        kAutoLevelModX => const ChannelParam.misc(MiP.levelModX),
        kAutoLevelModY => const ChannelParam.misc(MiP.levelModY),
        _ => null,
      };

  /// Range of the values of [t] (automations use 0..1); null: no such control.
  (double, double)? _range(AutoTarget t) {
    switch (t.kind) {
      case kAutoInsertVolume:
        return (0, kInsertMaxVolume);
      case kAutoInsertPan:
        return (-1, 1);
      case kAutoSendLevel:
        return (0, kSendMaxLevel);
      case kAutoFxParam || kAutoMasterVolume:
        return (0, 1);
    }
    final p = _param(t);
    final c = p == null ? null : _rack.byId(_rack.resolve(t.a));
    if (c == null || p!.of(c) == null) return null;
    final r = p.rangeIn(c);
    return (r.min, r.max);
  }

  /// The control's own value; null when it is not there.
  double? rawOf(AutoTarget t) {
    final inserts = ref.read(mixerProvider);
    final m = inserts.elementAtOrNull(t.a < 0 ? inserts.length : t.a);
    switch (t.kind) {
      case kAutoInsertVolume:
        return m?.volume;
      case kAutoInsertPan:
        return m?.pan;
      case kAutoFxParam:
        final s = m?.slots.elementAtOrNull(t.b);
        return t.c == kFxMixParam ? (s == null || s.isEmpty ? null : s.mix) : s?.params.elementAtOrNull(t.c);
      case kAutoSendLevel:
        final s = m?.sends[t.b];
        return s == null || s.sidechain ? null : s.level;
      case kAutoMasterVolume:
        return ref.read(projectProvider).masterVolume;
    }
    final c = _rack.byId(_rack.resolve(t.a));
    return c == null ? null : _param(t)?.of(c);
  }

  void writeRaw(AutoTarget t, double v) {
    switch (t.kind) {
      case kAutoInsertVolume:
        _mixer.applyVolume(t.a, v);
      case kAutoInsertPan:
        _mixer.applyPan(t.a, v);
      case kAutoFxParam:
        t.c == kFxMixParam ? _mixer.applyFxMix(t.a, t.b, v) : _mixer.applyFxParam(t.a, t.b, t.c, v);
      case kAutoSendLevel:
        _mixer.applySendLevel(t.a, t.b, v);
      case kAutoMasterVolume:
        ref.read(projectProvider.notifier).setMasterVolume(v);
      default:
        final p = _param(t);
        if (p != null && rawOf(t) != null) _rack.applyKnob(t.a, p, v);
    }
  }

  /// Where the control of [t] stands, 0..1; null when it is not there.
  double? valueOf(AutoTarget t) {
    final v = rawOf(t), r = _range(t);
    return v == null || r == null ? null : (v - r.$1) / (r.$2 - r.$1);
  }

  double? toRaw(AutoTarget t, double v) {
    final r = _range(t);
    return r == null ? null : r.$1 + v * (r.$2 - r.$1);
  }

  void _write(AutoTarget t, double v) {
    if (toRaw(t, v) case final x?) writeRaw(t, x);
  }
}

final controllerLinksProvider = NotifierProvider<ControllerLinks, ControllerLinksState>(ControllerLinks.new);

class _LinksCommand implements EditCommand {
  _LinksCommand(this.links, this.from, this.to, this.label);
  final ControllerLinks links;
  final List<ControllerLink> from, to;
  @override
  final String label;

  @override
  bool apply(ProjectState s) {
    links.applyLinks(to);
    return true;
  }

  @override
  void revert(ProjectState s) => links.applyLinks(from);
}

class _MoveCommand implements ControlMove {
  _MoveCommand(this.links, this.from, this.to);
  final ControllerLinks links;

  /// Own values of the controls.
  final Map<AutoTarget, double> from, to;

  @override
  List<ControlPart> get controls => [
        for (final t in to.keys)
          ControlPart(t, before: from[t], read: () => links.rawOf(t), write: (v) {
            links.writeRaw(t, v as double);
            return true;
          }),
      ];

  @override
  bool apply(ProjectState s) {
    to.forEach(links.writeRaw);
    return true;
  }

  @override
  void revert(ProjectState s) {
    for (final t in to.keys) {
      links.writeRaw(t, from[t]!);
    }
  }

  @override
  String get label => 'Controlador';
}

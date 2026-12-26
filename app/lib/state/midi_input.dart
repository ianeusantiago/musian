import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import 'app_settings.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'project_state.dart';

const kMidiSettings = 'midi';
const kMidiCurveNames = ['Suave', 'Linear', 'Forte'];
const kMaxBendSemitones = 24.0;

/// How one input is used: a program setting, kept by the input's id.
@immutable
class MidiDeviceSettings {
  const MidiDeviceSettings({this.on = true, this.curve = MidiCurve.linear, this.bend = 2});
  final bool on;
  final int curve;
  final double bend;

  /// From JSON; what is missing or damaged is the default.
  static MidiDeviceSettings from(Object? raw) {
    if (raw is! Map) return const MidiDeviceSettings();
    final (on, curve, bend) = (raw['on'], raw['curve'], raw['bend']);
    return MidiDeviceSettings(
      on: on is bool ? on : true,
      curve: curve is int && curve >= 0 && curve < kMidiCurveNames.length ? curve : MidiCurve.linear,
      bend: bend is num && bend.isFinite ? bend.toDouble().clamp(0, kMaxBendSemitones) : 2,
    );
  }

  Map<String, Object?> toJson() => {'on': on, 'curve': curve, 'bend': bend};

  MidiDeviceSettings copyWith({bool? on, int? curve, double? bend}) =>
      MidiDeviceSettings(on: on ?? this.on, curve: curve ?? this.curve, bend: bend ?? this.bend);

  @override
  bool operator ==(Object other) =>
      other is MidiDeviceSettings && other.on == on && other.curve == curve && other.bend == bend;
  @override
  int get hashCode => Object.hash(on, curve, bend);
}

/// A MIDI input that is plugged in.
@immutable
class MidiDevice {
  const MidiDevice({required this.id, required this.name, required this.settings, this.handle = 0, this.busy = false});
  final String id, name;
  final MidiDeviceSettings settings;

  /// Engine handle ([MidiEvent.device]) while open, else 0.
  final int handle;

  /// Another program holds it.
  final bool busy;

  bool get on => settings.on;
  int get curve => settings.curve;
  double get bend => settings.bend;

  @override
  bool operator ==(Object other) =>
      other is MidiDevice &&
      other.id == id &&
      other.name == name &&
      other.settings == settings &&
      other.handle == handle &&
      other.busy == busy;
  @override
  int get hashCode => Object.hash(id, name, settings, handle, busy);
}

/// The MIDI inputs: opens what is plugged in (unless switched off), sends its
/// settings after every open, points the devices at the selected channel, and
/// hands every event the engine stamped to the listeners, in order.
class MidiInputs extends Notifier<List<MidiDevice>> {
  static const scanPeriod = Duration(milliseconds: 1500);
  static const pollPeriod = Duration(milliseconds: 16);

  /// Polls after the last reason to: what the engine lets go of comes late.
  static const _lastPolls = 30;

  EngineApi get _engine => ref.read(engineProvider);
  AppSettingsStore get _settings => ref.read(appSettingsProvider.notifier);

  Timer? _scan, _poll;
  int _scans = -1;
  int _idle = 0;
  final _reasons = <Object>{};
  final _listeners = <void Function(MidiEvent)>[];
  final _polled = <void Function()>[];

  /// Ids the user was told about.
  final _told = <String>{};

  /// Handle of the device last heard from; notifies at every event.
  final activity = _Activity();

  @override
  List<MidiDevice> build() {
    ref.onDispose(() {
      _scan?.cancel();
      _poll?.cancel();
      activity.dispose();
    });
    ref.listen(selectedChannelModelProvider.select((c) => c == null || c.isUnknown ? 0 : c.id), (_, id) {
      if (!_engine.setMidiTarget(id)) _engine.setMidiTarget(0);
    }, fireImmediately: true);
    ref.listen(appSettingsProvider.select((s) => s.sections[kMidiSettings]), (_, _) => _follow());
    return const [];
  }

  /// Looks for inputs from now on.
  void start() {
    if (_scan != null) return;
    _look();
    _scan = Timer.periodic(scanPeriod, (_) => _look());
  }

  /// The engine reads the devices on a thread of its own; the list is taken
  /// once that is done.
  void _look() {
    final n = _engine.midiRescan();
    if (n == _scans) return;
    _scans = n;
    _sync();
  }

  MidiDeviceSettings settingsOf(String id) =>
      MidiDeviceSettings.from(ref.read(appSettingsProvider).get<Map<String, Object?>>(kMidiSettings, 'devices', const {})[id]);

  void _sync() {
    final list = [for (final d in _engine.midiInputs()) _use(d)];
    _told.removeWhere((id) => !list.any((d) => d.id == id));
    if (!listEquals(list, state)) state = List.unmodifiable(list);
    _pace();
  }

  /// Opens or closes [d] as its settings say.
  MidiDevice _use(MidiInput d) {
    final s = settingsOf(d.id);
    var handle = d.handle;
    var busy = false;
    if (!s.on && handle > 0) {
      _engine.midiClose(handle);
      handle = 0;
    } else if (s.on && handle == 0) {
      handle = _engine.midiOpen(d.id);
      if (handle > 0) {
        _engine.midiConfig(handle, curve: s.curve, bendSemitones: s.bend);
        _told.remove(d.id);
      } else {
        busy = handle == -3;
        if (_told.add(d.id)) {
          ref.read(hintProvider.notifier).show(busy
              ? 'Outro programa está usando "${d.name}"'
              : handle == -5
                  ? 'Até 8 teclados e controladores MIDI ao mesmo tempo'
                  : 'Não foi possível abrir "${d.name}"');
        }
        handle = 0;
      }
    }
    return MidiDevice(id: d.id, name: d.name, settings: s, handle: handle, busy: busy);
  }

  void setOn(String id, bool on) => _set(id, settingsOf(id).copyWith(on: on));
  void setCurve(String id, int curve) => _set(id, settingsOf(id).copyWith(curve: curve));
  void setBend(String id, double semitones) =>
      _set(id, settingsOf(id).copyWith(bend: semitones.clamp(0, kMaxBendSemitones).toDouble()));

  void _set(String id, MidiDeviceSettings s) {
    _settings.setEntry(kMidiSettings, 'devices', id, s.toJson());
    _follow();
  }

  /// The settings changed, or came after a slow start.
  void _follow() {
    final old = state;
    if (old.every((d) => settingsOf(d.id) == d.settings)) return;
    MidiDevice now(MidiDevice d) {
      final s = settingsOf(d.id);
      return s.on == d.on
          ? MidiDevice(id: d.id, name: d.name, settings: s, handle: d.handle, busy: d.busy)
          : _use((id: d.id, name: d.name, handle: d.handle));
    }

    state = List.unmodifiable([for (final d in old) now(d)]);
    for (final (i, d) in state.indexed) {
      if (d.settings != old[i].settings && d.handle > 0) {
        _engine.midiConfig(d.handle, curve: d.curve, bendSemitones: d.bend);
      }
    }
    _pace();
  }

  // ---- events ----

  void addListener(void Function(MidiEvent) f) => _listeners.add(f);
  void removeListener(void Function(MidiEvent) f) => _listeners.remove(f);

  /// Called when all events of a poll were handed over.
  void addPolled(void Function() f) => _polled.add(f);
  void removePolled(void Function() f) => _polled.remove(f);

  /// Reads events while [who] wants them, with no device open too (the app's
  /// own live notes).
  void keepPolling(Object who, bool on) {
    on ? _reasons.add(who) : _reasons.remove(who);
    _pace();
  }

  void _pace() {
    if (_reasons.isNotEmpty || state.any((d) => d.handle > 0)) {
      _idle = 0;
      _poll ??= Timer.periodic(pollPeriod, (_) => poll());
    }
  }

  /// Hands over what was played since the last time.
  void poll() {
    for (final e in _engine.midiPoll()) {
      if (e.device > 0) activity.hit(e.device);
      for (final f in [..._listeners]) {
        f(e);
      }
    }
    for (final f in [..._polled]) {
      f();
    }
    if (_reasons.isNotEmpty || state.any((d) => d.handle > 0)) return;
    if (++_idle >= _lastPolls) {
      _poll?.cancel();
      _poll = null;
    }
  }
}

class _Activity extends ChangeNotifier {
  int device = 0;
  void hit(int d) {
    device = d;
    notifyListeners();
  }
}

final midiInputsProvider = NotifierProvider<MidiInputs, List<MidiDevice>>(MidiInputs.new);

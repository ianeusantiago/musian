import 'dart:async';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import '../theme/settings.dart';
import 'hint.dart';
import 'channel_rack.dart' show CompoundCommand;
import 'history.dart';
import 'note_recording.dart';
import 'project_state.dart';
import 'save_dialog.dart';

const kInputModeNames = ['canal 1', 'canal 2', 'estéreo'];
const kNoAccessHint = 'Sem acesso ao microfone — verifique a privacidade do Windows';
const kMissingInputHint = 'Dispositivo de entrada não encontrado';
const kDroppedHint = 'Gravação perdeu áudio — aumente o buffer';
const kRecordErrorHint = 'Erro ao gravar — disco cheio ou sem permissão';
const kDiscardedHint = 'Gravação descartada';
const kRecordTimeoutHint = 'A gravação está demorando para terminar: ela entra no projeto assim que terminar';
const kRecordFolderName = 'Gravações';

/// An insert's audio input: device id, channel mode (0 canal 1, 1 canal 2,
/// 2 estéreo) and the device name (kept to show a missing device).
@immutable
class InsertInput {
  const InsertInput(this.deviceId, this.mode, this.name);
  final String deviceId;
  final int mode;
  final String name;

  @override
  bool operator ==(Object other) =>
      other is InsertInput && other.deviceId == deviceId && other.mode == mode && other.name == name;

  @override
  int get hashCode => Object.hash(deviceId, mode, name);
}

typedef InputOption = ({String label, String? deviceId, int mode});

@immutable
class RecordingModel {
  const RecordingModel({
    this.devices = const [],
    this.inputs = const {},
    this.armed = const {},
    this.monitorOff = const {},
    this.record = false,
    this.countIn = false,
    this.recording = false,
  });

  final List<InputDevice> devices;

  /// Insert (1..64) → input.
  final Map<int, InsertInput> inputs;
  final Set<int> armed;

  /// Inserts whose "Monitorar" is off (default on).
  final Set<int> monitorOff;

  /// Transport Record button.
  final bool record;

  /// "Contagem": 1 bar of click before recording starts.
  final bool countIn;

  /// A pass is counting in or recording.
  final bool recording;

  RecordingModel copyWith({
    List<InputDevice>? devices,
    Map<int, InsertInput>? inputs,
    Set<int>? armed,
    Set<int>? monitorOff,
    bool? record,
    bool? countIn,
    bool? recording,
  }) =>
      RecordingModel(
        devices: devices ?? this.devices,
        inputs: inputs ?? this.inputs,
        armed: armed ?? this.armed,
        monitorOff: monitorOff ?? this.monitorOff,
        record: record ?? this.record,
        countIn: countIn ?? this.countIn,
        recording: recording ?? this.recording,
      );
}

/// Audio inputs, arming and recording passes (plan 14). The engine records;
/// this places the finished takes on the Playlist as one undo step "Gravar".
class Recording extends Notifier<RecordingModel> {
  EngineApi get _engine => ref.read(engineProvider);
  NoteRecording get _notes => ref.read(noteRecordingProvider.notifier);
  bool _passActive = false;

  /// Bumped when a pass is abandoned (New/Open): its takes are not placed.
  int _gen = 0;
  int _startPos = 0;
  bool _collectedThisPlay = true;

  /// This Play planned a pass (Record on and the engine state reset below 3);
  /// only then may a pass that is already finished be collected (a stale
  /// 3/4 from an earlier, reported pass must not re-show its hints).
  bool _passThisPlay = false;

  /// How long Stop waits for the writer before the timeout hint (it keeps
  /// polling afterwards).
  @visibleForTesting
  Duration pollTimeout = const Duration(seconds: 3);

  /// Completes when the last pass's takes have been placed (tests).
  Future<bool>? lastCollect;

  /// The collections still at work: a pass may begin before the last one ended.
  final _placing = <Future<bool>>{};

  /// A take is being recorded or is not in the project yet.
  bool get unplaced => live || _placing.isNotEmpty;

  /// Waits until the takes of the passes that were stopped are in the project;
  /// false if some did not make it.
  Future<bool> placed() async => !(await Future.wait(_placing.toList())).contains(false);

  /// Counting in or recording right now.
  bool get live {
    final s = _engine.recordState();
    return _passActive || (ref.read(projectProvider).isPlaying && (s == 1 || s == 2));
  }

  /// Stops a live pass; its takes go to the project, as with Stop. Counted by
  /// [SaveGate.writing] until they are there.
  void stopAndKeep() {
    if (!live) return;
    _passActive = true; // the ticker may not have seen it yet
    ref.read(projectProvider.notifier).pause(); // the listener collects
    _collect();
  }

  @override
  RecordingModel build() {
    ref.read(noteRecordingProvider); // tells the engine what to record
    final comp = settingsProvider.select((s) => s.latencyCompMs);
    _engine.setLatencyCompMs(ref.read(comp));
    ref.listen(comp, (_, ms) => _engine.setLatencyCompMs(ms));
    _engine.setRecordFolder('');
    ref.onDispose(() => _gen++);
    ref.listen(projectProvider.select((p) => p.isPlaying), (_, playing) {
      if (playing) {
        _collectedThisPlay = false;
        _passThisPlay = state.record && _engine.recordState() < 3;
        if (state.record) _notes.begin();
        return;
      }
      // Also a short pass the ticker never saw recording.
      if (!_passActive && _passThisPlay && !_collectedThisPlay && _engine.recordState() >= 1) {
        _passActive = true;
      }
      _passActive ? _collect() : _notes.end();
    });
    return const RecordingModel();
  }

  /// Re-reads the capture endpoints.
  void refreshDevices() => state = state.copyWith(devices: _engine.inputDevices());

  /// Records into `<folder of [projectPath]>/Gravações`, or the engine
  /// default (Documents\Musian\Gravações) when the project is unsaved.
  void setProjectPath(String? projectPath) {
    if (projectPath == null) {
      _engine.setRecordFolder('');
    } else {
      _engine.setRecordFolder('${File(projectPath).parent.path}${Platform.pathSeparator}$kRecordFolderName');
    }
  }

  static String _deviceLabel(InputDevice d) => d.isDefault ? '${d.name} (padrão)' : d.name;

  /// Choices for insert [insert]'s input menu ("nenhuma" first); empty for Master.
  List<InputOption> inputOptions(int insert) {
    if (insert < 1) return const [];
    return [
      (label: 'nenhuma', deviceId: null, mode: 0),
      for (final d in state.devices)
        for (final m in [0, if (d.channels >= 2) 1, 2])
          (label: '${_deviceLabel(d)} — ${kInputModeNames[m]}', deviceId: d.id, mode: m),
    ];
  }

  /// "nenhuma", "device — mode", or "... (desconectado)" when missing.
  String inputLabel(int insert) {
    final x = state.inputs[insert];
    if (x == null) return 'nenhuma';
    final mode = kInputModeNames[x.mode.clamp(0, 2)];
    for (final d in state.devices) {
      if (d.id == x.deviceId) return '${_deviceLabel(d)} — $mode';
    }
    return '${x.name.isEmpty ? 'Entrada' : x.name} — $mode (desconectado)';
  }

  /// Sets insert [insert]'s input ([deviceId] null = none). Errors show a hint.
  bool setInput(int insert, String? deviceId, int mode) {
    if (insert < 1) return false;
    final r = _engine.setInsertInput(insert, deviceId, mode);
    if (r != 0) {
      _refused(r);
      return false;
    }
    final inputs = Map.of(state.inputs);
    if (deviceId == null) {
      inputs.remove(insert);
    } else {
      final name = state.devices.where((d) => d.id == deviceId).firstOrNull?.name ?? '';
      inputs[insert] = InsertInput(deviceId, mode, name);
    }
    state = state.copyWith(inputs: inputs);
    return true;
  }

  void _refused(int r) => ref.read(hintProvider.notifier).show(switch (r) {
        -3 => kNoAccessHint,
        -2 => kMissingInputHint,
        _ => 'Não foi possível usar essa entrada',
      });

  void toggleArm(int insert) {
    if (insert < 1) return;
    final on = !state.armed.contains(insert);
    _engine.armInsert(insert, on);
    state = state.copyWith(armed: on ? {...state.armed, insert} : ({...state.armed}..remove(insert)));
  }

  void toggleMonitor(int insert) {
    if (insert < 1) return;
    final on = state.monitorOff.contains(insert);
    _engine.setInsertMonitor(insert, on);
    state = state.copyWith(
        monitorOff: on ? ({...state.monitorOff}..remove(insert)) : {...state.monitorOff, insert});
  }

  /// Inserts [a] and [b] changed places: input, arming and monitoring go along.
  /// An input the engine refuses stays listed, as in a loaded project, so
  /// moving back (undo) tries it again.
  void applySwap(int a, int b) {
    final (ia, ib) = (state.inputs[a], state.inputs[b]);
    Set<int> swap(Set<int> s) => {for (final i in s) i == a ? b : i == b ? a : i};
    final next = state.copyWith(
      inputs: {for (final e in state.inputs.entries) if (e.key == a) b: e.value else if (e.key == b) a: e.value else e.key: e.value},
      armed: swap(state.armed),
      monitorOff: swap(state.monitorOff),
    );
    for (final (i, had, x) in [(a, ia, ib), (b, ib, ia)]) {
      if (had != x) {
        final r = _engine.setInsertInput(i, x?.deviceId, x?.mode ?? 0);
        if (r != 0) {
          _engine.setInsertInput(i, null, 0); // not the other insert's
          _refused(r);
        }
      }
      if (state.armed.contains(i) != next.armed.contains(i)) _engine.armInsert(i, next.armed.contains(i));
      if (state.monitorOff.contains(i) != next.monitorOff.contains(i)) {
        _engine.setInsertMonitor(i, !next.monitorOff.contains(i));
      }
    }
    state = next;
  }

  void toggleRecord() {
    state = state.copyWith(record: !state.record);
    if (!state.record) _notes.stopWaiting();
    _engine.setRecord(state.record, countIn: state.countIn);
  }

  /// Lets the next pass count in, if that is on ([on] false: not that one).
  void allowCountIn(bool on) => _engine.setRecord(state.record, countIn: on && state.countIn);

  void toggleCountIn() {
    state = state.copyWith(countIn: !state.countIn);
    _engine.setRecord(state.record, countIn: state.countIn);
  }

  /// Polled while playing: notices a pass starting / ending on its own (lost
  /// input), and stops SONG at the end of the last clip when loop is off.
  void tick() {
    final project = ref.read(projectProvider);
    if (!project.isPlaying) return;
    final s = _engine.recordState();
    if (!_passActive) {
      if (s >= 3 && _passThisPlay && !_collectedThisPlay) {
        _passActive = true; // missed short pass (e.g. lost input)
        _collect();
        return;
      }
      if (s == 1 || s == 2) {
        _passActive = true;
        _startPos = _engine.position;
        state = state.copyWith(recording: true);
      }
      return;
    }
    if (s == 2 && project.songMode && project.loop == null) {
      var end = 0;
      for (final t in project.tracks) {
        for (final c in t.clips) {
          final ps = ref.read(projectProvider.notifier);
          end = math.max(end, ps.realFrame(ps.clipEnd(c)));
        }
      }
      if (end > _startPos && _engine.position >= end) {
        ref.read(projectProvider.notifier).pause();
        return; // the isPlaying listener collects
      }
    }
    if (s == 0 || s >= 3) _collect();
  }

  void _collect() {
    if (!_passActive) return;
    _passActive = false;
    _collectedThisPlay = true;
    final work = ref.read(saveGateProvider).track(_finish(_notes.end()).catchError((_) => false));
    lastCollect = work;
    _placing.add(work);
    work.whenComplete(() => _placing.remove(work));
  }

  /// New/Open: ends a live pass without placing its takes (files stay on disk),
  /// so they never land in the next project.
  void abandonPass() {
    final s = _engine.recordState();
    final live = _passActive || s == 1 || s == 2;
    _gen++;
    _passActive = false;
    _collectedThisPlay = true;
    _passThisPlay = false;
    if (live) _engine.stop();
    _notes.abandon();
    // The engine drops the queue and the live pass's takes when it ends.
    _engine.discardRecording();
    lastCollect = Future.value(true);
    _placing.clear();
    if (!live) return;
    state = state.copyWith(recording: false);
    ref.read(hintProvider.notifier).show(kDiscardedHint);
  }

  /// Polls every [step] until the pass is no longer counting in / recording,
  /// for at most [limit]; returns the last state.
  Future<int> _waitDone(Duration step, [Duration? limit]) async {
    final gen = _gen;
    var s = _engine.recordState();
    for (var i = 0; (limit == null || step * i < limit) && (s == 1 || s == 2); i++) {
      await Future<void>.delayed(step);
      if (gen != _gen) return s; // abandoned or disposed
      s = _engine.recordState();
    }
    return s;
  }

  /// False when the takes, or part of them, did not make it: the user was told.
  Future<bool> _finish(NoteTake? played) async {
    final gen = _gen;
    // The writer drains and renames after Stop; wait for it (bounded).
    var s = await _waitDone(const Duration(milliseconds: 20), pollTimeout);
    if (gen != _gen) return true;
    state = state.copyWith(recording: false);
    final hint = ref.read(hintProvider.notifier);
    if (s == 1 || s == 2) {
      // Place the takes once the writer ends, however late (same project).
      hint.show(kRecordTimeoutHint);
      s = await _waitDone(const Duration(milliseconds: 100));
      if (gen != _gen) return true;
    }
    if (s == 4) hint.show(kRecordErrorHint);
    if (_engine.recordDropped() > 0) hint.show(kDroppedHint);
    if (s < 3) return true;
    if (played != null) await _notes.settle(played);
    if (gen != _gen) return true;
    // Read-and-clear until empty (takes of earlier passes may be queued).
    final takes = <RecordTake>[];
    for (var k = 0; k < 8; k++) {
      final t = _engine.recordTakes();
      if (t.isEmpty) break;
      takes.addAll(t);
    }
    final p = ref.read(projectProvider.notifier);
    final ids = <int>[];
    for (final t in takes) {
      if (gen != _gen) break;
      final id = await p.placeTake(t);
      if (id > 0) ids.add(id);
    }
    final history = ref.read(historyProvider.notifier);
    if (gen == _gen && history.busy) await history.settled();
    if (gen != _gen) {
      for (final id in ids) {
        p.deleteClip(id);
      }
      return true;
    }
    final notes = played == null ? const <EditCommand>[] : _notes.commands(played);
    if (notes.isNotEmpty) {
      history.run(CompoundCommand('Gravar', [if (ids.isNotEmpty) RecordTakesCommand(ids), ...notes]));
    } else if (ids.isNotEmpty) {
      history.run(RecordTakesCommand(ids));
    }
    return s != 4 && ids.length == takes.length;
  }

  /// Inputs of a loaded project; missing devices stay listed as "(desconectado)".
  void loadFrom(ProjectDocument doc) {
    refreshDevices();
    final inputs = <int, InsertInput>{};
    for (final i in doc.mixer) {
      if (i.index < 1 || i.inputDevice.isEmpty) continue;
      _engine.setInsertInput(i.index, i.inputDevice, i.inputMode);
      inputs[i.index] = InsertInput(i.inputDevice, i.inputMode, i.inputName);
    }
    state = state.copyWith(inputs: inputs);
  }

  /// New/opened project: no inputs, nothing armed, monitoring on.
  void reset() {
    for (final i in state.inputs.keys) {
      _engine.setInsertInput(i, null, 0);
    }
    for (final i in state.armed) {
      _engine.armInsert(i, false);
    }
    for (final i in state.monitorOff) {
      _engine.setInsertMonitor(i, true);
    }
    state = state.copyWith(inputs: const {}, armed: const {}, monitorOff: const {});
  }
}

final recordingProvider = NotifierProvider<Recording, RecordingModel>(Recording.new);

/// The takes of one pass (already placed when run). Undo removes the clips;
/// the files stay on disk (FL keeps takes).
class RecordTakesCommand implements EditCommand, PendingCommand {
  RecordTakesCommand(this.clipIds);
  final List<int> clipIds;
  bool _placed = true;

  /// What is out of the project now, by the id in [clipIds].
  final _removed = <int, ClipModel>{};
  final _at = <int, double>{}; // exact start ticks

  @override
  Future<void>? pending;

  @override
  bool apply(ProjectState s) {
    if (_placed) return true;
    _placed = true;
    final todo = Map.of(_removed);
    pending = () async {
      for (final e in todo.entries) {
        final id = await s.restoreClip(e.value, e.value.info.trackId, at: _at[e.key]);
        if (id <= 0) continue;
        s.alias(e.value.info.id, id);
        _removed.remove(e.key);
      }
    }();
    return true;
  }

  @override
  void revert(ProjectState s) {
    for (final id in clipIds) {
      final m = s.deleteClip(s.resolve(id));
      if (m == null) continue;
      _removed[id] = m;
      _at[id] = s.startTick(m);
    }
    _placed = false;
  }

  @override
  String get label => 'Gravar';
}

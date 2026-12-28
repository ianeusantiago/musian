import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import '../theme/settings.dart';
import 'hint.dart';
import 'history.dart';
import 'note_recording.dart';
import 'project_state.dart';
import 'save_dialog.dart';

const kInputModeNames = ['canal 1', 'canal 2', 'estéreo'];
const kNoAccessHint = 'Sem acesso ao microfone — verifique a privacidade do Windows';
const kMissingInputHint = 'Dispositivo de entrada não encontrado';
const kDroppedHint = 'Gravação perdeu áudio — aumente o buffer';
const kRecordErrorHint = 'Erro ao gravar — disco cheio ou sem permissão';
const kOtherFolderHint =
    'A pasta de gravações não está disponível ou está cheia: gravando em Documentos\\Musian\\Gravações';
const kFileFailedHint =
    'A gravação falhou: o arquivo não pode mais ser escrito (disco cheio ou removido). Pare e grave de novo';
const _kLongHint = Duration(seconds: 10);
const kDiscardedHint = 'Gravação descartada';
const kRecordTimeoutHint = 'A gravação está demorando para terminar: ela entra no projeto assim que terminar';
const kStillWritingHint = 'A gravação anterior ainda está sendo guardada. Aperte Play de novo em instantes.';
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
  bool _collectedThisPlay = true;

  /// This Play planned a pass (Record on and the engine state reset below 3);
  /// only then may a pass that is already finished be collected (a stale
  /// 3/4 from an earlier, reported pass must not re-show its hints).
  bool _passThisPlay = false;

  /// Bumped by every Play that records: the engine's state is of that pass.
  int _pass = 0;

  /// The passes whose writer was not seen to end, and what the engine told of
  /// one when another began first ([EngineApi.recordTroubleBefore]).
  final _writing = <int>{};
  final _troubleOf = <int, int>{};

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
    return _passActive || (_passThisPlay && ref.read(projectProvider).isPlaying && (s == 1 || s == 2));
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
    _projectPath = null;
    _sendFolder();
    ref.listen(settingsProvider.select((s) => s.takesFolder), (_, _) => _sendFolder());
    ref.onDispose(() => _gen++);
    ref.listen(projectProvider.select((p) => p.isPlaying), (_, playing) {
      if (playing) {
        _collectedThisPlay = false;
        final told = _told;
        _told = 0;
        _passThisPlay = state.record && _engine.recordState() < 3;
        if (_passThisPlay) {
          if (_writing.contains(_pass)) _troubleOf[_pass] = _engine.recordTroubleBefore() & ~(told & 1);
          _pass++;
          _notes.begin();
        } else if (state.recording) {
          state = state.copyWith(recording: false); // that is the last take, still being written
        }
        return;
      }
      // Also a short pass the ticker never saw recording.
      if (!_passActive && _passThisPlay && !_collectedThisPlay && _engine.recordState() >= 1) {
        _passActive = true;
      }
      _collect();
    });
    return const RecordingModel();
  }

  /// Re-reads the capture endpoints.
  void refreshDevices() => state = state.copyWith(devices: _engine.inputDevices());

  String? _projectPath;

  /// Records into the folder the user chose, else into
  /// `<folder of [projectPath]>/Gravações`, or the engine
  /// default (Documents\Musian\Gravações) when the project is unsaved.
  void setProjectPath(String? projectPath) {
    _projectPath = projectPath;
    _sendFolder();
  }

  void _sendFolder() {
    final path = _projectPath;
    _folder = ref.read(settingsProvider).takesFolder ??
        (path == null ? '' : '${File(path).parent.path}${Platform.pathSeparator}$kRecordFolderName');
    _engine.setRecordFolder(_folder);
  }

  /// '' = the default one of the engine.
  String _folder = '';

  /// The next pass writes audio files.
  bool get _takesAudio => state.record && state.armed.isNotEmpty && ref.read(noteRecordingProvider).audio;

  /// Audio is going to be recorded: says now where the takes cannot go. The
  /// engine looks again as the pass begins.
  Future<void> checkFolder() async {
    if (!_takesAudio) return;
    final r = await _engine.checkRecordFolder();
    if (r <= 0 || !ref.mounted || !_takesAudio) return;
    const own = r'Documentos\Musian\Gravações';
    ref.read(hintProvider.notifier).show(
        switch ((r, _folder.isEmpty)) {
          (2, true) => 'Há pouco espaço em $own para gravar',
          (_, true) => 'Não é possível escrever em $own: a gravação não seria guardada',
          (2, _) => 'A pasta de gravações tem pouco espaço: as gravações vão para $own',
          _ => 'A pasta de gravações não está disponível: as gravações vão para $own',
        },
        duration: _kLongHint);
  }

  /// What was already said about this pass ([EngineApi.recordTrouble]).
  int _told = 0;

  void _tellTrouble() {
    final now = _engine.recordTrouble(), news = now & ~_told;
    if (news == 0) return;
    _told = now;
    ref.read(hintProvider.notifier).show(news & 2 != 0 ? kFileFailedHint : kOtherFolderHint, duration: _kLongHint);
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
    if (on) unawaited(checkFolder());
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
    if (!state.record) _notes.recordOff();
    _engine.setRecord(state.record, countIn: state.countIn);
    unawaited(checkFolder());
  }

  /// Lets the next pass count in, if that is on ([on] false: not that one).
  void allowCountIn(bool on) => _engine.setRecord(state.record, countIn: on && state.countIn);

  void toggleCountIn() {
    state = state.copyWith(countIn: !state.countIn);
    _engine.setRecord(state.record, countIn: state.countIn);
  }

  /// Polled while playing: notices a pass starting / ending on its own (lost
  /// input).
  void tick() {
    final project = ref.read(projectProvider);
    if (!project.isPlaying) return;
    final s = _engine.recordState();
    if (!_passActive) {
      if (!_passThisPlay) return; // the state is of an earlier pass
      if (s >= 3 && !_collectedThisPlay) {
        _passActive = true; // missed short pass (e.g. lost input)
        _collect();
        return;
      }
      if (s == 1 || s == 2) {
        _passActive = true;
        state = state.copyWith(recording: true);
      }
      return;
    }
    _tellTrouble();
    if (s == 0 || s >= 3) _collect();
  }

  void _collect() {
    final played = _notes.end();
    if (!_passActive && played == null) return;
    _passActive = false;
    _collectedThisPlay = true;
    final work = ref.read(saveGateProvider).track(_finish(played, _placing.toList()).catchError((_) => false).whenComplete(() {
      if (ref.mounted && played != null) _notes.release(played);
    }));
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
    _writing.clear();
    _troubleOf.clear();
    if (!live) return;
    state = state.copyWith(recording: false);
    ref.read(hintProvider.notifier).show(kDiscardedHint);
  }

  /// Polls every [step] until the pass is no longer counting in / recording,
  /// for at most [limit]; returns the last state. Another pass can only begin
  /// after its writer (Play is refused until then): then it is finished (3).
  Future<int> _waitDone(Duration step, [Duration? limit]) async {
    final gen = _gen, pass = _pass;
    var s = _engine.recordState();
    for (var i = 0; (limit == null || step * i < limit) && (s == 1 || s == 2); i++) {
      await Future<void>.delayed(step);
      if (gen != _gen) return s; // abandoned or disposed
      if (pass != _pass) return 3;
      s = _engine.recordState();
    }
    return s;
  }

  /// False when the takes, or part of them, did not make it: the user was told.
  /// Its step comes after those of the [earlier] passes.
  Future<bool> _finish(NoteTake? played, List<Future<bool>> earlier) async {
    final gen = _gen, pass = _pass;
    _writing.add(pass);
    // The writer drains and renames after Stop; wait for it (bounded).
    var s = await _waitDone(const Duration(milliseconds: 20), pollTimeout);
    if (gen != _gen) return true;
    if (pass == _pass) state = state.copyWith(recording: false);
    final hint = ref.read(hintProvider.notifier);
    if (s == 1 || s == 2) {
      // Place the takes once the writer ends, however late (same project).
      hint.show(kRecordTimeoutHint);
      s = await _waitDone(const Duration(milliseconds: 100));
      if (gen != _gen) return true;
    }
    _writing.remove(pass);
    if (pass == _pass) {
      _tellTrouble();
      if (s == 4) hint.show(kRecordErrorHint);
      if (_engine.recordDropped() > 0) hint.show(kDroppedHint);
    } else {
      final was = _troubleOf.remove(pass) ?? 0;
      if (was & 2 != 0) s = 4;
      if (was != 0) {
        hint.show(was & 2 != 0 ? kRecordErrorHint : was & 4 != 0 ? kDroppedHint : kOtherFolderHint, duration: _kLongHint);
      }
    }
    if (played != null) await _notes.settle(played);
    final failed = s == 4;
    if (pass != _pass && !(played?.began ?? true)) s = 0; // stopped in the count-in
    await Future.wait(earlier);
    if (gen != _gen) return true;
    if (s < 3) {
      // Stopped in the count-in, or nothing to record from.
      if (played != null) await _notes.commit(played, place: false);
      return !failed;
    }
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
    final placed = [if (ids.isNotEmpty) RecordTakesCommand(ids)];
    if (played != null) {
      await _notes.commit(played, first: placed);
    } else if (placed.isNotEmpty) {
      history.run(placed.single);
    }
    return !failed && ids.length == takes.length;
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

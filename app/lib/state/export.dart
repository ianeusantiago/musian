import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import 'autosave.dart';
import 'hint.dart';
import 'history.dart';
import 'recording.dart';
import 'mixer.dart';
import 'project_file.dart';
import 'project_state.dart';
import 'save_dialog.dart';

/// Engine values: 0 int16, 1 int24, 2 float32.
enum ExportFormat { pcm16, pcm24, float32 }

enum ExportRange { song, pattern }

enum ExportTail { leave, cut }

enum ExportPhase { idle, running, done, cancelled, error }

class ExportOptions {
  const ExportOptions({
    this.format = ExportFormat.pcm16,
    this.stereo = true,
    this.range,
    this.tail = ExportTail.leave,
    this.split = false,
  });

  final ExportFormat format;
  final bool stereo;

  /// Null until the user picks one: follows the Playlist content.
  final ExportRange? range;
  final ExportTail tail;
  final bool split;

  ExportOptions copyWith({ExportFormat? format, bool? stereo, ExportRange? range, ExportTail? tail, bool? split}) =>
      ExportOptions(
        format: format ?? this.format,
        stereo: stereo ?? this.stereo,
        range: range ?? this.range,
        tail: tail ?? this.tail,
        split: split ?? this.split,
      );
}

class ExportState {
  const ExportState(
      {this.options = const ExportOptions(), this.phase = ExportPhase.idle, this.progress = 0, this.picking = false});
  final ExportOptions options;

  /// The save dialog is open.
  final bool picking;
  final ExportPhase phase;
  final double progress;

  bool get running => phase == ExportPhase.running;

  /// Picking or running: options and Exportar are locked.
  bool get busy => running || picking;

  ExportState copyWith({ExportOptions? options, ExportPhase? phase, double? progress, bool? picking}) =>
      ExportState(
        options: options ?? this.options,
        phase: phase ?? this.phase,
        progress: progress ?? this.progress,
        picking: picking ?? this.picking,
      );
}

/// Save dialog for the exported `.wav`; returns the path or null.
typedef ExportSavePicker = Future<String?> Function(String suggestedName);

final exportSavePickerProvider = Provider<ExportSavePicker>((ref) =>
    (name) => ref.read(saveDialogProvider)(title: 'Exportar WAV', fileName: name, ext: 'wav'));

/// The Playlist has at least one clip.
final projectHasClipsProvider =
    Provider<bool>((ref) => ref.watch(projectProvider.select((s) => s.tracks.any((t) => t.clips.isNotEmpty))));

const kExportPoll = Duration(milliseconds: 50);

/// Export job driver: options (remembered for the session), start, progress
/// polling and cancel.
class ExportNotifier extends Notifier<ExportState> {
  Timer? _poll;

  @override
  ExportState build() {
    ref.onDispose(() => _poll?.cancel());
    return const ExportState();
  }

  EngineApi get _engine => ref.read(engineProvider);

  bool get _hasClips => ref.read(projectHasClipsProvider);

  /// Options with the range resolved (Música if the Playlist has clips).
  ExportOptions get effectiveOptions {
    final o = state.options;
    return o.range != null ? o : o.copyWith(range: _hasClips ? ExportRange.song : ExportRange.pattern);
  }

  void setOptions(ExportOptions o) {
    if (state.busy) return;
    state = state.copyWith(options: o);
  }

  /// Asks for the destination, then starts the engine job.
  Future<void> start() async {
    if (state.busy) return;
    if (ref.read(recordingProvider).recording) {
      _hint('Pare a gravação antes de exportar');
      return;
    }
    final name = ref.read(projectFileProvider).name;
    state = state.copyWith(picking: true);
    String? picked;
    try {
      picked = await ref.read(saveGateProvider).pick(() => ref.read(projectFileProvider.notifier).identity,
          () => ref.read(exportSavePickerProvider)('$name.wav'));
      final history = ref.read(historyProvider.notifier);
      if (picked != null && history.busy && !await history.settled()) picked = null;
    } catch (_) {
      _hint('Não foi possível exportar');
    } finally {
      state = state.copyWith(picking: false);
    }
    if (picked == null || state.running) return;
    // An existing file stays as it is: the engine replaces it atomically, and
    // only on success.
    final path = withExtension(picked, 'wav');
    if (path == null) {
      _hint(fileExistsHint(picked, 'wav'));
      return;
    }
    unawaited(ref.read(autosaveProvider.notifier).now());
    final o = effectiveOptions;
    final mixer = ref.read(mixerProvider);
    for (var i = 1; i < mixer.length; i++) {
      _engine.setExportInsertName(i, mixer[i].name);
    }
    final r = _engine.exportStart(path,
        format: o.format.index,
        channels: o.stereo ? 2 : 1,
        range: o.range == ExportRange.song ? 0 : 1,
        tail: o.tail == ExportTail.leave ? 0 : 1,
        split: o.split);
    if (r != 0) {
      state = state.copyWith(phase: ExportPhase.error, progress: 0);
      _hint(switch (r) {
        -2 => 'Uma exportação já está em andamento',
        -3 => 'Pasta de destino inválida',
        _ => 'Não foi possível exportar',
      });
      return;
    }
    state = state.copyWith(phase: ExportPhase.running, progress: 0);
    _poll?.cancel();
    _poll = Timer.periodic(kExportPoll, (_) => _tick());
  }

  void cancel() {
    if (!state.running) return;
    _engine.exportCancel();
    _finish(_engine.exportState());
  }

  void _tick() {
    final s = _engine.exportState();
    if (s == 1) {
      state = state.copyWith(progress: _engine.exportProgress().clamp(0, 1).toDouble());
    } else {
      _finish(s);
    }
  }

  void _finish(int engineState) {
    if (engineState == 1) return; // still running
    _poll?.cancel();
    _poll = null;
    switch (engineState) {
      case 2 when _engine.exportFiles().isEmpty:
        state = state.copyWith(phase: ExportPhase.error, progress: 0);
        _hint('Não foi possível exportar');
      case 2:
        state = state.copyWith(phase: ExportPhase.done, progress: 1);
        final files = _engine.exportFiles();
        _hint(files.length == 1
            ? 'Exportado: ${files.single.split(RegExp(r'[\\/]')).last}'
            : 'Exportado: ${files.length} arquivos');
      case 3:
        state = state.copyWith(phase: ExportPhase.cancelled, progress: 0);
        _hint('Exportação cancelada');
      default:
        state = state.copyWith(phase: ExportPhase.error, progress: 0);
        _hint('Não foi possível exportar');
    }
  }

  void _hint(String m) => ref.read(hintProvider.notifier).show(m);
}

final exportProvider = NotifierProvider<ExportNotifier, ExportState>(ExportNotifier.new);

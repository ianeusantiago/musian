import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../engine/engine_api.dart';
import '../theme/settings.dart';
import 'autosave.dart' show appDataRootProvider;
import 'hint.dart';
import 'project_state.dart';
import 'recording.dart';

/// How often the output is looked after.
const kOutputPoll = Duration(seconds: 1);

/// Why an output cannot be used, for the user.
String outputErrorText(OutputError e) => switch (e) {
      OutputError.badArgs => 'Essa combinação não é válida',
      OutputError.missing => 'O dispositivo não está conectado',
      OutputError.inUse => 'O dispositivo está em uso por outro programa',
      OutputError.notAllowed => 'O Windows não permite o uso exclusivo deste dispositivo',
      OutputError.mode => 'O dispositivo não tem este modo',
      OutputError.rate => 'O dispositivo não aceita a taxa de amostragem atual neste modo',
      OutputError.recording => 'Pare a gravação para trocar a saída',
      OutputError.failed => 'Não foi possível abrir o dispositivo',
    };

class AudioOutputModel {
  const AudioOutputModel({required this.status, this.devices = const [], this.caps = const {}, this.refused});
  final OutputStatus status;
  final List<OutputDevice> devices;

  /// What the chosen device offers; empty until [AudioOutput.refresh].
  final Map<OutputMode, OutputCaps> caps;

  /// Why the last choice was refused; null once one works.
  final OutputError? refused;
}

/// The output of the engine: its state, the choices, and looking after it.
class AudioOutput extends Notifier<AudioOutputModel> {
  Timer? _timer;
  int _turn = 0;
  EngineApi get _engine => ref.read(engineProvider);

  @override
  AudioOutputModel build() {
    ref.onDispose(() => _timer?.cancel());
    return AudioOutputModel(status: ref.read(engineProvider).outputStatus);
  }

  /// Begins the polling (the app; tests call [poll]).
  void start() {
    _timer ??= Timer.periodic(kOutputPoll, (_) => poll());
    _tell(state.status);
  }

  void poll() {
    final changed = _engine.pollOutput();
    final s = _engine.outputStatus;
    if (changed || s != state.status) _put(status: s);
    ref.read(projectProvider.notifier).audioIs(_engine.deviceHealthy);
    if (!changed) return;
    // Something was plugged in or out: the lists of the tab too, if it had any.
    if (state.devices.isNotEmpty) refresh();
    _tell(s, back: true);
  }

  void _tell(OutputStatus s, {bool back = false}) {
    final hint = ref.read(hintProvider.notifier);
    if (s.state == OutputState.substitute) {
      hint.show('Saída escolhida indisponível: usando ${s.deviceName}', duration: const Duration(seconds: 8));
    } else if (back && s.state == OutputState.running) {
      hint.show('Saída de áudio: ${s.deviceName}');
    }
  }

  void _put({OutputStatus? status, List<OutputDevice>? devices, Map<OutputMode, OutputCaps>? caps}) =>
      state = AudioOutputModel(
          status: status ?? state.status,
          devices: devices ?? state.devices,
          caps: caps ?? state.caps,
          refused: state.refused);

  /// Reads the devices and what the chosen one offers. Asks the driver: not
  /// from a build.
  void refresh() {
    final id = ref.read(settingsProvider).output.deviceId;
    _put(
      status: _engine.outputStatus,
      devices: _engine.outputDevices(),
      caps: {for (final m in OutputMode.values) m: _engine.outputCaps(id, m)},
    );
  }

  /// Uses [c] from now on; false, with [AudioOutputModel.refused], when it
  /// does not work, and everything stays as it was.
  Future<bool> choose(OutputChoice c) async {
    final turn = ++_turn;
    final before = ref.read(settingsProvider).output;
    // A closed device takes any choice: ask about it.
    OutputError? use() => _engine.outputStatus.state == OutputState.stopped
        ? _engine.outputCaps(c.deviceId, c.mode).error ?? _engine.setOutput(c)
        : _engine.setOutput(c);
    var error = use();
    // Just stopped: the take ends within some blocks.
    for (var i = 0; i < 40 && error == OutputError.recording && !ref.read(recordingProvider.notifier).live; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!ref.mounted || turn != _turn) return false; // another choice came
      error = use();
    }
    if (error == null) {
      final name = c.deviceId == null
          ? ''
          : (state.devices.isEmpty ? _engine.outputDevices() : state.devices)
                  .where((d) => d.id == c.deviceId)
                  .firstOrNull
                  ?.name ??
              ref.read(settingsProvider).outputName;
      ref.read(settingsProvider.notifier).setOutput(c, name: name);
    }
    state = AudioOutputModel(
        status: _engine.outputStatus,
        devices: state.devices,
        caps: error == null && c.deviceId != before.deviceId && state.caps.isNotEmpty
            ? {for (final m in OutputMode.values) m: _engine.outputCaps(c.deviceId, m)}
            : state.caps,
        refused: error);
    ref.read(projectProvider.notifier).audioIs(_engine.deviceHealthy);
    return error == null;
  }

  /// "Testar som": half a second on each side.
  Future<bool> testSound() async {
    try {
      final dir = await ref.read(appDataRootProvider)();
      final f = File(p.join(dir.path, 'teste-de-som.wav'));
      await dir.create(recursive: true);
      await f.writeAsBytes(testToneWav(), flush: true);
      if (!ref.mounted) return false;
      if (_engine.previewFile(f.path, 1) == 0) return true;
    } on FileSystemException {
      // Same message.
    }
    if (ref.mounted) ref.read(hintProvider.notifier).show('Não foi possível tocar o som de teste');
    return false;
  }
}

final audioOutputProvider = NotifierProvider<AudioOutput, AudioOutputModel>(AudioOutput.new);

/// 16-bit stereo WAV: a soft note on the left, then on the right.
Uint8List testToneWav() {
  const rate = 48000, half = rate ~/ 2;
  final data = ByteData(44 + half * 2 * 4);
  void tag(int at, String s) {
    for (final (i, c) in s.codeUnits.indexed) {
      data.setUint8(at + i, c);
    }
  }

  tag(0, 'RIFF');
  data.setUint32(4, data.lengthInBytes - 8, Endian.little);
  tag(8, 'WAVEfmt ');
  data
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 2, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 4, Endian.little)
    ..setUint16(32, 4, Endian.little)
    ..setUint16(34, 16, Endian.little);
  tag(36, 'data');
  data.setUint32(40, half * 2 * 4, Endian.little);
  for (var side = 0; side < 2; side++) {
    for (var i = 0; i < half; i++) {
      final edge = math.min(1.0, math.min(i, half - 1 - i) / (rate * .02)); // no clicks
      final v = .2 * edge * math.sin(2 * math.pi * (side == 0 ? 440 : 554.37) * i / rate);
      data.setInt16(44 + (side * half + i) * 4 + side * 2, (v * 32767).round(), Endian.little);
    }
  }
  return data.buffer.asUint8List();
}

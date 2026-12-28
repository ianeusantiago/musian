import 'dart:ffi';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../state/step_props.dart';
import 'engine_api.dart';
import 'musian_ffi.dart';

/// dart:ffi implementation of [EngineApi] over musian_engine.dll.
class EngineService implements EngineApi {
  MusianBindings? _b;
  EnginePtr _e = nullptr;

  final _loads = LoadGate();

  /// False when the audio device could not be opened (UI still works).
  @override
  bool deviceOk = false;

  MusianBindings get _bind => _b ?? (throw StateError('EngineService not initialised'));

  @override
  Future<void> init({int sampleRate = 48000, OutputChoice output = const OutputChoice()}) async {
    if (_b != null) return;
    final b = MusianBindings(MusianBindings.open());
    _e = b.create(sampleRate);
    if (_e == nullptr) throw StateError('musian_create failed');
    _b = b;
    setOutput(output);
    deviceOk = b.startDevice(_e) >= 0;
  }

  @override
  int addTrack() => _bind.addTrack(_e);

  /// Decoding is synchronous inside the engine and can take seconds, so it
  /// runs on a helper isolate. Native pointers cannot cross isolates, but
  /// addresses can: the helper reopens the (already loaded) library and
  /// rebuilds the engine pointer from its address. The engine guards its
  /// timeline internally; this is the only call made off the UI isolate.
  /// [_loads] keeps the engine alive until the helper isolate returns.
  @override
  Future<ClipInfo> loadClip(int trackId, String path, int startFrame) =>
      _loads.run(() async {
        final b = _bind;
        final e = _e;
        final addr = e.address;
        final id = await Isolate.run(() => _loadClipOn(addr, trackId, path, startFrame));
        if (id < 0) throw MusianLoadException(id, path);
        return ClipInfo(
          id: id,
          trackId: trackId,
          startFrame: startFrame,
          lengthFrames: b.clipLength(e, id),
        );
      });

  @override
  void moveClip(int clipId, int trackId, int startFrame) =>
      _bind.moveClip(_e, clipId, trackId, startFrame);

  @override
  bool removeClip(int clipId) => _bind.removeClip(_e, clipId) == 0;

  @override
  Float32List peaks(int clipId, int bins) {
    final out = Float32List(bins * 2);
    if (bins <= 0) return out;
    final buf = calloc<Float>(bins * 2);
    try {
      final n = _bind.clipPeaks(_e, clipId, buf, bins);
      if (n > 0) out.setRange(0, n * 2, buf.asTypedList(n * 2));
    } finally {
      calloc.free(buf);
    }
    return out;
  }

  @override
  bool play() => _bind.play(_e) != -2;

  @override
  void stop() => _bind.stop(_e);
  @override
  void pause() => _bind.pause(_e);

  @override
  bool setBpm(double bpm) => _bind.setBpm(_e, bpm) == 0;

  @override
  bool setLoop(int start, int end, bool enabled) =>
      _bind.setLoop(_e, start, end, enabled ? 1 : 0) == 0;

  @override
  bool setTempoMap(List<TempoPoint> points) {
    final n = points.length;
    final p = calloc<MusianTempoPoint>(n == 0 ? 1 : n);
    try {
      for (var i = 0; i < n; i++) {
        (p + i).ref
          ..tick = points[i].tick
          ..bpm = points[i].bpm
          ..curve = points[i].curve;
      }
      return _bind.setTempoMap(_e, p, n) == 0;
    } finally {
      calloc.free(p);
    }
  }

  @override
  bool setTimeSignatures(List<TimeSig> sigs) {
    final n = sigs.length;
    final p = calloc<MusianTimeSig>(n == 0 ? 1 : n);
    try {
      for (var i = 0; i < n; i++) {
        (p + i).ref
          ..tick = sigs[i].tick
          ..num = sigs[i].num
          ..den = sigs[i].den;
      }
      return _bind.setTimeSignatures(_e, p, n) == 0;
    } finally {
      calloc.free(p);
    }
  }

  @override
  bool setLoopRegion(int startTick, int endTick) => _bind.setLoopRegion(_e, startTick, endTick) == 0;

  @override
  bool placeClipTicks(int clipId, int trackId, double startTick, double lengthTicks) =>
      _bind.placeClipTicks(_e, clipId, trackId, startTick, lengthTicks) == 0;

  @override
  int tickToFrame(double tick) => _bind.tickToFrame(_e, tick);

  @override
  double frameToTick(int frame) => _bind.frameToTick(_e, frame);

  @override
  bool seek(int frame) => _bind.seek(_e, frame) == 0;

  @override
  void setMetronome(bool enabled) => _bind.setMetronome(_e, enabled ? 1 : 0);

  @override
  void setMasterVolume(double v) => _bind.setMasterVolume(_e, v);

  @override
  bool setClipRegion(int clipId, int offset, int length) =>
      _bind.setClipRegion(_e, clipId, offset, length) == 0;

  @override
  bool setClipGain(int clipId, double gain) => _bind.setClipGain(_e, clipId, gain) == 0;

  @override
  bool setClipMute(int clipId, bool muted) =>
      _bind.setClipMute(_e, clipId, muted ? 1 : 0) == 0;

  @override
  int duplicateClip(int clipId, int trackId, int startFrame) =>
      _bind.duplicateClip(_e, clipId, trackId, startFrame);

  @override
  int get position => _bind.position(_e);

  @override
  bool setInsertVolume(int insert, double v) => _bind.setInsertVolume(_e, insert, v) == 0;
  @override
  bool setInsertPan(int insert, double p) => _bind.setInsertPan(_e, insert, p) == 0;
  @override
  bool setInsertMute(int insert, bool m) => _bind.setInsertMute(_e, insert, m ? 1 : 0) == 0;
  @override
  bool setInsertSolo(int insert, bool s) => _bind.setInsertSolo(_e, insert, s ? 1 : 0) == 0;
  @override
  bool setInsertStereoSep(int insert, double sep) =>
      _bind.setInsertStereoSep(_e, insert, sep) == 0;
  @override
  bool setInsertPhaseInvert(int insert, bool on) =>
      _bind.setInsertPhaseInvert(_e, insert, on ? 1 : 0) == 0;
  @override
  bool setInsertSwap(int insert, bool on) => _bind.setInsertSwap(_e, insert, on ? 1 : 0) == 0;
  @override
  bool setInsertEq(int insert, int band, double freqHz, double gainDb) =>
      _bind.setInsertEq(_e, insert, band, freqHz, gainDb) == 0;
  @override
  bool setInsertEqQ(int insert, int band, double q) => _bind.setInsertEqQ(_e, insert, band, q) == 0;
  @override
  bool setInsertDelay(int insert, double ms) => _bind.setInsertDelay(_e, insert, ms) == 0;
  @override
  bool setSendPre(int src, int dst, bool pre) => _bind.setSendPre(_e, src, dst, pre ? 1 : 0) == 0;
  @override
  bool routeChannel(int channelId, int insert) => _bind.routeChannel(_e, channelId, insert) == 0;
  @override
  bool routeTrack(int trackId, int insert) => _bind.routeTrack(_e, trackId, insert) == 0;

  @override
  bool setSend(int src, int dst, double level, bool sidechain) =>
      _bind.mixerSend(_e, src, dst, level, sidechain ? 1 : 0) == 0;

  @override
  bool setToMaster(int insert, bool on) => _bind.mixerToMaster(_e, insert, on ? 1 : 0) == 0;

  @override
  int addSynthChannel() => _bind.addSynthChannel(_e);
  @override
  bool setSynthParam(int channelId, int param, double value01) =>
      _bind.synthParam(_e, channelId, param, value01) == 0;

  @override
  int addInstrumentChannel(int type) => _bind.addInstrument(_e, type);
  @override
  bool setInstrumentParam(int channelId, int param, double value01) =>
      _bind.instrumentParam(_e, channelId, param, value01) == 0;
  @override
  double instrumentParam(int channelId, int param) => _bind.instrumentGet(_e, channelId, param);
  @override
  int instrumentParamCount(int type) => _bind.instrumentParamCount(type);
  @override
  double instrumentParamDefault(int type, int param) => _bind.instrumentParamDefault(type, param);

  @override
  Future<void> setPadLayer(int channelId, int pad, int layer, String path, double lo, double hi) =>
      _loads.run(() async {
        if (_b == null) throw StateError('EngineService not initialised');
        final addr = _e.address;
        final r = await Isolate.run(() => _padLayerOn(addr, channelId, pad, layer, path, lo, hi));
        if (r != 0) throw MusianLoadException(r, path);
      });

  @override
  bool setPadLayerRange(int channelId, int pad, int layer, double lo, double hi) =>
      _bind.padSetLayer(_e, channelId, pad, layer, nullptr, lo, hi) == 0;
  @override
  bool clearPadLayer(int channelId, int pad, int layer) => _bind.padClearLayer(_e, channelId, pad, layer) == 0;
  @override
  bool setPadInsert(int channelId, int pad, int insert) => _bind.padSetInsert(_e, channelId, pad, insert) == 0;
  @override
  bool previewPad(int channelId, int pad, double velocity) =>
      _bind.previewPad(_e, channelId, pad, velocity) == 0;

  @override
  bool setSamplerParam(int channelId, int param, double value) =>
      _bind.samplerParam(_e, channelId, param, value) == 0;
  @override
  double samplerParam(int channelId, int param) => _bind.samplerGet(_e, channelId, param);

  @override
  bool setInsParam(int channelId, int target, int param, double value) =>
      _bind.insParam(_e, channelId, target, param, value) == 0;

  @override
  double insParam(int channelId, int target, int param) => _bind.insGet(_e, channelId, target, param);

  @override
  bool setMiscParam(int channelId, int param, double value) =>
      _bind.miscParam(_e, channelId, param, value) == 0;

  @override
  double miscParam(int channelId, int param) => _bind.miscGet(_e, channelId, param);

  @override
  int noteFxDropped(int channelId) => _bind.noteFxDropped(_e, channelId);

  @override
  bool setFx(int insert, int slot, int type) => _bind.fxSet(_e, insert, slot, type) == 0;
  @override
  bool setFxParam(int insert, int slot, int param, double value01) =>
      _bind.fxParam(_e, insert, slot, param, value01) == 0;
  @override
  bool setFxMix(int insert, int slot, double mix) => _bind.fxMix(_e, insert, slot, mix) == 0;
  @override
  bool setFxEnabled(int insert, int slot, bool on) =>
      _bind.fxEnable(_e, insert, slot, on ? 1 : 0) == 0;
  @override
  bool setFxSlotsEnabled(int insert, bool on) => _bind.fxSlotsEnable(_e, insert, on ? 1 : 0) == 0;
  @override
  bool moveFx(int insert, int from, int to) => _bind.fxMove(_e, insert, from, to) == 0;

  @override
  int exportStart(String path,
      {required int format, required int channels, required int range, required int tail, required bool split}) {
    final c = path.toNativeUtf8();
    try {
      return _bind.exportStart(_e, c.cast<Char>(), format, channels, range, tail, split ? 1 : 0);
    } finally {
      malloc.free(c);
    }
  }

  @override
  double exportProgress() => _bind.exportProgress(_e);
  @override
  int exportState() => _bind.exportState(_e);
  @override
  bool exportCancel() => _bind.exportCancel(_e) == 0;

  @override
  List<String> exportFiles() {
    final n = _bind.exportFiles(_e, nullptr, 0);
    if (n <= 0) return const [];
    final buf = malloc<Uint8>(n + 1);
    try {
      _bind.exportFiles(_e, buf.cast<Char>(), n + 1);
      return buf.cast<Utf8>().toDartString(length: n).split('\n').where((l) => l.isNotEmpty).toList();
    } finally {
      malloc.free(buf);
    }
  }

  @override
  bool setExportInsertName(int insert, String name) {
    final c = name.toNativeUtf8();
    try {
      return _bind.exportSetInsertName(_e, insert, c.cast<Char>()) == 0;
    } finally {
      malloc.free(c);
    }
  }

  @override
  bool setPanLaw(int law) => _bind.setPanLaw(_e, law) == 0;

  @override
  List<OutputDevice> outputDevices() {
    final n = _bind.outputDeviceCount(_e);
    if (n <= 0) return const [];
    return using((a) {
      const len = 1024;
      final id = a<Uint8>(len), name = a<Uint8>(len);
      final def = a<Int32>(), rate = a<Int32>();
      return [
        for (var i = 0; i < n; i++)
          if (_bind.outputDeviceInfo(_e, i, id.cast<Char>(), len, name.cast<Char>(), len, def, rate) == 0)
            (
              id: id.cast<Utf8>().toDartString(),
              name: name.cast<Utf8>().toDartString(),
              isDefault: def.value != 0,
              mixRate: rate.value,
            ),
      ];
    });
  }

  @override
  OutputCaps outputCaps(String? deviceId, OutputMode mode) => using((a) {
        final c = a<MusianOutputCaps>();
        final id = deviceId == null ? nullptr : deviceId.toNativeUtf8(allocator: a).cast<Char>();
        final r = _bind.outputCaps(_e, id, mode.index, c);
        return (
          error: OutputError.of(r),
          min: c.ref.minFrames,
          max: c.ref.maxFrames,
          step: c.ref.stepFrames,
          defaultFrames: c.ref.defaultFrames,
          rates: [
            for (var i = 0; i < kSampleRates.length; i++)
              if (c.ref.rates & (1 << i) != 0) kSampleRates[i],
          ],
        );
      });

  @override
  OutputError? setOutput(OutputChoice choice) => using((a) {
        final id = choice.deviceId;
        final r = _bind.setOutput(_e, id == null ? nullptr : id.toNativeUtf8(allocator: a).cast<Char>(),
            choice.mode.index, choice.bufferFrames);
        deviceOk = _bind.deviceHealthy(_e) == 1;
        return OutputError.of(r);
      });

  @override
  bool pollOutput() {
    final b = _b;
    if (b == null || b.outputPoll(_e) != 1) return false;
    deviceOk = b.deviceHealthy(_e) == 1;
    return true;
  }

  @override
  OutputStatus get outputStatus => using((a) {
        const len = 1024;
        final i = a<MusianOutputInfo>();
        final id = a<Uint8>(len), name = a<Uint8>(len);
        _bind.outputInfo(_e, i, id.cast<Char>(), len, name.cast<Char>(), len);
        return (
          state: OutputState.values[i.ref.state],
          error: OutputError.of(i.ref.reason),
          mode: OutputMode.values[i.ref.mode],
          bufferFrames: i.ref.bufferFrames,
          latencyFrames: i.ref.latencyFrames,
          sampleRate: i.ref.sampleRate,
          deviceId: id.cast<Utf8>().toDartString(),
          deviceName: name.cast<Utf8>().toDartString(),
        );
      });

  @override
  List<InputDevice> inputDevices() {
    final n = _bind.inputDeviceCount(_e);
    if (n <= 0) return const [];
    const len = 1024;
    final id = malloc<Uint8>(len), name = malloc<Uint8>(len);
    final ch = malloc<Int32>(), def = malloc<Int32>();
    try {
      return [
        for (var i = 0; i < n; i++)
          if (_bind.inputDeviceInfo(_e, i, id.cast<Char>(), len, name.cast<Char>(), len, ch, def) == 0)
            (
              id: id.cast<Utf8>().toDartString(),
              name: name.cast<Utf8>().toDartString(),
              channels: ch.value,
              isDefault: def.value != 0,
            ),
      ];
    } finally {
      malloc.free(id);
      malloc.free(name);
      malloc.free(ch);
      malloc.free(def);
    }
  }

  @override
  int setInsertInput(int insert, String? deviceId, int mode) {
    if (deviceId == null) return _bind.insertSetInput(_e, insert, nullptr, mode);
    final c = deviceId.toNativeUtf8();
    try {
      return _bind.insertSetInput(_e, insert, c.cast<Char>(), mode);
    } finally {
      malloc.free(c);
    }
  }

  @override
  bool armInsert(int insert, bool armed) => _bind.insertArm(_e, insert, armed ? 1 : 0) == 0;
  @override
  bool setInsertMonitor(int insert, bool on) => _bind.insertMonitor(_e, insert, on ? 1 : 0) == 0;
  @override
  void setRecord(bool on, {required bool countIn}) =>
      _bind.recordSet(_e, on ? 1 : 0, countIn ? 1 : 0);
  @override
  int recordState() => _bind.recordState(_e);

  @override
  List<RecordTake> recordTakes() {
    // The engine clears the queue only when the buffer holds it all; if the
    // queue grew since the size query, retry with the bigger size.
    var size = _bind.recordTakes(_e, nullptr, 0) + 1;
    while (size > 1) {
      final buf = malloc<Uint8>(size);
      try {
        final n = _bind.recordTakes(_e, buf.cast<Char>(), size);
        if (n <= 0) return const [];
        if (n < size) return parseRecordTakes(buf.cast<Utf8>().toDartString(length: n));
        size = n + 1;
      } finally {
        malloc.free(buf);
      }
    }
    return const [];
  }

  @override
  void discardRecording() => _bind.recordDiscard(_e);
  @override
  int recordDropped() => _bind.recordDropped(_e);
  @override
  bool setLatencyCompMs(int ms) => _bind.setLatencyCompMs(_e, ms) == 0;

  @override
  Future<int> checkRecordFolder() => _loads.run(() async {
        final addr = _e.address;
        return Isolate.run(() => _pathCallOn(addr, 3, 0, ''));
      });
  @override
  int recordTrouble() => _bind.recordTrouble(_e);
  @override
  int recordTroubleBefore() => _bind.recordTroubleBefore(_e);

  @override
  void setRecordFolder(String folder) {
    final c = folder.toNativeUtf8();
    try {
      _bind.recordSetFolder(_e, c.cast<Char>());
    } finally {
      malloc.free(c);
    }
  }

  @override
  Future<void> setChannelSample(int channelId, String path) => _loads.run(() async {
        if (_b == null) throw StateError('EngineService not initialised');
        final addr = _e.address;
        final r = await Isolate.run(() => _pathCallOn(addr, 0, channelId, path));
        if (r != 0) throw MusianLoadException(r, path);
      });

  @override
  Future<int> editOpen(String path) => _loads.run(() async {
        if (_b == null) throw StateError('EngineService not initialised');
        final addr = _e.address;
        return Isolate.run(() => _pathCallOn(addr, 1, 0, path));
      });

  @override
  Future<int> editSave(int h, String path) => _loads.run(() async {
        if (_b == null) throw StateError('EngineService not initialised');
        final addr = _e.address;
        return Isolate.run(() => _pathCallOn(addr, 2, h, path));
      });

  @override
  bool editClose(int h) {
    _editChannels.remove(h);
    return _b != null && _bind.editClose(_e, h) == 0;
  }

  /// Channel count per open edit handle (fixed for its life).
  final _editChannels = <int, int>{};
  @override
  int editLength(int h) => _b == null ? -1 : _bind.editLength(_e, h);

  @override
  ({int rate, int channels})? editInfo(int h) {
    final r = calloc<Int32>(2);
    try {
      if (_bind.editInfo(_e, h, r, r + 1) != 0) return null;
      return (rate: r[0], channels: r[1]);
    } finally {
      calloc.free(r);
    }
  }

  @override
  Float32List editPeaks(int h, int from, int to, int bins) {
    var ch = _editChannels[h] ?? 0;
    if (ch <= 0) {
      ch = editInfo(h)?.channels ?? 0;
      if (ch > 0) _editChannels[h] = ch; // never cache a failed query
    }
    if (ch <= 0 || bins <= 0) return Float32List(0);
    final n = bins * ch * 2;
    final buf = calloc<Float>(n);
    try {
      if (_bind.editPeaks(_e, h, from, to, buf, bins) != bins) return Float32List(0);
      return Float32List.fromList(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  @override
  int editApply(int h, int op, int from, int to, double param) =>
      _bind.editApply(_e, h, op, from, to, param);
  @override
  int editUndo(int h) => _bind.editUndo(_e, h);
  @override
  int editRedo(int h) => _bind.editRedo(_e, h);
  @override
  bool editCanUndo(int h) => _bind.editCanUndo(_e, h) == 1;
  @override
  bool editCanRedo(int h) => _bind.editCanRedo(_e, h) == 1;
  @override
  int editPreview(int h, int from, int to, bool loop) =>
      _bind.editPreview(_e, h, from, to, loop ? 1 : 0);
  @override
  void editPreviewStop() {
    if (_b != null) _bind.editPreviewStop(_e);
  }

  @override
  int editPreviewPos() => _b == null ? -1 : _bind.editPreviewPos(_e);

  @override
  int previewFile(String path, double gain) {
    if (_b == null) return -1;
    final c = path.toNativeUtf8();
    try {
      return _bind.previewFile(_e, c.cast<Char>(), gain);
    } finally {
      malloc.free(c);
    }
  }

  @override
  void previewFileStop() {
    if (_b != null) _bind.previewFileStop(_e);
  }

  @override
  void previewFileGain(double gain) {
    if (_b != null) _bind.previewFileGain(_e, gain);
  }

  @override
  double previewFilePos() => _b == null ? -1 : _bind.previewFilePos(_e);

  @override
  FileOverviewJob fileOverview(String path, int bins) {
    final flag = calloc<Int32>();
    final addr = flag.address;
    var live = true;
    final result = Isolate.run(() => _overviewOn(path, bins, addr)).whenComplete(() {
      live = false;
      calloc.free(flag);
    });
    return FileOverviewJob(result, () {
      if (live) flag.value = 1;
    });
  }

  @override
  Float32List mixerPeaks() {
    final out = Float32List(kInsertCount * 2);
    final n = _bind.insertCount() * 2; // what the engine writes
    final buf = calloc<Float>(n);
    try {
      if (_bind.mixerPeaks(_e, buf) == 0) out.setAll(0, buf.asTypedList(math.min(n, out.length)));
    } finally {
      calloc.free(buf);
    }
    return out;
  }

  @override
  int scopeWatch(int insert, int slot, bool on) => _b == null ? -1 : _bind.scopeWatch(_e, insert, slot, on ? 1 : 0);

  @override
  ScopeBlock? scopeRead(int insert, int slot, int pos, int frames) {
    if (_b == null || frames < 0) return null;
    return using((a) {
      final p = a<Int64>()..value = pos;
      final buf = a<Float>(math.max(1, frames * 2));
      final n = _bind.scopeRead(_e, insert, slot, p, buf, frames);
      return n < 0 ? null : (pos: p.value, frames: Float32List.fromList(buf.asTypedList(n * 2)));
    }, malloc);
  }

  @override
  ScopeSpectrum? scopeSpectrum(int insert, int slot, {required int bins, required int fftSize}) {
    if (_b == null || bins < 2) return null;
    return using((a) {
      final buf = a<Float>(bins);
      final n = _bind.scopeSpectrum(_e, insert, slot, buf, bins, fftSize);
      return n < 0 ? null : (live: n > 0, db: Float32List.fromList(buf.asTypedList(bins)));
    }, malloc);
  }

  @override
  Loudness? loudness(int insert, int slot) => _b == null ? null : using((a) {
        final p = a<MusianLoudness>();
        final r = _bind.loudness(_e, insert, slot, p);
        if (r < 0) return null;
        final v = p.ref;
        return (
          live: r > 0,
          momentary: v.momentary,
          shortTerm: v.shortTerm,
          integrated: v.integrated,
          truePeak: v.truePeak,
          peakL: v.peakL,
          peakR: v.peakR,
          rmsL: v.rmsL,
          rmsR: v.rmsR,
        );
      });

  @override
  bool loudnessReset(int insert, int slot) => _b != null && _bind.loudnessReset(_e, insert, slot) == 0;

  @override
  CpuLoad cpuLoad() => _b == null ? (average: 0, peak: 0, lateBlocks: 0) : using((a) {
        final p = a<MusianCpuLoad>(); // zeroed
        _bind.cpuLoad(_e, p);
        return (average: p.ref.average, peak: p.ref.peak, lateBlocks: p.ref.lateBlocks);
      });

  @override
  void setCpuDetail(bool on) => _b?.cpuDetail(_e, on ? 1 : 0);

  @override
  List<LoadItem> cpuItems() => _b == null ? const [] : using((a) {
        const cap = 2048; // over every insert, slot and channel measured
        final p = a<MusianLoadItem>(cap);
        final n = _bind.cpuItems(_e, p, cap);
        return [
          for (var i = 0; i < n; i++)
            if (p[i] case final it)
              (kind: LoadKind.values[it.kind], id: it.id, slot: it.slot, load: it.load),
        ];
      });

  @override
  (double, double) masterPeak() {
    final p = calloc<Float>(2);
    try {
      _bind.masterPeak(_e, p, p + 1);
      return (p[0], p[1]);
    } finally {
      calloc.free(p);
    }
  }

  @override
  void setTrackVolume(int trackId, double v) => _bind.setTrackVolume(_e, trackId, v);

  @override
  void setTrackMute(int trackId, bool m) => _bind.setTrackMute(_e, trackId, m ? 1 : 0);

  @override
  void setTrackSolo(int trackId, bool s) => _bind.setTrackSolo(_e, trackId, s ? 1 : 0);

  @override
  Future<int> addChannel(String path) => _loads.run(() async {
        if (_b == null) throw StateError('EngineService not initialised');
        final addr = _e.address;
        final id = await Isolate.run(() => _addChannelOn(addr, path));
        if (id < 0) throw MusianLoadException(id, path);
        return id;
      });

  @override
  bool removeChannel(int channelId) => _bind.removeChannel(_e, channelId) == 0;

  @override
  void setChannelVolume(int channelId, double v) => _bind.setChannelVolume(_e, channelId, v);

  @override
  void setChannelPan(int channelId, double p) => _bind.setChannelPan(_e, channelId, p);

  @override
  void setChannelMute(int channelId, bool m) => _bind.setChannelMute(_e, channelId, m ? 1 : 0);

  @override
  void setChannelSolo(int channelId, bool s) => _bind.setChannelSolo(_e, channelId, s ? 1 : 0);

  @override
  bool setStep(int channelId, int step, bool on) =>
      _bind.setStep(_e, channelId, step, on ? 1 : 0) == 0;

  @override
  bool setPatternLength(int steps) => _bind.setPatternLength(_e, steps) == 0;

  @override
  void setSwing(double swing) => _bind.setSwing(_e, swing);

  @override
  void setSongMode(bool song) => _bind.setSongMode(_e, song ? 1 : 0);

  @override
  void previewChannel(int channelId) => _bind.previewChannel(_e, channelId);

  @override
  bool setChannelNotes(int channelId, List<EngineNote> notes) =>
      _withNotes(notes, (p, n) => _bind.setChannelNotesEx(_e, channelId, p, n));

  @override
  bool setChannelNotesIn(int patternId, int channelId, List<EngineNote> notes) =>
      _withNotes(notes, (p, n) => _bind.setChannelNotesExIn(_e, patternId, channelId, p, n));

  bool _withNotes(List<EngineNote> notes, int Function(Pointer<MusianNoteEx>, int) send) {
    final n = notes.length;
    final p = calloc<MusianNoteEx>(n == 0 ? 1 : n);
    try {
      final size = sizeOf<MusianNoteEx>();
      for (var i = 0; i < n; i++) {
        final x = notes[i];
        final r = (p + i).ref
          ..size = size
          ..version = kMusianNoteExVersion
          ..startTicks = x.start
          ..lengthTicks = x.length
          ..velocity = x.velocity
          ..pan = x.pan
          ..release = x.release
          ..modX = x.modX
          ..modY = x.modY
          ..finePitch = x.fine
          ..pitch = x.pitch
          ..muted = x.muted ? 1 : 0
          ..slide = x.slide ? 1 : 0
          ..porta = x.porta ? 1 : 0
          ..color = x.color;
        r.reserved[0] = r.reserved[1] = r.reserved[2] = 0;
      }
      return send(p, n) == 0;
    } finally {
      calloc.free(p);
    }
  }

  @override
  bool setStepEx(int channelId, int step, bool on, StepProps props) =>
      _withStep(on, props, (p) => _bind.setStepEx(_e, channelId, step, p));

  @override
  bool setStepExIn(int patternId, int channelId, int step, bool on, StepProps props) =>
      _withStep(on, props, (p) => _bind.setStepExIn(_e, patternId, channelId, step, p));

  bool _withStep(bool on, StepProps s, int Function(Pointer<MusianStepEx>) send) {
    final p = calloc<MusianStepEx>();
    try {
      p.ref
        ..size = sizeOf<MusianStepEx>()
        ..version = kMusianStepExVersion
        ..velocity = s.velocity
        ..release = s.release
        ..finePitch = s.fine
        ..modX = s.modX
        ..modY = s.modY
        ..pan = s.pan
        ..shift = s.shift
        ..pitch = s.pitch
        ..rep = s.rep
        ..on = on ? 1 : 0
        ..reserved = 0;
      return send(p) == 0;
    } finally {
      calloc.free(p);
    }
  }

  @override
  int addLayerChannel() => _bind.addLayerChannel(_e);

  @override
  bool setLayerChildren(int layerId, List<int> children) {
    final p = calloc<Int32>(children.isEmpty ? 1 : children.length);
    try {
      for (var i = 0; i < children.length; i++) {
        p[i] = children[i];
      }
      return _bind.setLayerChildren(_e, layerId, p, children.length) == 0;
    } finally {
      calloc.free(p);
    }
  }

  @override
  int patternCreate() => _bind.patternCreate(_e);

  @override
  bool patternDelete(int patternId) => _bind.patternDelete(_e, patternId) == 0;

  @override
  bool patternSelect(int patternId) => _bind.patternSelect(_e, patternId) == 0;

  @override
  bool patternSetLength(int patternId, int steps) =>
      _bind.patternSetLength(_e, patternId, steps) == 0;

  @override
  bool setStepIn(int patternId, int channelId, int step, bool on) =>
      _bind.setStepIn(_e, patternId, channelId, step, on ? 1 : 0) == 0;

  @override
  int addPatternClip(int trackId, int patternId, int startFrame, int lengthFrames, int offsetFrames) =>
      _bind.addPatternClip(_e, trackId, patternId, startFrame, lengthFrames, offsetFrames);

  @override
  int automationCreate(int kind, int a, int b, int c) => _bind.automationCreate(_e, kind, a, b, c);

  @override
  bool automationSetPoints(int id, List<EngineAutoPoint> points) {
    final n = points.length;
    final t = calloc<Float>(n == 0 ? 1 : n), v = calloc<Float>(n == 0 ? 1 : n);
    final k = calloc<Float>(n == 0 ? 1 : n), y = calloc<Int32>(n == 0 ? 1 : n);
    try {
      for (var i = 0; i < n; i++) {
        t[i] = points[i].ticks;
        v[i] = points[i].value;
        k[i] = points[i].tension;
        y[i] = points[i].type;
      }
      return _bind.automationSetPoints(_e, id, t, v, k, y, n) == 0;
    } finally {
      calloc
        ..free(t)
        ..free(v)
        ..free(k)
        ..free(y);
    }
  }

  @override
  bool automationDelete(int id) => _bind.automationDelete(_e, id) == 0;

  @override
  int addAutomationClip(int trackId, int automationId, int startFrame, int lengthFrames, int offsetFrames) =>
      _bind.addAutomationClip(_e, trackId, automationId, startFrame, lengthFrames, offsetFrames);

  @override
  double automationValue(int kind, int a, int b, int c) => _bind.automationValue(_e, kind, a, b, c);

  @override
  void previewNote(int channelId, int pitch, double velocity) =>
      _bind.previewNote(_e, channelId, pitch, velocity);

  @override
  bool liveNoteOn(int channelId, int pitch, double velocity) =>
      _bind.liveNoteOn(_e, channelId, pitch, velocity) == 0;
  @override
  void liveNoteOff(int channelId, int pitch) => _bind.liveNoteOff(_e, channelId, pitch);
  @override
  void livePanic() => _bind.livePanic(_e);

  @override
  int midiRescan() => _b == null ? 0 : _bind.midiInRescan(_e);

  @override
  List<MidiInput> midiInputs() {
    final n = _bind.midiInListed(_e);
    if (n <= 0) return const [];
    const len = 1024;
    final id = malloc<Uint8>(len), name = malloc<Uint8>(len);
    final handle = malloc<Int32>();
    try {
      return [
        for (var i = 0; i < n; i++)
          if (_bind.midiInInfo(_e, i, id.cast<Char>(), len, name.cast<Char>(), len, handle) == 0)
            (id: id.cast<Utf8>().toDartString(), name: name.cast<Utf8>().toDartString(), handle: handle.value),
      ];
    } finally {
      malloc.free(id);
      malloc.free(name);
      malloc.free(handle);
    }
  }

  @override
  int midiOpen(String id) {
    final c = id.toNativeUtf8();
    try {
      return _bind.midiInOpen(_e, c.cast<Char>());
    } finally {
      malloc.free(c);
    }
  }

  @override
  bool midiClose(int handle) => _bind.midiInClose(_e, handle) == 0;
  @override
  bool midiIsOpen(int handle) => _bind.midiInState(_e, handle) == 1;
  @override
  bool midiConfig(int handle, {required int curve, required double bendSemitones}) =>
      _bind.midiInConfig(_e, handle, curve, bendSemitones) == 0;
  @override
  bool setMidiTarget(int channelId) => _bind.midiSetTarget(_e, channelId) == 0;

  static const _midiChunk = 256;
  Pointer<MusianMidiEvent> _midiBuf = nullptr;

  @override
  List<MidiEvent> midiPoll() {
    if (_b == null) return const [];
    if (_midiBuf == nullptr) _midiBuf = calloc<MusianMidiEvent>(_midiChunk);
    List<MidiEvent>? out;
    for (var n = _midiChunk; n == _midiChunk;) {
      n = _bind.midiPoll(_e, _midiBuf, _midiChunk);
      for (var i = 0; i < n; i++) {
        final e = (_midiBuf + i).ref;
        (out ??= []).add(MidiEvent(
          type: MidiEventType.values[e.type - 1],
          frame: e.frame,
          tick: e.tick,
          clock: e.clock,
          device: e.device,
          midiChannel: e.midiChannel,
          data: e.data,
          value: e.value,
          channel: e.channel,
          state: MidiEventState.values[e.state],
          pass: e.pass,
          pattern: e.pattern,
          forced: e.forced != 0,
          note: e.note,
        ));
      }
    }
    return out ?? const [];
  }

  @override
  int midiDropped() => _bind.midiDropped(_e);
  @override
  void setRecordNotes(bool on) => _bind.recordSetNotes(_e, on ? 1 : 0);
  @override
  void setRecordAudio(bool on) => _bind.recordSetAudio(_e, on ? 1 : 0);

  @override
  bool setStretchEnabled(bool on) => _bind.setStretchEnabled(_e, on ? 1 : 0) == 0;

  @override
  bool setOriginalBpm(int id, {required bool isChannel, required double bpm}) =>
      _bind.setOriginalBpm(_e, id, isChannel ? 1 : 0, bpm) == 0;

  @override
  ClipRegion? clipRegion(int clipId) {
    final p = calloc<Int64>(3);
    try {
      if (_bind.clipRegion(_e, clipId, p, p + 1, p + 2) != 0) return null;
      return (offset: p[0], length: p[1], bufferFrames: p[2]);
    } finally {
      calloc.free(p);
    }
  }

  @override
  int get stretchGeneration => _bind.stretchGeneration(_e);

  @override
  bool get deviceHealthy {
    final b = _b;
    if (b == null || !deviceOk) return false;
    return deviceOk = b.deviceHealthy(_e) == 1;
  }

  @override
  void suspendDevice() {
    final b = _b;
    if (b == null) return;
    b.stopDevice(_e);
    deviceOk = false;
  }

  @override
  bool resumeDevice() {
    final b = _b;
    if (b == null || _loads.closed) return false;
    return deviceOk = b.startDevice(_e) >= 0;
  }

  @override
  void dispose() {
    final b = _b;
    if (b == null || _loads.closed) return;
    final e = _e;
    b.stopDevice(e);
    deviceOk = false;
    // Destroy only after in-flight loads return (may be immediate).
    _loads.close(() {
      b.destroy(e);
      if (_midiBuf != nullptr) calloc.free(_midiBuf);
      _midiBuf = nullptr;
      _e = nullptr;
      _b = null;
    });
  }
}

FileOverview? _overviewOn(String path, int bins, int cancel) {
  final b = MusianBindings(MusianBindings.open());
  final c = path.toNativeUtf8();
  final out = malloc<Float>(bins * 2);
  final info = calloc<Int64>(3);
  final rate = (info + 1).cast<Int32>(), channels = (info + 2).cast<Int32>();
  try {
    if (b.fileOverview(c.cast<Char>(), out, bins, rate, channels, info, Pointer<Int32>.fromAddress(cancel)) != bins) {
      return null;
    }
    return FileOverview(
        peaks: Float32List.fromList(out.asTypedList(bins * 2)),
        rate: rate.value,
        channels: channels.value,
        frames: info.value);
  } finally {
    malloc
      ..free(c)
      ..free(out);
    calloc.free(info);
  }
}

int _loadClipOn(int engineAddr, int trackId, String path, int startFrame) {
  final b = MusianBindings(MusianBindings.open());
  final cPath = path.toNativeUtf8();
  try {
    return b.loadClip(
        Pointer<MusianEngine>.fromAddress(engineAddr), trackId, cPath.cast<Char>(), startFrame);
  } finally {
    malloc.free(cPath);
  }
}

int _addChannelOn(int engineAddr, String path) {
  final b = MusianBindings(MusianBindings.open());
  final cPath = path.toNativeUtf8();
  try {
    return b.addChannel(Pointer<MusianEngine>.fromAddress(engineAddr), cPath.cast<Char>());
  } finally {
    malloc.free(cPath);
  }
}

int _padLayerOn(int engineAddr, int id, int pad, int layer, String path, double lo, double hi) {
  final b = MusianBindings(MusianBindings.open());
  final cPath = path.toNativeUtf8();
  try {
    return b.padSetLayer(
        Pointer<MusianEngine>.fromAddress(engineAddr), id, pad, layer, cPath.cast<Char>(), lo, hi);
  } finally {
    malloc.free(cPath);
  }
}

/// [kind] 0 set channel sample, 1 edit open, 2 edit save.
int _pathCallOn(int engineAddr, int kind, int id, String path) {
  final b = MusianBindings(MusianBindings.open());
  final e = Pointer<MusianEngine>.fromAddress(engineAddr);
  final cPath = path.toNativeUtf8();
  try {
    return switch (kind) {
      0 => b.setChannelSample(e, id, cPath.cast<Char>()),
      1 => b.editOpen(e, cPath.cast<Char>()),
      3 => b.recordCheckFolder(e),
      _ => b.editSave(e, id, cPath.cast<Char>()),
    };
  } finally {
    malloc.free(cPath);
  }
}

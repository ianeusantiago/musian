@TestOn('windows')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/engine/engine_service.dart';
import 'package:musian/engine/musian_ffi.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/time_edit.dart';

/// The Debug build's engine, through the app's own bindings (the FakeEngine
/// tests never touch a native signature). Skipped when it was not built.
void main() {
  const limit = Timeout(Duration(minutes: 5));

  /// Waits until [done], running [each] between looks. The limit only stops a
  /// hang: how long a stretch takes depends on the machine's load.
  Future<void> until(bool Function() done, [void Function()? each]) async {
    final clock = Stopwatch()..start();
    while (!done() && clock.elapsed < const Duration(seconds: 90)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      each?.call();
    }
  }

  final dll = File('build/windows/x64/runner/Debug/musian_engine.dll').absolute;

  test('the app and the engine agree on the insert count', () async {
    expect(MusianBindings(DynamicLibrary.open(dll.path)).insertCount(), kInsertCount);
    final e = EngineService();
    await e.init();
    addTearDown(e.dispose);
    expect(e.mixerPeaks(), hasLength(kInsertCount * 2));
    // Plan 23 signatures: the native side reads each value where Dart put it.
    expect([e.setInsertDelay(64, 500), e.setInsertDelay(1, 500.5), e.setInsertDelay(65, 1)], [true, false, false]);
    expect([e.setInsertEqQ(64, 2, 8), e.setInsertEqQ(1, 0, 0.2), e.setInsertEqQ(1, 3, 1)], [true, false, false]);
    expect(e.setSendPre(1, 64, true), isFalse); // no link yet
    expect(e.setSend(1, 64, 0.5, false), isTrue);
    expect([e.setSendPre(1, 64, true), e.setSendPre(64, 1, true)], [true, false]);
    expect(e.automationCreate(15, 1, 64, 0), greaterThan(0));
    expect(e.automationCreate(15, 1, 1, 0), -1);
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  test('plan 31 calls against the real engine', () async {
    DynamicLibrary.open(dll.path);
    final e = EngineService();
    await e.init();
    addTearDown(e.dispose);
    final offline = !e.deviceOk;

    expect([e.scopeWatch(0, -1, true), e.scopeWatch(65, -1, true), e.scopeWatch(2, 3, true)], [0, -1, -1]);
    expect(e.setFx(2, 3, 17), isTrue);
    expect([e.setFxParam(2, 3, 7, 1), e.setFxParam(2, 3, 8, 1)], [true, false]);
    expect(e.scopeWatch(2, 3, true), 0);
    expect(e.scopeRead(2, 3, 0, 64), isNotNull);
    expect(e.moveFx(2, 3, 5), isTrue);
    expect(e.scopeRead(2, 3, 0, 64), isNull);
    expect(e.scopeRead(2, 5, 0, 64), isNotNull);
    expect(e.scopeRead(1, -1, 0, 64), isNull);
    e.setCpuDetail(true);
    // Master sounds nothing, but its tap runs with the device (or not at all).
    if (offline) expect(e.scopeRead(0, -1, -1, 64)!.frames, isEmpty);
    final s = e.scopeSpectrum(0, -1, bins: 128, fftSize: 2048)!;
    expect(s.db, hasLength(128));
    expect(s.db, everyElement(kFloorDb));
    expect(e.scopeSpectrum(0, -1, bins: 128, fftSize: 1000), isNull);
    final l = e.loudness(0, -1)!;
    expect([l.momentary, l.integrated, l.truePeak, l.rmsR], everyElement(kFloorDb));
    expect([e.loudnessReset(0, -1), e.loudnessReset(1, -1)], [true, false]);
    expect(e.cpuLoad().average, inInclusiveRange(0, 100));
    for (final it in e.cpuItems()) {
      expect([it.slot, it.load > 0], [it.kind == LoadKind.effect ? isNonNegative : -1, true]);
    }
    expect([e.scopeWatch(0, -1, false), e.scopeWatch(0, -1, false)], [0, -1]);
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  // Holds with or without an output device; only silence is played.
  test('plan 29: the audio output through the bindings', () async {
    DynamicLibrary.open(dll.path);
    expect([for (var c = 0; c >= -8; c--) OutputError.of(c)?.code], [null, -1, -2, -3, -4, -5, -6, -7, -8]);
    final e = EngineService();
    await e.init(sampleRate: 44100, output: const OutputChoice(deviceId: 'não existe', bufferFrames: 960));
    addTearDown(e.dispose);
    var s = e.outputStatus;
    expect(s.sampleRate, 44100);
    expect(s.error, OutputError.missing); // a substitute plays, or nothing can
    expect(s.state, e.deviceOk ? OutputState.substitute : OutputState.lost);
    expect(e.pollOutput(), isFalse);

    final list = e.outputDevices();
    expect(list.where((d) => d.isDefault).length, lessThan(2));
    expect(e.outputCaps('não existe', OutputMode.shared).error, isNotNull);
    expect(e.setOutput(const OutputChoice(bufferFrames: -1)), OutputError.badArgs);
    if (!e.deviceOk) return;
    expect(s.deviceId, list.firstWhere((d) => d.isDefault).id);
    expect(s.deviceName, list.firstWhere((d) => d.isDefault).name);

    final caps = e.outputCaps(null, OutputMode.shared);
    expect(caps.error, isNull);
    expect(caps.rates, kSampleRates);
    expect(caps.max, greaterThan(caps.min));
    expect(e.setOutput(OutputChoice(bufferFrames: caps.max)), isNull);
    s = e.outputStatus;
    expect((s.state, s.error, s.mode), (OutputState.running, null, OutputMode.shared));
    expect(s.bufferFrames, greaterThan(caps.min));
    expect(e.setOutput(const OutputChoice(deviceId: 'não existe')), OutputError.missing);
    expect(e.outputStatus.state, OutputState.running);
    expect(e.deviceHealthy, isTrue);

    e.suspendDevice();
    expect(e.outputStatus.state, OutputState.stopped);
    expect(e.pollOutput(), isFalse);
    expect(e.setOutput(const OutputChoice()), isNull);
    expect(e.resumeDevice(), isTrue);
    expect(e.outputStatus.state, OutputState.running);
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  test('the folder of the takes is checked through the bindings', () async {
    DynamicLibrary.open(dll.path);
    final d = Directory.systemTemp.createTempSync('musian_takes');
    addTearDown(() => d.deleteSync(recursive: true));
    final e = EngineService();
    await e.init();
    addTearDown(e.dispose);
    e.setRecordFolder('${d.path}/Gravações');
    expect(await e.checkRecordFolder(), isNot(1)); // 2 on a full disk
    e.setRecordFolder('${d.path}/some/Takes');
    expect(await e.checkRecordFolder(), 1);
    expect(d.listSync(), isEmpty);
    expect(e.recordTrouble(), 0);
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  test('plan 22 calls against the real engine', () async {
    // Loaded by path first: the bindings then find it by name.
    DynamicLibrary.open(dll.path);
    final e = EngineService();
    await e.init();
    addTearDown(e.dispose);
    e.setMasterVolume(0);

    expect(e.setTempoMap([(tick: 0, bpm: 120, curve: 1), (tick: 384, bpm: 60, curve: 1)]), isTrue);
    expect(e.tickToFrame(384), 96000);
    expect(e.tickToFrame(768), 288000);
    expect(e.frameToTick(288000), closeTo(768, 1e-9));
    expect(e.setTempoMap([(tick: 0, bpm: 9, curve: 0)]), isFalse);
    expect(e.setTimeSignatures([(tick: 0, num: 7, den: 8)]), isTrue);
    expect(e.setTimeSignatures([(tick: 0, num: 7, den: 3)]), isFalse);
    expect(e.setLoopRegion(384, 768), isTrue);
    expect(e.setLoopRegion(0, 0), isTrue);

    final track = e.addTrack();
    final pat = e.addPatternClip(track, 1, 0, 96000, 0);
    expect(pat, greaterThan(0));
    expect(e.placeClipTicks(pat, track, 384, 384), isTrue);
    expect(e.clipRegion(pat)!.length, 192000);
    expect(e.placeClipTicks(99999, track, 0, 1), isFalse);

    // A 120 BPM second of sine: twice as long in the 60 BPM zone, and back.
    final dir = Directory.systemTemp.createTempSync('musian_dll');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}/s.wav')..writeAsBytesSync(_wav(48000));
    final clip = await e.loadClip(track, wav.path, 0);
    expect(clip.lengthFrames, 48000);
    expect(e.setOriginalBpm(clip.id, isChannel: false, bpm: 120), isTrue);
    Future<void> length(int want) async {
      await until(() => (e.clipRegion(clip.id)!.length - want).abs() <= 2);
      expect(e.clipRegion(clip.id)!.length, closeTo(want, 2));
    }

    var gen = e.stretchGeneration;
    void bumped() {
      expect(e.stretchGeneration, greaterThan(gen));
      gen = e.stretchGeneration;
    }

    expect(e.placeClipTicks(clip.id, track, 384, 0), isTrue);
    await length(96000);
    bumped();
    expect(e.placeClipTicks(clip.id, track, 0, 0), isTrue); // ratio 1: at once
    expect(e.clipRegion(clip.id)!.length, 48000);
    bumped();
    // A copy landing in the other zone has its buffer at once (cached).
    final copy = e.duplicateClip(clip.id, track, 96000);
    expect(copy, greaterThan(0));
    expect(e.clipRegion(copy)!.length, closeTo(96000, 2));
    bumped();
    expect(e.setTempoMap(const []), isTrue);
    expect(e.tickToFrame(768), 192000);
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  test('plan 28: a file with accents in its path previews, shows and loads', () async {
    DynamicLibrary.open(dll.path);
    final e = EngineService();
    await e.init();
    addTearDown(e.dispose);
    e.setMasterVolume(0);
    final dir = Directory.systemTemp.createTempSync('musian_prévia ção');
    addTearDown(() => dir.deleteSync(recursive: true));
    const rate = 44100, frames = rate ~/ 2;
    final wav = ByteData(44 + frames * 2);
    void tag(int at, String s) => [for (final (i, u) in s.codeUnits.indexed) wav.setUint8(at + i, u)];
    tag(0, 'RIFF');
    wav.setUint32(4, 36 + frames * 2, Endian.little);
    tag(8, 'WAVEfmt ');
    wav
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, rate, Endian.little)
      ..setUint32(28, rate * 2, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little);
    tag(36, 'data');
    wav.setUint32(40, frames * 2, Endian.little);
    for (var i = 0; i < frames; i++) {
      wav.setInt16(44 + i * 2, 16384, Endian.little);
    }
    final path = '${dir.path}${Platform.pathSeparator}Açaí.wav';
    File(path).writeAsBytesSync(wav.buffer.asUint8List());

    final o = (await e.fileOverview(path, 8).result)!;
    expect((o.rate, o.channels, o.frames), (rate, 1, frames));
    expect(o.peaks, everyElement(closeTo(.5, 1e-3)));
    final cancelled = e.fileOverview(path, 8)..cancel();
    await cancelled.result;
    cancelled.cancel(); // after its end: harmless
    expect(await e.fileOverview('$path.missing', 8).result, isNull);

    expect(e.previewFile(path, .5), 0);
    expect(e.previewFilePos(), greaterThanOrEqualTo(0));
    e.previewFileGain(.2);
    e.previewFileStop();
    expect(e.previewFilePos(), -1);
    expect(e.previewFile('$path.txt', .5), 0);
    await until(() => e.previewFilePos() != 0);
    expect(e.previewFilePos(), -2);
    expect(await e.addChannel(path), greaterThan(0));
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  test('instruments against the real engine', () async {
    DynamicLibrary.open(dll.path);
    final e = EngineService();
    await e.init();
    addTearDown(e.dispose);
    e.setMasterVolume(0);
    for (final s in kInstruments) {
      expect(e.instrumentParamCount(s.engineType), s.params.length, reason: s.type);
      final id = e.addInstrumentChannel(s.engineType);
      expect(id, greaterThan(0));
      for (final (i, p) in s.params.indexed) {
        expect(e.instrumentParamDefault(s.engineType, i), closeTo(p.defaultValue, 1e-6), reason: '${s.type} $i');
      }
      expect(e.setInstrumentParam(id, 1, .25), isTrue);
      expect(e.instrumentParam(id, 1), .25);
      expect(e.setInstrumentParam(id, s.params.length, .5), isFalse);
      expect(e.automationCreate(kAutoInstrumentParam, id, 1, 0), greaterThan(0));
      expect(e.setSamplerParam(id, 9, 50), isTrue);
      expect(e.previewPad(id, 0, 1), s.hasPads);
      if (!s.hasPads) continue;
      final dir = Directory.systemTemp.createTempSync('musian_dll');
      addTearDown(() => dir.deleteSync(recursive: true));
      final wav = File('${dir.path}/s.wav')..writeAsBytesSync(_wav(4800));
      await e.setPadLayer(id, 3, 1, wav.path, 0, .5);
      expect(e.setPadLayerRange(id, 3, 1, .5, 1), isTrue);
      expect(e.setPadLayerRange(id, 3, 0, .5, 1), isFalse);
      await expectLater(e.setPadLayer(id, 3, 1, '${dir.path}/no.wav', 0, 1), throwsA(isA<MusianLoadException>()));
      expect(e.setPadInsert(id, 3, kInsertCount - 1), isTrue);
      expect(e.setPadInsert(id, 3, kInsertCount), isFalse);
      expect(e.routeChannel(id, kInsertCount - 1), isTrue);
      expect(e.setPadInsert(id, 3, -1), isTrue);
      expect(e.clearPadLayer(id, 3, 1), isTrue);
    }
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  test('a project saved while the engine stretches stores the right region', () async {
    DynamicLibrary.open(dll.path);
    final e = EngineService();
    await e.init();
    e.setMasterVolume(0);
    final dir = Directory.systemTemp.createTempSync('musian_dll');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}/loop 120bpm.wav')..writeAsBytesSync(_wav(48000 * 20));
    final c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(e),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    addTearDown(e.dispose);
    addTearDown(c.dispose);
    final ps = c.read(projectProvider.notifier);
    ps.setBpm(100);
    await ps.addFile(wav.path);
    ClipModel clip() => ps.allClips.single;
    final pending = clip().bufferFrames == 960000; // the job is 20 s of audio
    ps.trimClip(clip().info.id, newOffset: 240000, newLength: 480000, measuredOn: 960000);
    void saved() {
      final d = captureDocument(c).tracks.single.clips.single;
      expect(d.offset, closeTo(288000, 2));
      expect(d.length, closeTo(576000, 2));
    }

    saved();
    await until(() => clip().bufferFrames >= 1100000, () {
      saved();
      ps.tick();
    });
    expect(clip().bufferFrames, closeTo(1152000, 2));
    saved();
    if (!pending) markTestSkipped('the stretch finished before the first save');
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');

  test('a stretched clip landing on a tempo step after removed time plays the new tempo', () async {
    DynamicLibrary.open(dll.path);
    final e = EngineService();
    await e.init();
    e.setMasterVolume(0);
    final dir = Directory.systemTemp.createTempSync('musian_dll');
    addTearDown(() => dir.deleteSync(recursive: true));
    final wav = File('${dir.path}/loop 95bpm.wav')..writeAsBytesSync(_wav(121263));
    final c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(e),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    addTearDown(e.dispose);
    addTearDown(c.dispose);
    final ps = c.read(projectProvider.notifier)..setBpm(95);
    final autos = c.read(automationsProvider.notifier)..createTempoClip();
    autos.setPoints(c.read(automationsProvider).single.id, [
      AutoPoint(0, tempoNorm(95), type: CurveType.hold),
      AutoPoint(3072, tempoNorm(60), type: CurveType.hold),
      AutoPoint(3456, tempoNorm(60)),
    ]);
    ps.setPatternTicks(ps.allClips.single.info.id, (start: 0, length: 3456, offset: 0));
    await ps.addFile(wav.path);
    ClipModel clip() => ps.allClips.firstWhere((x) => !x.isAutomation);
    Future<void> settled() async {
      await until(() => (clip().info.lengthFrames - 192000).abs() <= 2, ps.tick);
      expect(clip().info.lengthFrames, closeTo(192000, 2));
    }

    final h = c.read(historyProvider.notifier), i = clip().info;
    h.run(MoveClipCommand(i.id, i.trackId, 0, i.trackId, ps.tickFrames(3072)));
    await settled();
    h.run(RemoveTimeCommand(c.read(markersProvider.notifier), 0, 1536));
    ps.tick();
    await settled();
  }, timeout: limit, skip: dll.existsSync() ? false : 'no Debug build');
}

Uint8List _wav(int frames) {
  final b = ByteData(44 + frames * 2);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + frames * 2, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, 48000, Endian.little);
  b.setUint32(28, 96000, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, frames * 2, Endian.little);
  for (var i = 0; i < frames; i++) {
    b.setInt16(44 + i * 2, (8000 * math.sin(i * 2 * math.pi * 220 / 48000)).round(), Endian.little);
  }
  return b.buffer.asUint8List();
}

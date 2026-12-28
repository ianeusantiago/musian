import 'dart:typed_data';

import '../state/step_props.dart';

/// Mixer inserts, Master included (musian_insert_count): 0 = Master, 1..64.
const kInsertCount = 65;

/// A clip placed on a track, as returned by the engine.
class ClipInfo {
  const ClipInfo({
    required this.id,
    required this.trackId,
    required this.startFrame,
    required this.lengthFrames,
  });

  final int id;
  final int trackId;
  final int startFrame;
  final int lengthFrames;

  ClipInfo copyWith({int? id, int? trackId, int? startFrame, int? lengthFrames}) => ClipInfo(
        id: id ?? this.id,
        trackId: trackId ?? this.trackId,
        startFrame: startFrame ?? this.startFrame,
        lengthFrames: lengthFrames ?? this.lengthFrames,
      );
}

/// A clip's played region and its playable-buffer length, in frames of the
/// playable (possibly time-stretched) buffer.
typedef ClipRegion = ({int offset, int length, int bufferFrames});

/// Thrown when the engine cannot load an audio file.
class MusianLoadException implements Exception {
  MusianLoadException(this.code, this.path);

  /// Engine code: -1 not found / bad start, -2 unsupported, -3 corrupt,
  /// -100 unknown track.
  final int code;
  final String path;

  String get reason => switch (code) {
        -1 => 'not found',
        -2 => 'unsupported',
        -3 => 'corrupt',
        -100 => 'unknown track',
        _ => 'error $code',
      };

  @override
  String toString() => 'MusianLoadException($reason, $path)';
}

/// Ownership rule: the native engine must outlive every in-flight
/// [EngineApi.loadClip] (the decode runs on a helper isolate holding the raw
/// engine address). [EngineApi.dispose] therefore closes the engine to new
/// loads immediately and destroys it only once in-flight loads have finished;
/// see [LoadGate]. All other calls are made from the UI isolate only, which
/// serialises them as the C API requires.
abstract interface class EngineApi {
  /// Creates the engine and starts its audio on [output] (a substitute when it
  /// cannot be opened: see [outputStatus]). The rate cannot change afterwards.
  Future<void> init({int sampleRate = 48000, OutputChoice output = const OutputChoice()});
  int addTrack();

  /// Decodes [path] onto [trackId]. Throws [MusianLoadException].
  Future<ClipInfo> loadClip(int trackId, String path, int startFrame);
  void moveClip(int clipId, int trackId, int startFrame);

  /// False if the clip is unknown.
  bool removeClip(int clipId);

  /// [bins] (min, max) pairs, interleaved: length == bins * 2.
  Float32List peaks(int clipId, int bins);
  /// False: Record is on and the last take is still being written. Nothing
  /// began: play again a little later.
  bool play();
  void stop();

  /// [stop], but the playhead stays where it is.
  void pause();

  /// False if rejected (outside 10..522 or NaN).
  bool setBpm(double bpm);

  /// False if rejected (start < 0 or end <= start).
  bool setLoop(int start, int end, bool enabled);

  // ---- Tempo map, signatures, loop region (plan 22; ticks PPQ 96). ----
  /// Sorted points, bpm 10..522; empty = constant project BPM. False if rejected.
  bool setTempoMap(List<TempoPoint> points);

  /// Sorted changes (num 1..32, den 1/2/4/8/16/32); empty = 4/4.
  bool setTimeSignatures(List<TimeSig> sigs);

  /// Loop region in ticks; (0, 0) = none.
  bool setLoopRegion(int startTick, int endTick);

  /// Places a clip by ticks ([lengthTicks] <= 0 keeps the length).
  bool placeClipTicks(int clipId, int trackId, double startTick, double lengthTicks);

  /// Through the current tempo map (or the constant project BPM).
  int tickToFrame(double tick);
  double frameToTick(int frame);

  /// Moves the playhead (stopped or playing). False if [frame] < 0.
  bool seek(int frame);

  /// Click on every beat while playing.
  void setMetronome(bool enabled);

  /// Master gain, 0..1.
  void setMasterVolume(double v);

  /// False if the clip is unknown or the region is invalid.
  bool setClipRegion(int clipId, int offset, int length);

  /// False if the clip is unknown or [gain] is outside 0..4.
  bool setClipGain(int clipId, double gain);
  bool setClipMute(int clipId, bool muted);

  /// New clip id (sharing the decoded buffer), or negative on failure.
  int duplicateClip(int clipId, int trackId, int startFrame);
  int get position;

  /// (left, right) peak since the last call.
  (double, double) masterPeak();
  void setTrackVolume(int trackId, double v);
  void setTrackMute(int trackId, bool m);
  void setTrackSolo(int trackId, bool s);

  /// Decodes [path] into a new channel-rack channel; returns its id.
  /// Throws [MusianLoadException]. Runs off the UI isolate like [loadClip].
  Future<int> addChannel(String path);

  /// Adds a Musian Synth channel (same id space as samplers); its id, or
  /// negative on failure. It starts with the engine's default params.
  int addSynthChannel();

  /// Normalised 0..1 synth param [param] (0..42). False on bad args or a
  /// non-synth / unknown channel.
  bool setSynthParam(int channelId, int param, double value01);

  /// Adds an instrument channel of engine [type] (2 kick, 3 Tri Osc, 4 Drum
  /// Pads) with its default params; its id, or negative on failure.
  int addInstrumentChannel(int type);

  /// Normalised 0..1 instrument param. False on bad args or a channel that is
  /// no instrument.
  bool setInstrumentParam(int channelId, int param, double value01);

  /// Current instrument param (automated value while automation drives it).
  double instrumentParam(int channelId, int param);

  /// Number of params of engine [type] and their defaults.
  int instrumentParamCount(int type);
  double instrumentParamDefault(int type, int param);

  /// Decodes [path] (off the UI thread) into sample [layer] of Drum Pads
  /// [pad], playing for velocities [lo] <= v < [hi]. Throws
  /// [MusianLoadException]; the old sample stays then.
  Future<void> setPadLayer(int channelId, int pad, int layer, String path, double lo, double hi);

  /// Changes only the velocity range of a loaded layer.
  bool setPadLayerRange(int channelId, int pad, int layer, double lo, double hi);
  bool clearPadLayer(int channelId, int pad, int layer);

  /// Mixer insert of a pad; -1 = the channel's.
  bool setPadInsert(int channelId, int pad, int insert);
  bool previewPad(int channelId, int pad, double velocity);

  /// Sampler channel setting [param] (0..15, engine units). False on an
  /// unknown channel / param or a value out of range (nothing changes).
  bool setSamplerParam(int channelId, int param, double value);

  /// Current value of sampler setting [param]; NaN when unknown. Pitch (9)
  /// is the live automated value while automation drives it.
  double samplerParam(int channelId, int param);

  /// Sampler INS param [param] of [target] (0 pan, 1 vol, 2 Mod X, 3 Mod Y,
  /// 4 pitch, 5 filter). False on bad args or a value out of range.
  bool setInsParam(int channelId, int target, int param, double value);

  /// Current INS value; NaN when unknown. Mod X/Y base (target 5, params
  /// 0/1) is the live automated value while automation drives it.
  double insParam(int channelId, int target, int param);

  /// Channel Misc param [param] (0..27, engine units; both channel kinds,
  /// Mod X/Y ones sampler-only). False on bad args or out of range.
  bool setMiscParam(int channelId, int param, double value);

  /// Current Misc value; NaN when unknown.
  double miscParam(int channelId, int param);

  /// Dropped arp/echo events; -2 = no free NoteFx slot (plays dry); -1 unknown.
  int noteFxDropped(int channelId);

  /// False if the channel is unknown.
  bool removeChannel(int channelId);
  void setChannelVolume(int channelId, double v);
  void setChannelPan(int channelId, double p);
  void setChannelMute(int channelId, bool m);
  void setChannelSolo(int channelId, bool s);

  /// False if the channel is unknown or [step] is out of range.
  bool setStep(int channelId, int step, bool on);

  /// 1..512 steps; false if rejected.
  bool setPatternLength(int steps);

  /// 0..1.
  void setSwing(double swing);

  /// False = PAT (loop the pattern), true = SONG (timeline).
  void setSongMode(bool song);

  /// Plays the channel's sample once, now.
  void previewChannel(int channelId);

  /// Replaces the channel's piano-roll notes (ticks, PPQ 96). False if rejected.
  bool setChannelNotes(int channelId, List<EngineNote> notes);

  // ---- Patterns (engine ids; default pattern 1; ids never reused) ----
  /// New pattern id (> 0), or negative when 999 exist.
  int patternCreate();

  /// False if unknown or the only pattern. Its clips are removed too.
  bool patternDelete(int patternId);

  /// Current pattern (PAT mode and [setStep]/[setChannelNotes]/[setPatternLength]).
  bool patternSelect(int patternId);

  /// 1..512 steps.
  bool patternSetLength(int patternId, int steps);
  bool setStepIn(int patternId, int channelId, int step, bool on);

  /// Step on/off plus its properties (`musian_set_step_ex(_in)`); every app
  /// step publish goes through these. False if rejected.
  bool setStepEx(int channelId, int step, bool on, StepProps props);
  bool setStepExIn(int patternId, int channelId, int step, bool on, StepProps props);

  /// New Layer channel (no audio; triggers its children); id > 0 or -1.
  int addLayerChannel();

  /// Replaces the layer's children (0..64 ids). False on a cycle, an unknown
  /// id or a non-layer target.
  bool setLayerChildren(int layerId, List<int> children);
  bool setChannelNotesIn(int patternId, int channelId, List<EngineNote> notes);

  /// Pattern clip (timeline frames); clip id > 0 or negative on failure.
  /// Move/region/mute/duplicate/remove use the audio clip calls.
  int addPatternClip(int trackId, int patternId, int startFrame, int lengthFrames, int offsetFrames);

  // ---- Automation (engine ids; see musian_engine.h) ----
  /// New automation of target {kind, a, b, c}; id > 0, or -1 (bad target).
  int automationCreate(int kind, int a, int b, int c);

  /// Replaces the points (clip-local ticks, values 0..1). False if rejected.
  bool automationSetPoints(int id, List<EngineAutoPoint> points);

  /// Also removes its clips. False if unknown.
  bool automationDelete(int id);

  /// Automation clip (timeline frames); clip id > 0 or negative.
  int addAutomationClip(int trackId, int automationId, int startFrame, int lengthFrames, int offsetFrames);

  /// Last applied 0..1 value of the target, or -1 when not automated.
  double automationValue(int kind, int a, int b, int c);

  /// Plays the channel's sample once at [pitch] (MIDI, 72 = C5 = unpitched).
  void previewNote(int channelId, int pitch, double velocity);

  // ---- Live playing and MIDI input (plan 30; see musian_engine.h) ----
  /// A note on until [liveNoteOff], through loops and seeks; never exported.
  /// False if rejected. Hitting a pitch twice plays it again.
  bool liveNoteOn(int channelId, int pitch, double velocity);

  /// Does nothing if the pitch is not on (stop and export let go of it).
  void liveNoteOff(int channelId, int pitch);

  /// Ends every live note, of the app and of the MIDI devices.
  void livePanic();

  /// Reads the MIDI inputs again in the background and closes those unplugged.
  /// Returns at once: how many readings ended so far; when that changes,
  /// [midiInputs] is new.
  int midiRescan();

  /// The inputs as last read.
  List<MidiInput> midiInputs();

  /// Handle > 0 (the same when already open), or -2 missing, -3 in use by
  /// another program, -4 other failure, -5 more than 8.
  int midiOpen(String id);
  bool midiClose(int handle);

  /// False once closed or unplugged (its notes ended).
  bool midiIsOpen(int handle);

  /// [curve] a [MidiCurve]; [bendSemitones] 0..24.
  bool midiConfig(int handle, {required int curve, required double bendSemitones});

  /// Channel the devices play; 0 = none (events are still reported).
  bool setMidiTarget(int channelId);

  /// Everything played since the last call, live notes of the app included,
  /// stamped by the engine. Poll it often (every frame).
  List<MidiEvent> midiPoll();

  /// Messages lost so far because a queue was full.
  int midiDropped();

  /// On: a record pass (count-in, [recordState]) also runs with no armed
  /// input, for recording notes and automation. From the next play.
  void setRecordNotes(bool on);

  /// Off: a record pass takes no audio, whatever is armed. From the next play.
  void setRecordAudio(bool on);

  /// Time-stretch samples to the project BPM (engine default: on).
  bool setStretchEnabled(bool on);

  /// Original BPM of a clip or channel (0 = unknown: never stretched;
  /// else 20..999). The engine stretches on a worker, then swaps the buffer
  /// and rescales the clip region; poll [stretchGeneration] to notice.
  bool setOriginalBpm(int id, {required bool isChannel, required double bpm});

  /// Null if the clip is unknown.
  ClipRegion? clipRegion(int clipId);

  /// Changes whenever a finished stretch was swapped in.
  int get stretchGeneration;
  /// False when the audio device is not running (open failed, or suspended).
  bool get deviceOk;

  /// Polls the native device: false once it died (e.g. unplugged) or is closed.
  /// Clears [deviceOk] when the device is found dead.
  bool get deviceHealthy;

  /// Pan law of tracks, channels and notes: 0 circular (default), 1 triangular.
  bool setPanLaw(int law);

  // ---- Audio output (musian_engine.h, "Audio output"). ----
  /// Re-reads the active outputs.
  List<OutputDevice> outputDevices();

  /// What [deviceId] (null = the Windows default) offers in [mode] at the
  /// engine's rate. Asks the driver (up to some 100 ms): not from build().
  OutputCaps outputCaps(String? deviceId, OutputMode mode);

  /// Switches the output at once; playback goes on. Null when it worked (or was
  /// kept for the next [resumeDevice], while the device is closed). When
  /// refused, says why and the previous output goes on.
  OutputError? setOutput(OutputChoice choice);

  /// To be called about once a second while the app runs: replaces a lost
  /// device, goes back to the chosen one when it returns, follows the Windows
  /// default. True when the output changed ([deviceOk], [outputStatus]).
  bool pollOutput();

  /// The output as it is now.
  OutputStatus get outputStatus;

  /// Closes the audio device (app backgrounded).
  void suspendDevice();

  /// Reopens the audio device; returns false if it could not be opened.
  bool resumeDevice();

  // ---- Mixer (insert 0 = Master, 1..64). False if rejected. ----
  bool setInsertVolume(int insert, double v);
  bool setInsertPan(int insert, double p);
  bool setInsertMute(int insert, bool m);
  bool setInsertSolo(int insert, bool s);
  bool setInsertStereoSep(int insert, double sep);
  bool setInsertPhaseInvert(int insert, bool on);
  bool setInsertSwap(int insert, bool on);

  /// [band] 0 low shelf, 1 peak, 2 high shelf; 20..20000 Hz, -18..18 dB.
  bool setInsertEq(int insert, int band, double freqHz, double gainDb);

  /// Width of an EQ band, Q 0.3 (wide)..8 (narrow).
  bool setInsertEqQ(int insert, int band, double q);

  /// Track delay, 0..500 ms.
  bool setInsertDelay(int insert, double ms);

  /// Whether the existing link [src] → [dst] taps before the fader and pan. A
  /// removed link forgets it: send it again after every [setSend] that may
  /// have created the link.
  bool setSendPre(int src, int dst, bool pre);
  bool routeChannel(int channelId, int insert);
  bool routeTrack(int trackId, int insert);

  /// Send [src] → [dst] (both 1..64, src != dst). [level] 0..1.25; < 0 removes
  /// the link. [sidechain]: silent link that only feeds dst's sidechain input.
  /// False on bad args or if a new link would close a loop.
  bool setSend(int src, int dst, double level, bool sidechain);

  /// Master link of insert 1..64 (default on).
  bool setToMaster(int insert, bool on);

  // ---- Effect slots (0..9 per insert). False if rejected. ----
  /// [type] 0 none, 1 filter, 2 delay, 3 reverb, 4 compressor, 5 limiter,
  /// 6 distortion, 17 visualizer (all: fx_factory.h). A new effect starts with its default parameters.
  bool setFx(int insert, int slot, int type);

  /// Normalised 0..1; rejected on an empty slot.
  bool setFxParam(int insert, int slot, int param, double value01);
  bool setFxMix(int insert, int slot, double mix);
  bool setFxEnabled(int insert, int slot, bool on);
  bool setFxSlotsEnabled(int insert, bool on);

  /// The slot at [from] moves to [to]; the ones between shift by one.
  bool moveFx(int insert, int from, int to);

  /// [kInsertCount]*2 floats (L,R per insert), peak since the last call.
  Float32List mixerPeaks();

  // ---- Visualizers (musian_scope_watch and what follows it). ----
  // A point is an insert's output ([slot] -1, 0 = Master) or the input of the
  // Visualizador effect in a slot; the latter follows the effect when it moves
  // and ends when it is replaced or removed (as every project load does). A
  // point that is not watched (any more) answers null / false: watch again.
  /// Counted: one off per on. 0 ok, -1 nothing to watch / not watched, -2 too
  /// many points (4 inserts, 8 effects).
  int scopeWatch(int insert, int slot, bool on);

  /// Up to [frames] frames from [pos] on (-1 = the newest ones); pass the
  /// returned pos to go on. Empty = nothing new.
  ScopeBlock? scopeRead(int insert, int slot, int pos, int frames);

  /// dBFS at 20 * 1000^(b / (bins - 1)) Hz; [fftSize] 2048, 4096 or 8192.
  ScopeSpectrum? scopeSpectrum(int insert, int slot, {required int bins, required int fftSize});

  /// Call it at least every 2 s, or the integrated value has a hole.
  Loudness? loudness(int insert, int slot);
  bool loudnessReset(int insert, int slot);

  // ---- Load. Shares of the block time (1 = all of it). ----
  CpuLoad cpuLoad();

  /// Measures channels, inserts and effects for [cpuItems] (off by default).
  void setCpuDetail(bool on);

  /// The costliest first; empty at rest and in the first half second.
  List<LoadItem> cpuItems();

  // ---- Offline WAV export (engine/include/musian/musian_engine.h). ----
  /// 0 started; -1 bad args; -2 already running; -3 bad destination folder.
  /// [format] 0 int16, 1 int24, 2 float32; [channels] 1/2; [range] 0 song,
  /// 1 pattern; [tail] 0 leave, 1 cut.
  int exportStart(String path,
      {required int format, required int channels, required int range, required int tail, required bool split});

  /// 0..1 (1 only when done).
  double exportProgress();

  /// 0 idle, 1 running, 2 done, 3 cancelled, 4 error.
  int exportState();

  /// Blocks until the worker stopped. False if nothing was running.
  bool exportCancel();

  /// Paths written by the last finished export (Master first).
  List<String> exportFiles();

  /// Name used for insert [insert] (1..64) in split file names.
  bool setExportInsertName(int insert, String name);

  // ---- Audio input / recording (musian_engine.h, plan 14). ----
  /// Re-enumerates the capture endpoints.
  List<InputDevice> inputDevices();

  /// [deviceId] null = no input; [mode] 0 canal 1, 1 canal 2, 2 estéreo.
  /// 0 ok, -1 bad insert/mode, -2 device missing, -3 access denied, -4 other.
  int setInsertInput(int insert, String? deviceId, int mode);
  bool armInsert(int insert, bool armed);
  bool setInsertMonitor(int insert, bool on);
  void setRecord(bool on, {required bool countIn});

  /// 0 idle, 1 count-in, 2 recording, 3 finished, 4 error.
  int recordState();

  /// Finished takes not read yet (read-and-clear).
  List<RecordTake> recordTakes();

  /// Drops queued takes and those of the live pass (files stay on disk).
  void discardRecording();

  /// Frames lost during the current/last pass.
  int recordDropped();

  /// -200..200; false if rejected.
  bool setLatencyCompMs(int ms);

  /// Empty = Documents\Musian\Gravações. Applies from the next Play.
  void setRecordFolder(String folder);

  /// Whether takes can go to that folder: 0 yes, 1 it is gone or not
  /// writable, 2 little room. Off the UI isolate: a drive may not answer.
  Future<int> checkRecordFolder();

  /// Bits about the current or last pass: 1 it records in the default folder,
  /// 2 a file failed.
  int recordTrouble();

  /// The same of the pass before that one, and 4: it lost audio. A pass that
  /// begins while the last one is still being written takes its place.
  int recordTroubleBefore();

  // ---- Audio editor (plan 15). ----
  /// Replaces a sampler channel's sample, keeping its id and settings.
  /// Throws [MusianLoadException].
  Future<void> setChannelSample(int channelId, String path);

  /// Handle > 0; -1 unreadable, -2 longer than 30 min.
  Future<int> editOpen(String path);
  bool editClose(int h);
  int editLength(int h);

  /// (rate, channels) or null for an unknown handle.
  ({int rate, int channels})? editInfo(int h);

  /// bins × channels × (min, max), see musian_edit_peaks; empty on error.
  Float32List editPeaks(int h, int from, int to, int bins);

  /// 0 ok, -1 rejected, -4 out of memory.
  int editApply(int h, int op, int from, int to, double param);
  int editUndo(int h);
  int editRedo(int h);
  bool editCanUndo(int h);
  bool editCanRedo(int h);
  int editPreview(int h, int from, int to, bool loop);
  void editPreviewStop();

  /// Buffer frame under the preview, -1 when nothing plays.
  int editPreviewPos();

  /// 0 ok, -1 error (float-32 WAV, atomic).
  Future<int> editSave(int h, String path);

  /// Plays any audio file after Master's effects at Master's level (Browser),
  /// replacing the running preview. Loads in the background. 0 ok, -1 refused,
  /// -2 an export is running.
  int previewFile(String path, double gain);
  void previewFileStop();
  void previewFileGain(double gain);

  /// Seconds played (0 while loading), -1 nothing playing; the last file
  /// could not be played: -2 missing, -3 unsupported, -4 corrupt.
  double previewFilePos();

  /// Reads [path] in the background for its waveform; needs no running engine.
  FileOverviewJob fileOverview(String path, int bins);

  /// Refuses new loads at once; native teardown waits for in-flight loads.
  void dispose();
}

/// Waveform (min, max per bin) and format of an audio file.
class FileOverview {
  const FileOverview({required this.peaks, required this.rate, required this.channels, required this.frames});
  final Float32List peaks;
  final int rate, channels, frames;
  double get seconds => rate > 0 ? frames / rate : 0;
}

/// [result] is null for an unreadable file or after [cancel].
class FileOverviewJob {
  const FileOverviewJob(this.result, this.cancel);
  final Future<FileOverview?> result;
  final void Function() cancel;
}

/// Ops of musian_edit_apply.
abstract final class EditOp {
  static const normalize = 0, fadeIn = 1, fadeOut = 2, reverse = 3, gain = 4, silence = 5,
      delete = 6, crop = 7;
}

/// Tracks in-flight async operations so a resource can be released only
/// after they finish. Once [close]d, [run] refuses new work with
/// [StateError]; `onDrained` runs exactly once, when nothing is in flight.
class LoadGate {
  int _inFlight = 0;
  bool _closed = false;
  void Function()? _onDrained;

  bool get closed => _closed;
  int get inFlight => _inFlight;

  Future<T> run<T>(Future<T> Function() op) async {
    if (_closed) throw StateError('engine disposed');
    _inFlight++;
    try {
      return await op();
    } finally {
      _inFlight--;
      _drainIfIdle();
    }
  }

  void close(void Function() onDrained) {
    if (_closed) return;
    _closed = true;
    _onDrained = onDrained;
    _drainIfIdle();
  }

  void _drainIfIdle() {
    if (!_closed || _inFlight > 0) return;
    final f = _onDrained;
    _onDrained = null;
    f?.call();
  }
}

/// Tempo map point: [curve] 0 = linear to the next point, 1 = step.
typedef TempoPoint = ({double tick, double bpm, int curve});

/// Time signature change at [tick].
typedef TimeSig = ({int tick, int num, int den});

/// One piano-roll note as sent to the engine (`MusianNoteEx` fields).
typedef EngineNote = ({
  int start,
  int length,
  int pitch,
  double velocity,
  bool muted,
  double pan,
  double release,
  double modX,
  double modY,
  double fine,
  bool slide,
  bool porta,
  int color,
});

/// One automation point as sent to the engine.
typedef EngineAutoPoint = ({double ticks, double value, double tension, int type});

/// What the visualizers and meters read for silence.
const kFloorDb = -144.0;

/// Interleaved stereo frames; [pos] is the position after them.
typedef ScopeBlock = ({int pos, Float32List frames});

/// [live] false: at rest (no new sound for 250 ms), [db] all [kFloorDb].
typedef ScopeSpectrum = ({bool live, Float32List db});

/// LUFS, dBTP and dBFS ([kFloorDb] = silence). Integrated and true peak since
/// the watch or the last reset, kept at rest; peak and RMS of the last 400 ms.
typedef Loudness = ({
  bool live,
  double momentary,
  double shortTerm,
  double integrated,
  double truePeak,
  double peakL,
  double peakR,
  double rmsL,
  double rmsR,
});

const Loudness kNoLoudness = (
  live: false,
  momentary: kFloorDb,
  shortTerm: kFloorDb,
  integrated: kFloorDb,
  truePeak: kFloorDb,
  peakL: kFloorDb,
  peakR: kFloorDb,
  rmsL: kFloorDb,
  rmsR: kFloorDb,
);

/// [lateBlocks] counts since the engine was made.
typedef CpuLoad = ({double average, double peak, int lateBlocks});

enum LoadKind { channel, insert, effect }

/// [id] channel or insert (its effects included); [slot] -1 but for effects.
typedef LoadItem = ({LoadKind kind, int id, int slot, double load});

/// How the output is opened. The index is the engine's mode number.
enum OutputMode { shared, lowLatency, exclusive }

/// The sample rates a user can choose, by the bit order of the engine's masks.
const kSampleRates = [44100, 48000, 88200, 96000];

/// What the user chose. [deviceId] null = follow the Windows default;
/// [bufferFrames] 0 = the mode's default.
class OutputChoice {
  const OutputChoice({this.deviceId, this.mode = OutputMode.shared, this.bufferFrames = 0});
  final String? deviceId;
  final OutputMode mode;
  final int bufferFrames;

  @override
  bool operator ==(Object other) =>
      other is OutputChoice &&
      other.deviceId == deviceId &&
      other.mode == mode &&
      other.bufferFrames == bufferFrames;

  @override
  int get hashCode => Object.hash(deviceId, mode, bufferFrames);

  @override
  String toString() => 'OutputChoice($deviceId, ${mode.name}, $bufferFrames)';
}

/// An output endpoint; [mixRate] is the rate Windows runs it at (0 unknown).
typedef OutputDevice = ({String id, String name, bool isDefault, int mixRate});

/// Why an output was refused (MUSIAN_OUTPUT_*).
enum OutputError {
  badArgs(-1),

  /// Unplugged, disabled, or no output at all.
  missing(-2),

  /// Taken by another program.
  inUse(-3),

  /// Windows forbids exclusive use of the device.
  notAllowed(-4),

  /// The device does not have this mode.
  mode(-5),

  /// Not at the engine's sample rate in this mode.
  rate(-6),

  /// A take is running.
  recording(-7),
  failed(-8);

  const OutputError(this.code);
  final int code;

  /// Null for 0 (no error); an unknown code is [failed].
  static OutputError? of(int code) =>
      code >= 0 ? null : values.firstWhere((e) => e.code == code, orElse: () => failed);
}

/// Buffer sizes of a device in one mode, in frames: [min]..[max] by [step]
/// (0 = one size only). [error]: why the mode would be refused, null = it works.
/// [rates]: the [kSampleRates] that work in the mode, as far as known.
typedef OutputCaps = ({OutputError? error, int min, int max, int step, int defaultFrames, List<int> rates});

/// [substitute]: another output plays because the chosen one cannot;
/// [lost]: none opens, still trying. The index is the engine's state number.
enum OutputState { stopped, running, substitute, lost }

/// [error] tells why the chosen output does not play. [latencyFrames] is
/// measured, at [sampleRate]; 0 = not measured yet.
typedef OutputStatus = ({
  OutputState state,
  OutputError? error,
  OutputMode mode,
  int bufferFrames,
  int latencyFrames,
  int sampleRate,
  String deviceId,
  String deviceName,
});

/// A MIDI input; [handle] 0 = not open. [id] is stable across runs.
typedef MidiInput = ({String id, String name, int handle});

/// Velocity curves of [EngineApi.midiConfig].
abstract final class MidiCurve {
  static const soft = 0, linear = 1, hard = 2;
}

/// `MUSIAN_MIDI_*`. [lost]: events were lost, forget every open note.
/// [transport] (only with [EngineApi.setRecordNotes]): the song starts, stops,
/// wraps, jumps or changes pattern at `clock`, going on from `frame`/`tick`.
enum MidiEventType { noteOn, noteOff, controller, pitchBend, pressure, lost, transport }

/// [beforeStart]: count-in, or just before play; positions count back from
/// the start, below 0 too.
enum MidiEventState { stopped, playing, beforeStart }

/// One stamped event (`MusianMidiEvent`).
class MidiEvent {
  const MidiEvent({
    required this.type,
    this.frame = 0,
    this.tick = 0,
    this.clock = 0,
    this.device = 0,
    this.midiChannel = 0,
    this.data = 0,
    this.value = 0,
    this.channel = 0,
    this.state = MidiEventState.stopped,
    this.pass = 0,
    this.pattern = 0,
    this.forced = false,
    this.note = 0,
  });
  final MidiEventType type;

  /// Position heard when it was played: in the song, or in [pattern].
  final int frame;
  final double tick;

  /// Engine frames, never goes back: note lengths, and time while stopped.
  final int clock;

  /// Input handle, 0 = the app.
  final int device;
  final int midiChannel;

  /// Pitch, or controller number.
  final int data;

  /// Velocity (curve applied), controller or pressure 0..1; bend -1..1.
  final double value;

  /// Rack channel, 0 none.
  final int channel;
  final MidiEventState state;

  /// Changes when the playhead jumps: play, loop wrap, seek.
  final int pass;

  /// Pattern playing in PAT mode, 0 in SONG mode.
  final int pattern;

  /// Note off that no key sent: stop, panic, unplugged, export.
  final bool forced;

  /// The same number on a note's on and off.
  final int note;
}

/// A capture endpoint.
typedef InputDevice = ({String id, String name, int channels, bool isDefault});

/// One recorded file: placed at [startFrame], played from [offsetFrames].
typedef RecordTake = ({int insert, String path, int startFrame, int offsetFrames, int channels});

/// Parses the engine takes string (`insert|path|start|offset|channels` lines).
List<RecordTake> parseRecordTakes(String s) => [
      for (final l in s.split('\n'))
        if (l.split('|') case [final i, final path, final st, final off, final ch])
          (
            insert: int.parse(i),
            path: path,
            startFrame: int.parse(st),
            offsetFrames: int.parse(off),
            channels: int.parse(ch),
          ),
    ];

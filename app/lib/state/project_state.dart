import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../engine/engine_service.dart';
import '../project/document.dart';
import '../theme/settings.dart';
import 'audio_output.dart';
import 'automation.dart';
import 'hint.dart';
import 'history.dart';
import 'mixer.dart';
import 'patterns.dart';
import 'playlist_view.dart';
import 'project_info.dart' show SetBpmCommand;
import 'track_commands.dart';
import 'recording.dart' show RecordTakesCommand, kStillWritingHint;

/// Engine instance. `main` initialises it; tests override with a fake.
final engineProvider = Provider<EngineApi>((ref) {
  final e = EngineService();
  ref.onDispose(e.dispose);
  return e;
});

/// Returns a picked audio file path, or null if the user cancelled.
/// Throws [MusianLoadException] if a file was picked but has no usable path.
typedef AudioPicker = Future<String?> Function();

final audioPickerProvider = Provider<AudioPicker>((ref) => () async {
      final f = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['wav', 'flac', 'mp3'],
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      );
      if (f == null) return null;
      return f.path ?? (throw MusianLoadException(-1, f.name));
    });

const peakBins = 512;

/// "Buffer" length of a pattern clip: it loops, so any region is valid.
const kPatternClipBuffer = 1 << 50;

/// Ticks (PPQ 96) of one sixteenth step.
const kPatternStepTicks = 24;

/// Ticks per beat (PPQ 96) as a double.
const kTicksPerBeatD = 96.0;

/// Pattern clip position, length and pattern-local offset in ticks (PPQ 96).
typedef PatternTicks = ({int start, int length, int offset});

/// Original BPM from a file name like "loop 90bpm.wav" (`(\d{2,3})\s*bpm`,
/// case-insensitive, 20..999); null when absent. Only the file name counts.
double? bpmFromFileName(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  final m = RegExp(r'(?<!\d)(\d{2,3})\s*bpm', caseSensitive: false).firstMatch(name);
  if (m == null) return null;
  final v = int.parse(m.group(1)!);
  return v >= 20 && v <= 999 ? v.toDouble() : null;
}

/// A clip on the playlist. [info].lengthFrames is the played region length;
/// the region starts [offsetFrames] into the decoded buffer of
/// [bufferFrames] frames. All three are frames of the playable buffer, which
/// the engine swaps for a time-stretched one (see [ProjectState.syncClipRegions]).
class ClipModel {
  ClipModel({
    required this.info,
    required this.peaks,
    this.path = '',
    int? bufferFrames,
    this.offsetFrames = 0,
    this.muted = false,
    this.gain = 1.0,
    this.originalBpm = 0,
    this.pattern = 0,
    this.automation = 0,
    this.ticks,
    this.at,
    int? sourceFrames,
  })  : bufferFrames =
            bufferFrames ?? (pattern > 0 || automation > 0 ? kPatternClipBuffer : info.lengthFrames),
        sourceFrames = sourceFrames ?? bufferFrames ?? info.lengthFrames;
  final ClipInfo info;

  /// App pattern id of a pattern clip (see [patternsProvider]); 0 = audio clip.
  /// For pattern clips [offsetFrames] is the pattern-local frame at the clip
  /// start and [peaks] is empty.
  final int pattern;
  bool get isPattern => pattern > 0;

  /// App automation id of an automation clip (see [automationsProvider]);
  /// geometry in [ticks] like pattern clips.
  final int automation;
  bool get isAutomation => automation > 0;

  /// Canonical geometry of a pattern clip; [info] and [offsetFrames] are
  /// derived from it at the current BPM.
  final PatternTicks? ticks;

  /// Exact start tick of an audio clip under a tempo map (its real start frame
  /// is finer than the project-BPM grid); null = [info]'s startFrame decides.
  /// Read it with [ProjectState.startTick].
  final double? at;

  /// Interleaved (min, max) pairs, [peakBins] of them, over the whole buffer.
  final Float32List peaks;

  /// Source file, used to re-load the clip when a delete is undone.
  final String path;

  /// Frames of the buffer [offsetFrames] and the length are measured on. While
  /// a stretch job runs it is not yet the one the project tempo asks for.
  final int bufferFrames;

  /// Frames of the unstretched file at the engine's rate.
  final int sourceFrames;
  final int offsetFrames;
  final bool muted;
  final double gain;

  /// Parsed from the file name; 0 = unknown (never stretched).
  final double originalBpm;

  int get endFrame => info.startFrame + info.lengthFrames;

  /// [peaks] cropped to [offsetFrames, offsetFrames + length).
  Float32List get regionPeaks {
    final bins = peaks.length ~/ 2;
    if (bins == 0 || bufferFrames <= 0) return peaks;
    final b0 = (offsetFrames * bins ~/ bufferFrames).clamp(0, bins - 1);
    final b1 = ((offsetFrames + info.lengthFrames) * bins / bufferFrames).ceil().clamp(b0 + 1, bins);
    return Float32List.sublistView(peaks, b0 * 2, b1 * 2);
  }

  ClipModel copyWith(
          {ClipInfo? info,
          int? offsetFrames,
          bool? muted,
          double? gain,
          int? bufferFrames,
          int? sourceFrames,
          Float32List? peaks,
          String? path,
          PatternTicks? ticks,
          Object? at = _keep}) =>
      ClipModel(
        info: info ?? this.info,
        peaks: peaks ?? this.peaks,
        path: path ?? this.path,
        bufferFrames: bufferFrames ?? this.bufferFrames,
        sourceFrames: sourceFrames ?? this.sourceFrames,
        offsetFrames: offsetFrames ?? this.offsetFrames,
        muted: muted ?? this.muted,
        gain: gain ?? this.gain,
        originalBpm: originalBpm,
        pattern: pattern,
        automation: automation,
        ticks: ticks ?? this.ticks,
        at: identical(at, _keep) ? this.at : at as double?,
      );
}

class TrackModel {
  const TrackModel({
    required this.id,
    required this.name,
    required this.colorIndex,
    this.clips = const [],
    this.volume = 0.8,
    this.mute = false,
    this.solo = false,
    this.insert = 0,
    this.locked = false,
    this.group = 0,
    this.collapsed = false,
  });

  final int id;
  final String name;
  final int colorIndex;

  /// Locked tracks reject clip edits (they still play).
  final bool locked;

  /// Id of the group's parent track (0 = none); a [collapsed] parent hides
  /// its group's rows (their clips keep playing).
  final int group;
  final bool collapsed;

  /// Mixer insert it feeds (0 = Master).
  final int insert;
  final List<ClipModel> clips;
  final double volume;
  final bool mute;
  final bool solo;

  TrackModel copyWith(
          {String? name,
          List<ClipModel>? clips,
          double? volume,
          bool? mute,
          bool? solo,
          int? insert,
          int? colorIndex,
          bool? locked,
          int? group,
          bool? collapsed}) =>
      TrackModel(
        id: id,
        name: name ?? this.name,
        colorIndex: colorIndex ?? this.colorIndex,
        locked: locked ?? this.locked,
        group: group ?? this.group,
        collapsed: collapsed ?? this.collapsed,
        clips: clips ?? this.clips,
        volume: volume ?? this.volume,
        mute: mute ?? this.mute,
        solo: solo ?? this.solo,
        insert: insert ?? this.insert,
      );
}

const Object _keep = Object();

/// A loop region in exact song ticks.
typedef LoopTicks = ({double start, double end});

class ProjectModel {
  const ProjectModel({
    this.tracks = const [],
    this.bpm = 120,
    this.isPlaying = false,
    this.positionFrames = 0,
    this.importing = false,
    this.sampleRate = 48000,
    this.audioOk = true,
    this.metronome = false,
    this.masterVolume = 0.8,
    this.songMode = false,
    this.loopTicks,
    this.swing = 0,
    this.patternLength = 16,
    this.positionReal,
    this.tempoRevision = 0,
  });

  /// Bumped when the engine's tempo map changes: audio clips' width on the
  /// tick axis depends on it (see [ProjectState.clipEnd]).
  final int tempoRevision;

  /// Real engine frame of the playhead when a tempo map is active (the
  /// time readout); [positionFrames] is on the project-BPM grid.
  final int? positionReal;
  int get positionRealFrames => positionReal ?? positionFrames;

  final List<TrackModel> tracks;
  final double bpm;
  final bool isPlaying;
  final int positionFrames;
  final bool importing;
  final int sampleRate;

  /// False when the audio device failed to open; UI offers a retry.
  final bool audioOk;
  final bool metronome;
  final double masterVolume;

  /// PAT/SONG transport mode (false = PAT: the engine loops the pattern).
  final bool songMode;

  /// Loop region in frames, or null when looping is off.
  final LoopTicks? loopTicks;

  /// [loopTicks] in frames of the project-BPM grid.
  ({int start, int end})? get loop {
    final l = loopTicks;
    final fpt = sampleRate * 60 / bpm / kTicksPerBeatD;
    return l == null ? null : (start: (l.start * fpt).round(), end: (l.end * fpt).round());
  }

  /// Step-sequencer swing 0..1 (toolbar SWING knob).
  final double swing;

  /// Pattern length in steps.
  final int patternLength;

  ProjectModel copyWith({
    List<TrackModel>? tracks,
    double? bpm,
    bool? isPlaying,
    int? positionFrames,
    bool? importing,
    bool? audioOk,
    bool? metronome,
    double? masterVolume,
    bool? songMode,
    Object? loopTicks = _keep,
    double? swing,
    int? patternLength,
    int? positionReal,
    int? tempoRevision,
  }) =>
      ProjectModel(
        tracks: tracks ?? this.tracks,
        bpm: bpm ?? this.bpm,
        isPlaying: isPlaying ?? this.isPlaying,
        positionFrames: positionFrames ?? this.positionFrames,
        importing: importing ?? this.importing,
        sampleRate: sampleRate,
        audioOk: audioOk ?? this.audioOk,
        metronome: metronome ?? this.metronome,
        masterVolume: masterVolume ?? this.masterVolume,
        songMode: songMode ?? this.songMode,
        loopTicks: identical(loopTicks, _keep) ? this.loopTicks : loopTicks as LoopTicks?,
        swing: swing ?? this.swing,
        patternLength: patternLength ?? this.patternLength,
        tempoRevision: tempoRevision ?? this.tempoRevision,
        positionReal: positionFrames != null || positionReal != null ? positionReal : this.positionReal,
      );
}

/// The project was replaced, or the undo given up, while audio was loading:
/// nothing more of that step may run.
class LoadAbandoned implements Exception {
  const LoadAbandoned();
}

class ProjectState extends Notifier<ProjectModel> {
  EngineApi get _engine => ref.read(engineProvider);

  @override
  ProjectModel build() {
    final m = ProjectModel(audioOk: _engine.deviceOk, sampleRate: _engine.outputStatus.sampleRate);
    // The engine has its own default; make it match the PAT/SONG pill.
    _engine.setSongMode(m.songMode);
    final stretch = settingsProvider.select((s) => s.stretchSamplesToBpm);
    _engine.setStretchEnabled(ref.read(stretch));
    ref.listen(stretch, (_, on) {
      _engine.setStretchEnabled(on);
      syncClipRegions();
    });
    _stretchGen = _engine.stretchGeneration;
    _mapped = false;
    _sentMap = const [];
    _placed.clear();
    _held = 0;
    listenSelf((prev, next) {
      if (prev != null && identical(prev.tracks, next.tracks)) return;
      syncTempo();
      _placeClips();
    });
    // Creates the mixer now so the engine gets its insert defaults at startup.
    ref.read(mixerProvider);
    return m;
  }

  int _stretchGen = 0;

  /// Re-reads every clip's region/buffer length from the engine (they change
  /// when a time-stretched buffer is swapped in) so playlist widths follow.
  void syncClipRegions() {
    _stretchGen = _engine.stretchGeneration;
    var changed = false;
    ClipModel sync(ClipModel c) {
      if (c.ticks != null) return c;
      final r = _engine.clipRegion(c.info.id);
      if (r == null ||
          (r.offset == c.offsetFrames &&
              r.length == c.info.lengthFrames &&
              r.bufferFrames == c.bufferFrames)) {
        return c;
      }
      changed = true;
      return c.copyWith(
          offsetFrames: r.offset,
          bufferFrames: r.bufferFrames,
          info: c.info.copyWith(lengthFrames: r.length));
    }

    final tracks = [
      for (final t in state.tracks) t.copyWith(clips: [for (final c in t.clips) sync(c)]),
    ];
    if (changed) state = state.copyWith(tracks: tracks);
  }

  /// Re-reads the regions when a stretch landed since the last poll: call
  /// before computing a region to send.
  void pollStretch() {
    if (_engine.stretchGeneration != _stretchGen) syncClipRegions();
  }

  /// Picks a file and puts it on a new track at frame 0.
  /// Throws [MusianLoadException] if the engine cannot open it; state is
  /// unchanged in that case.
  Future<void> importAudio() async {
    final path = await ref.read(audioPickerProvider)();
    if (path == null) return;
    await addFile(path);
  }

  /// Adds [path] as a clip on a new lane (the next free one) at the playhead.
  Future<void> addFile(String path) async {
    state = state.copyWith(importing: true);
    try {
      // The engine has no remove_track: on failure the empty engine track is
      // simply never shown.
      final trackId = _takeTrack();
      final start = state.positionFrames;
      final info =
          (await _engine.loadClip(trackId, path, realFrame(start))).copyWith(startFrame: start);
      final peaks = _engine.peaks(info.id, peakBins);
      final bpm = bpmFromFileName(path);
      if (bpm != null) _engine.setOriginalBpm(info.id, isChannel: false, bpm: bpm);
      final r = _engine.clipRegion(info.id);
      final clip = ClipModel(
        info: r == null ? info : info.copyWith(lengthFrames: r.length),
        peaks: peaks,
        path: path,
        bufferFrames: r?.bufferFrames,
        sourceFrames: info.lengthFrames,
        offsetFrames: r?.offset ?? 0,
        originalBpm: bpm ?? 0,
      );
      final track = TrackModel(
        id: trackId,
        name: _baseName(path),
        colorIndex: state.tracks.length,
        clips: [clip],
      );
      _engine.setTrackVolume(trackId, track.volume);
      state = state.copyWith(tracks: [...state.tracks, track]);
    } finally {
      state = state.copyWith(importing: false);
    }
  }

  /// Adds [path] as a clip on lane [lane] (null: a new track) at [frame]
  /// (nominal), as one undo step. A new track is named after the file; the clip
  /// stays with its track whatever happens to the list meanwhile, and gets a new
  /// one if that is gone. Returns
  /// the clip id; -1 when the track is locked (a hint says so) or the project
  /// was replaced meanwhile. Throws [MusianLoadException].
  Future<int> addFileAt(String path, {int? lane, required int frame}) async {
    // The track, not its place: the list may change while the file loads. One
    // that is not there yet appears with the file (which may fail to load).
    final exists = lane != null && lane < state.tracks.length;
    final claim = exists ? null : _claim(lane);
    final target = claim?.track ?? state.tracks[lane!].id;

    bool locked() {
      if (!(trackById(target)?.locked ?? false)) return false;
      ref.read(hintProvider.notifier).show('Pista travada: destrave no menu da pista');
      return true;
    }

    if (locked()) return -1;
    final gen = generation;
    final start = math.max(0, frame);
    state = state.copyWith(importing: true);
    final ClipInfo info;
    final bool fresh;
    final int trackId;
    try {
      info = await _engine.loadClip(target, path, realFrame(start));
      if (!ref.mounted || gen != generation || locked()) {
        _engine.removeClip(info.id);
        return -1;
      }
      fresh = trackById(target) == null;
      if (!fresh) {
        trackId = target;
      } else if (claim?.lane case final l? when l >= state.tracks.length) {
        trackId = ensureTrack(l);
      } else {
        trackId = _makeTrack(claim?.track);
      }
    } finally {
      if (claim != null) _release(claim);
      if (ref.mounted) state = state.copyWith(importing: false);
    }
    if (trackId != target) _moveFrames(info.id, trackId, start);
    final bpm = bpmFromFileName(path);
    if (bpm != null) _engine.setOriginalBpm(info.id, isChannel: false, bpm: bpm);
    final r = _engine.clipRegion(info.id);
    _insertClip(ClipModel(
      info: ClipInfo(
          id: info.id, trackId: trackId, startFrame: start, lengthFrames: r?.length ?? info.lengthFrames),
      peaks: _engine.peaks(info.id, peakBins),
      path: path,
      bufferFrames: r?.bufferFrames,
      sourceFrames: info.lengthFrames,
      offsetFrames: r?.offset ?? 0,
      originalBpm: bpm ?? 0,
    ));
    final named = fresh ? (trackId, trackById(trackId)!.name, _baseName(path)) : null;
    if (named != null) renameTrack(trackId, named.$3);
    await ref.read(historyProvider.notifier).runLater(_AddFileCommand(info.id, named));
    return info.id;
  }

  /// Loads a recorded take and places it on the first unlocked track that is
  /// free over its span (a hint says when a locked one was skipped), at [RecordTake.startFrame], played from [RecordTake.offsetFrames]
  /// into the file. Never time-stretched. Returns the clip id, or -1.
  Future<int> placeTake(RecordTake t) async {
    final ClipInfo info;
    try {
      info = await _engine.loadClip(ensureTrack(0), t.path, t.startFrame);
    } on MusianLoadException {
      return -1;
    }
    final buf = _engine.clipRegion(info.id)?.bufferFrames ?? info.lengthFrames;
    if (buf <= 0) {
      _engine.removeClip(info.id);
      return -1;
    }
    final off = t.offsetFrames.clamp(0, buf - 1);
    final len = buf - off;
    if (off > 0) _regionFrames(info.id, off, len);
    final start = nominalFrame(t.startFrame), end = nominalFrame(t.startFrame + len);
    var lane = 0, skipped = false;
    for (; lane < state.tracks.length; lane++) {
      if (state.tracks[lane].clips.any((c) => c.info.startFrame < end && clipEnd(c) > start)) continue;
      if (!state.tracks[lane].locked) break;
      skipped = true;
    }
    if (skipped) {
      ref.read(hintProvider.notifier).show('Pista travada: gravação colocada na próxima pista livre');
    }
    final trackId = ensureTrack(lane);
    if (trackId != info.trackId) _moveFrames(info.id, trackId, start);
    final clip = ClipModel(
      info: ClipInfo(id: info.id, trackId: trackId, startFrame: start, lengthFrames: len),
      peaks: _engine.peaks(info.id, peakBins),
      path: t.path,
      bufferFrames: buf,
      offsetFrames: off,
      at: _mapped ? _engine.frameToTick(t.startFrame) : null,
    );
    _insertClip(clip);
    return info.id;
  }

  // ---- tempo map (plan 22) ----
  bool _mapped = false;
  List<TempoPoint> _sentMap = const [];
  final Map<int, (int, double, double)> _placed = {};

  /// A tempo automation drives the song tempo.
  bool get tempoMapped => _mapped;

  double get _fpt => state.sampleRate * 60 / state.bpm / kTicksPerBeatD;

  /// Real engine frame of [nominal] (a frame on the project-BPM grid).
  int realFrame(int nominal) => _mapped ? _engine.tickToFrame(nominal / _fpt) : nominal;

  /// Exact song tick of the grid frame [nominal].
  double tickAt(int nominal) => nominal / _fpt;

  /// Project-BPM grid frame of [tick].
  int frameAt(double tick) => _gridFrame(tick);

  /// Song tick the engine plays now.
  double get playedTick => ticksFrom(0, _engine.position);

  /// Ticks the song advances in [frames] real frames from the real [frame].
  double ticksFrom(int frame, int frames) =>
      _mapped ? _engine.frameToTick(frame + frames) - _engine.frameToTick(frame) : frames / _fpt;

  /// Exact song tick of [c]'s start.
  double startTick(ClipModel c) {
    if (c.ticks case final t?) return t.start.toDouble();
    final a = c.at;
    // A project BPM change without a map keeps frames: the tick is then stale.
    return a != null && (a * _fpt - c.info.startFrame).abs() <= 1 ? a : tickAt(c.info.startFrame);
  }

  /// Exact song tick of [c]'s end.
  double endTick(ClipModel c) {
    if (c.ticks case final t?) return (t.start + t.length).toDouble();
    return _mapped ? _engine.frameToTick(realStart(c) + c.info.lengthFrames) : tickAt(c.endFrame);
  }

  /// Real engine frame of [c]'s start.
  int realStart(ClipModel c) => _mapped ? _engine.tickToFrame(startTick(c)) : c.info.startFrame;

  /// Real engine frame of song tick [tick].
  int realOfTick(int tick) => _mapped ? _engine.tickToFrame(tick.toDouble()) : tickFrames(tick);

  /// Exact tick of the whole engine frame that song tick [tick] plays at.
  double wholeFrameTick(int tick) => _mapped ? _engine.frameToTick(realOfTick(tick)) : tick.toDouble();

  int _gridFrame(double tick) => math.max(0, (tick * _fpt).round());

  /// Project-BPM grid frame of the real engine frame [real].
  int nominalFrame(int real) => _mapped ? (_engine.frameToTick(real) * _fpt).round() : real;

  /// End of [c] on the project-BPM grid. An audio clip's length is real
  /// frames, so under a tempo map its width depends on the local tempo.
  int clipEnd(ClipModel c) => !_mapped || c.ticks != null
      ? c.endFrame
      : nominalFrame(realStart(c) + c.info.lengthFrames);

  /// Real frames between two project-BPM grid frames.
  int realSpan(int from, int to) => _mapped ? realFrame(to) - realFrame(from) : to - from;

  /// Factor from [c]'s region to the one project files store: frames of the
  /// file stretched to the project BPM. Taken from the buffer the region was
  /// measured on, never from a tempo: that buffer lags while a stretch job runs.
  double projectBpmScale(ClipModel c) {
    if (c.originalBpm <= 0 || c.bufferFrames <= 0) return 1;
    final factor = ref.read(settingsProvider).stretchSamplesToBpm ? c.originalBpm / state.bpm : 1.0;
    // The exact inverse of [loadFrom]'s factor: no snapping to 1, or a clip
    // whose buffer is a fraction of a frame off shrinks at every save.
    return c.sourceFrames * factor / c.bufferFrames;
  }

  int _held = 0;

  /// While held (one history step), tempo changes wait: one publish per edit.
  void holdTempo() => _held++;
  void releaseTempo() {
    if (_held > 0) _held--;
    syncTempo();
  }

  /// Publishes the tempo map of the tempo automation clips when it changed.
  void syncTempo() {
    if (_held > 0) return;
    final autos = ref.read(automationsProvider);
    final map = autos.any((a) => a.target.kind == kAutoTempo)
        ? tempoMapOf(autos, allClips, state.bpm)
        : const <TempoPoint>[];
    if (_sameMap(map, _sentMap)) return;
    if (!_engine.setTempoMap(map)) return;
    _sentMap = map;
    final was = _mapped;
    _mapped = map.isNotEmpty;
    if (was != _mapped) {
      _placed.clear();
      _placeClips();
      if (!_mapped) _engine.setLoopRegion(0, 0);
      if (state.loopTicks case final l?) _sendLoop(l);
    }
    // The clips and the grid moved under the playhead.
    final real = _engine.position;
    state = state.copyWith(
        tempoRevision: state.tempoRevision + 1,
        positionFrames: nominalFrame(real),
        positionReal: _mapped ? real : null);
    syncClipRegions(); // stretched clips follow the tempo at their start
  }

  static bool _sameMap(List<TempoPoint> a, List<TempoPoint> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Under a tempo map every clip is placed by ticks (pattern / automation
  /// clips by their ticks, audio clips at the project-BPM tick of their start).
  void _placeClips() {
    if (!_mapped) return;
    final live = <int>{};
    var stretched = false;
    for (final t in state.tracks) {
      for (final c in t.clips) {
        final id = c.info.id;
        live.add(id);
        final tk = c.ticks;
        final at = (
          t.id,
          startTick(c),
          tk?.length.toDouble() ?? 0.0,
        );
        if (_placed[id] == at) continue;
        if (_engine.placeClipTicks(id, at.$1, at.$2, at.$3)) _placed[id] = at;
        stretched |= c.originalBpm > 0;
      }
    }
    _placed.removeWhere((id, _) => !live.contains(id));
    // A placed clip can play another stretched buffer (tempo at its start).
    if (stretched || _engine.stretchGeneration != _stretchGen) syncClipRegions();
  }

  // Under a tempo map [_placeClips] places the clip once, by ticks, as soon as
  // the tracks change: a frame call here would publish a wrong position first.
  void _moveFrames(int id, int trackId, int start) {
    if (!_mapped) _engine.moveClip(id, trackId, start);
  }

  /// [length] in real frames.
  bool _regionFrames(int id, int offset, int length) => _engine.setClipRegion(id, offset, length);

  /// Real (start, length) of a tick clip.
  (int, int) _realTicks(PatternTicks t) {
    if (!_mapped) return (tickFrames(t.start), _lenFrames(t));
    final s = _engine.tickToFrame(t.start.toDouble());
    return (s, math.max(1, _engine.tickToFrame((t.start + t.length).toDouble()) - s));
  }

  bool _sendLoop(LoopTicks l) => _mapped
      ? _engine.setLoopRegion(l.start.round(), l.end.round())
      : _engine.setLoop(_gridFrame(l.start), _gridFrame(l.end), true);

  /// Asked before Play begins; true keeps it from beginning.
  bool Function()? holdPlay;

  /// Called by Stop.
  void Function()? onStop;

  /// Tracks as they are now (for commands).
  List<TrackModel> get tracks => state.tracks;

  void togglePlay() {
    if (!state.isPlaying && (holdPlay?.call() ?? false)) return;
    if (state.isPlaying) {
      _engine.stop();
    } else if (!_engine.play()) {
      ref.read(hintProvider.notifier).show(kStillWritingHint, duration: const Duration(seconds: 8));
      return;
    }
    final real = _engine.position;
    state = state.copyWith(
        isPlaying: !state.isPlaying, positionFrames: nominalFrame(real), positionReal: _mapped ? real : null);
  }

  /// Stops and keeps the playhead where it was.
  void pause() {
    if (!state.isPlaying) return;
    final at = _engine.position;
    _engine.pause();
    state = state.copyWith(isPlaying: false, positionFrames: nominalFrame(at), positionReal: _mapped ? at : null);
  }

  /// Stops and returns the playhead to the start.
  void stopToStart() {
    onStop?.call();
    _engine.stop();
    _engine.seek(0);
    state = state.copyWith(isPlaying: false, positionFrames: 0);
  }

  /// Moves the playhead (also while playing).
  void seek(int frame) {
    if (frame < 0) frame = 0;
    final real = realFrame(frame);
    if (!_engine.seek(real)) return;
    state = state.copyWith(positionFrames: frame, positionReal: _mapped ? real : null);
  }

  void toggleMetronome() {
    final on = !state.metronome;
    _engine.setMetronome(on);
    state = state.copyWith(metronome: on);
  }

  void setMasterVolume(double v) {
    if (!v.isFinite) return;
    final c = v.clamp(0.0, 1.0);
    _engine.setMasterVolume(c);
    state = state.copyWith(masterVolume: c);
  }

  /// The toolbar's VOL and SWING, turned by the user.
  void turnMasterVolume(double v) => _turn(const AutoTarget(kAutoMasterVolume), () => state.masterVolume, setMasterVolume, v);
  void turnSwing(double v) => _turn(#swing, () => state.swing, setSwing, v);

  void _turn(Object id, double Function() read, void Function(double) set, double v) {
    final before = read();
    set(v);
    if (read() == before) return;
    ref.read(historyProvider.notifier).turned(ControlPart(id, before: before, read: read, write: (x) {
      set(x as double);
      return true;
    }));
  }

  void toggleSongMode() {
    final song = !state.songMode;
    _engine.setSongMode(song);
    state = state.copyWith(songMode: song);
  }

  LoopTicks? get loopTicks => state.loopTicks;

  /// Bumped when the user sets or clears the loop by hand: undo and redo of
  /// an earlier edit then leave the loop alone.
  int get loopRevision => _loopRevision;
  int _loopRevision = 0;

  /// The user's loop, from grid frames (a frame a whole tick rounds to means
  /// that tick). Returns false when the engine rejects the region.
  bool setLoop(int start, int end) {
    double tick(int frame) => tickFrames(ticksOf(frame)) == frame ? ticksOf(frame).toDouble() : tickAt(frame);
    if (!applyLoop((start: tick(start), end: tick(end)))) return false;
    _loopRevision++;
    return true;
  }

  /// The user clears the loop.
  void clearLoop() {
    applyLoop(null);
    _loopRevision++;
  }

  /// Sets or clears the loop for a command or the loop markers.
  bool applyLoop(LoopTicks? l) {
    if (l != null) {
      if (!_sendLoop(l)) return false;
    } else {
      if (_mapped) _engine.setLoopRegion(0, 0);
      _engine.setLoop(0, 1, false);
    }
    state = state.copyWith(loopTicks: l);
    return true;
  }

  void setSwing(double v) {
    if (!v.isFinite) return;
    final x = v.clamp(0.0, 1.0);
    _engine.setSwing(x);
    state = state.copyWith(swing: x);
  }

  /// Length of the current pattern (see [Patterns.applyLength]).
  bool setPatternLength(int steps) {
    final pats = ref.read(patternsProvider.notifier);
    if (!pats.applyLength(pats.currentId, steps)) return false;
    state = state.copyWith(patternLength: steps);
    return true;
  }

  /// Frames of [steps] sixteenth steps at the current BPM.
  int stepFrames(int steps) => tickFrames(steps * kPatternStepTicks);

  /// Frames of [ticks] (PPQ 96) at the current BPM.
  int tickFrames(int ticks) => (ticks * state.sampleRate * 60 / state.bpm / 96).round();

  /// Ticks (PPQ 96) nearest to [frames] at the current BPM.
  int ticksOf(int frames) => (frames * state.bpm * 96 / 60 / state.sampleRate).round();

  PatternTicks ticksOfRegion(int start, int offset, int length) =>
      (start: ticksOf(start), offset: ticksOf(offset), length: math.max(1, ticksOf(length)));

  /// Makes sure lane [lane] has a track (lanes past the last are placeholders
  /// "Track N"); returns its id.
  int ensureTrack(int lane) {
    while (state.tracks.length <= lane) {
      _makeTrack(_claims.where((x) => x.lane == state.tracks.length).firstOrNull?.track);
    }
    return state.tracks[lane].id;
  }

  /// Adds a track at the end: [claimed], or any free one of the engine.
  int _makeTrack([int? claimed]) {
    final n = state.tracks.length;
    final tid = claimed ?? _takeTrack();
    final t = TrackModel(id: tid, name: 'Track ${n + 1}', colorIndex: n);
    _engine.setTrackVolume(tid, t.volume);
    state = state.copyWith(tracks: [...state.tracks, t]);
    return tid;
  }

  /// Tracks that files being loaded will bring, not in the project yet.
  final List<_TrackClaim> _claims = [];

  /// The track for a file on the empty [lane] (shared by the files dropped
  /// there), or for one that asks for a track of its own (null).
  _TrackClaim _claim(int? lane) {
    var x = lane == null ? null : _claims.where((x) => x.lane == lane).firstOrNull;
    if (x == null) _claims.add(x = _TrackClaim(lane, _takeTrack()));
    return x..users += 1;
  }

  /// The last file is in or failed: a track that never appeared is free again.
  void _release(_TrackClaim x) {
    if (--x.users > 0) return;
    _claims.remove(x);
    if (ref.mounted && trackById(x.track) == null && !_spare.contains(x.track)) _spare.insert(0, x.track);
  }

  ClipModel _patternModel(int id, int trackId, int pattern, PatternTicks t, bool muted,
          {int automation = 0}) =>
      ClipModel(
        info: ClipInfo(
            id: id, trackId: trackId, startFrame: tickFrames(t.start), lengthFrames: _lenFrames(t)),
        peaks: Float32List(0),
        offsetFrames: tickFrames(t.offset),
        muted: muted,
        pattern: pattern,
        automation: automation,
        ticks: t,
      );

  int _lenFrames(PatternTicks t) => math.max(1, tickFrames(t.length));

  /// Adds a clip of app pattern [pattern] (engine id [enginePattern]) at [t]
  /// (ticks); its id, or -1.
  int addPatternClip(int trackId, int pattern, int enginePattern, PatternTicks t, {bool muted = false}) {
    if (!state.tracks.any((x) => x.id == trackId) || t.start < 0 || t.offset < 0 || t.length < 1) {
      return -1;
    }
    final (start, len) = _realTicks(t);
    final id = _engine.addPatternClip(trackId, enginePattern, start, len, tickFrames(t.offset));
    if (id < 0) return -1;
    if (muted) _engine.setClipMute(id, true);
    _insertClip(_patternModel(id, trackId, pattern, t, muted));
    return id;
  }

  /// Adds a clip of app automation [automation] (engine id [engineAuto]) at
  /// [t] (ticks); its id, or -1.
  int addAutomationClip(int trackId, int automation, int engineAuto, PatternTicks t,
      {bool muted = false}) {
    if (!state.tracks.any((x) => x.id == trackId) || t.start < 0 || t.offset < 0 || t.length < 1) {
      return -1;
    }
    final (start, len) = _realTicks(t);
    final id = _engine.addAutomationClip(trackId, engineAuto, start, len, tickFrames(t.offset));
    if (id < 0) return -1;
    if (muted) _engine.setClipMute(id, true);
    _insertClip(_patternModel(id, trackId, 0, t, muted, automation: automation));
    return id;
  }

  /// Re-adds a tick clip like [c] (pattern or automation) at [t]; id or -1.
  int _addTicked(ClipModel c, int trackId, PatternTicks t, {required bool muted}) {
    if (c.isAutomation) {
      final e = ref.read(automationsProvider.notifier).engineIdOrNull(c.automation);
      return e == null ? -1 : addAutomationClip(trackId, c.automation, e, t, muted: muted);
    }
    final e = ref.read(patternsProvider.notifier).engineIdOrNull(c.pattern);
    return e == null ? -1 : addPatternClip(trackId, c.pattern, e, t, muted: muted);
  }

  /// Clips of app automation [automation].
  List<ClipModel> automationClips(int automation) => [
        for (final t in state.tracks)
          for (final c in t.clips)
            if (c.automation == automation) c,
      ];

  /// Drops the models of [automation]'s clips (the engine removes them with
  /// the automation); returns them.
  List<ClipModel> dropAutomationClips(int automation) {
    final gone = automationClips(automation);
    if (gone.isEmpty) return gone;
    state = state.copyWith(tracks: [
      for (final t in state.tracks)
        t.copyWith(clips: [for (final c in t.clips) if (c.automation != automation) c]),
    ]);
    return gone;
  }

  /// Moves/resizes pattern clip [clipId] to [t] (ticks) on [trackId].
  bool setPatternTicks(int clipId, PatternTicks t, {int? trackId}) {
    final c = clipById(clipId);
    if (c == null || c.ticks == null || t.start < 0 || t.offset < 0 || t.length < 1) return false;
    final track = trackId ?? c.info.trackId;
    if (!state.tracks.any((x) => x.id == track)) return false;
    if (!_mapped) _regionFrames(clipId, tickFrames(t.offset), _lenFrames(t));
    _moveFrames(clipId, track, tickFrames(t.start));
    final m = _patternModel(clipId, track, c.pattern, t, c.muted, automation: c.automation);
    state = state.copyWith(tracks: [
      for (final x in state.tracks)
        x.copyWith(clips: [
          for (final y in x.clips)
            if (y.info.id != clipId) y,
          if (x.id == track) m,
        ]),
    ]);
    // Placed by ticks above (start, length, track); only a slip or a left trim
    // needs the region call.
    if (_mapped && m.offsetFrames != c.offsetFrames) {
      _regionFrames(clipId, m.offsetFrames, _realTicks(t).$2);
    }
    return true;
  }

  /// Clips of app pattern [pattern].
  List<ClipModel> patternClips(int pattern) => [
        for (final t in state.tracks)
          for (final c in t.clips)
            if (c.pattern == pattern) c,
      ];

  /// Drops the models of [pattern]'s clips (the engine removes them with the
  /// pattern); returns them.
  List<ClipModel> dropPatternClips(int pattern) {
    final gone = patternClips(pattern);
    if (gone.isEmpty) return gone;
    state = state.copyWith(tracks: [
      for (final t in state.tracks)
        t.copyWith(clips: [for (final c in t.clips) if (c.pattern != pattern) c]),
    ]);
    return gone;
  }

  /// Re-creates pattern clip [clipId] (same place) on app pattern [pattern];
  /// returns the new id (aliased from the old one) or -1.
  int setClipPattern(int clipId, int pattern, int enginePattern) {
    final c = clipById(clipId);
    if (c == null || !c.isPattern) return -1;
    final t = c.ticks!;
    final (start, len) = _realTicks(t);
    final id = _engine.addPatternClip(c.info.trackId, enginePattern, start, len, tickFrames(t.offset));
    if (id < 0) return -1;
    if (c.muted) _engine.setClipMute(id, true);
    _engine.removeClip(clipId);
    final m = _patternModel(id, c.info.trackId, pattern, t, c.muted);
    state = state.copyWith(tracks: [
      for (final x in state.tracks)
        x.copyWith(clips: [for (final y in x.clips) y.info.id == clipId ? m : y]),
    ]);
    alias(clipId, id);
    return id;
  }

  /// Pattern clips live in ticks: after a BPM change every region is
  /// re-derived (and re-sent) from them, so they stay on their bars. Under a
  /// tempo map audio clips keep their song position too ([start]: ticks before
  /// the change); the engine holds the ticks, so only offsets are re-sent.
  void _resendClips(Map<int, double> start) {
    ClipModel redo(ClipModel c) {
      if (c.ticks == null) {
        final at = start[c.info.id];
        return at == null ? c : c.copyWith(at: at, info: c.info.copyWith(startFrame: _gridFrame(at)));
      }
      final m = _patternModel(c.info.id, c.info.trackId, c.pattern, c.ticks!, c.muted,
          automation: c.automation);
      if (!_mapped) {
        _regionFrames(c.info.id, m.offsetFrames, m.info.lengthFrames);
        _moveFrames(c.info.id, c.info.trackId, m.info.startFrame);
      } else if (m.offsetFrames != c.offsetFrames) {
        _regionFrames(c.info.id, m.offsetFrames, _realTicks(c.ticks!).$2);
      }
      return m;
    }

    state = state.copyWith(tracks: [
      for (final t in state.tracks) t.copyWith(clips: [for (final c in t.clips) redo(c)]),
    ]);
  }

  // The engine has no remove_track: lanes emptied by [reset] are reused.
  final List<int> _spare = [];
  int _takeTrack() => _spare.isNotEmpty ? _spare.removeAt(0) : _engine.addTrack();

  /// Bumped by [reset] (New/Open): async work for the old project checks it.
  int generation = 0;

  /// Changes when the loads of an undo or redo in progress must be dropped.
  int get loadEpoch => _loadEpoch;
  int _loadEpoch = 0;
  void abandonLoads() => _loadEpoch++;

  /// Goes up with every load of an undo or redo: it is not stuck.
  int loadsDone = 0;

  /// Empties the playlist and restores transport defaults. Old engine tracks
  /// become silent, neutral, unrouted spare lanes, reused by later adds.

  void reset() {
    generation++;
    abandonLoads();
    if (state.isPlaying) _engine.stop();
    _engine.seek(0);
    for (final t in state.tracks) {
      for (final c in t.clips) {
        _engine.removeClip(c.info.id);
      }
      if (t.mute) _engine.setTrackMute(t.id, false);
      if (t.solo) _engine.setTrackSolo(t.id, false);
      if (t.insert != 0) _engine.routeTrack(t.id, 0);
      _engine.setTrackVolume(t.id, const TrackModel(id: 0, name: '', colorIndex: 0).volume);
      _spare.add(t.id);
    }
    _claims.clear();
    _alias.clear();
    ref.read(playlistViewProvider.notifier).clearTracks(); // lanes are reused
    const d = ProjectModel();
    _engine.setLoop(0, 1, false);
    _engine.setBpm(d.bpm);
    _engine.setSwing(d.swing);
    _engine.setPatternLength(d.patternLength);
    _engine.setSongMode(d.songMode);
    _engine.setMetronome(d.metronome);
    _engine.setMasterVolume(d.masterVolume);
    state = ProjectModel(audioOk: state.audioOk, sampleRate: state.sampleRate);
  }

  /// Replays [doc]'s transport settings and playlist into the engine (call
  /// after [reset]). [samples] maps sample keys to files on disk. Returns the
  /// file names of clips that could not be loaded (skipped).
  Future<List<String>> loadFrom(ProjectDocument doc, Map<String, String> samples) async {
    _engine.setBpm(doc.bpm);
    _engine.setSwing(doc.swing);
    _engine.setPatternLength(doc.patternLength);
    _engine.setSongMode(doc.songMode);
    _engine.setMetronome(doc.metronome);
    _engine.setMasterVolume(doc.masterVolume);
    _engine.setStretchEnabled(doc.stretch);
    state = state.copyWith(
      bpm: doc.bpm,
      swing: doc.swing,
      patternLength: doc.patternLength,
      songMode: doc.songMode,
      metronome: doc.metronome,
      masterVolume: doc.masterVolume,
    );
    // Frames were saved at doc.sampleRate on the buffer playing then.
    final rate = doc.sampleRate > 0 ? state.sampleRate / doc.sampleRate : 1.0;
    final failed = <String>[];
    final docIds = <int, int>{};
    // State is updated as engine objects are made, so a throw part-way
    // leaves nothing [reset] cannot clean up.
    for (final td in doc.tracks) {
      final tid = _takeTrack();
      state = state.copyWith(tracks: [
        ...state.tracks,
        TrackModel(
          id: tid,
          name: td.name,
          colorIndex: td.colorIndex,
          volume: td.volume,
          mute: td.mute,
          solo: td.solo,
          insert: td.insert,
          locked: td.locked,
          group: td.group,
          collapsed: td.collapsed,
        ),
      ]);
      docIds[td.id] = tid;
      _engine.setTrackVolume(tid, td.volume);
      if (td.mute) _engine.setTrackMute(tid, true);
      if (td.solo) _engine.setTrackSolo(tid, true);
      _engine.routeTrack(tid, td.insert);
      for (final cd in td.clips) {
        if (cd.isPattern || cd.isAutomation) continue; // see [loadPatternClips]
        final path = samples[cd.sample];
        if (path == null) continue;
        final ClipInfo info;
        try {
          info = await _engine.loadClip(tid, path, (cd.start * rate).round());
        } on MusianLoadException {
          failed.add(path.split(RegExp(r'[\\/]')).last);
          continue;
        }
        try {
          if (cd.originalBpm > 0) {
            _engine.setOriginalBpm(info.id, isChannel: false, bpm: cd.originalBpm);
          }
          final raw = info.lengthFrames;
          final buf = _engine.clipRegion(info.id)?.bufferFrames ?? raw;
          final savedFactor = doc.stretch && cd.originalBpm > 0 ? cd.originalBpm / doc.bpm : 1.0;
          final k = buf / (raw * savedFactor);
          final off = (cd.offset * rate * k).round().clamp(0, buf - 1);
          final len = (cd.length * rate * k).round().clamp(1, buf - off);
          _regionFrames(info.id, off, len);
          _engine.setClipGain(info.id, cd.gain);
          _engine.setClipMute(info.id, cd.muted);
          final r = _engine.clipRegion(info.id);
          _insertClip(ClipModel(
            info: info.copyWith(lengthFrames: r?.length ?? len),
            peaks: _engine.peaks(info.id, peakBins),
            path: path,
            bufferFrames: r?.bufferFrames ?? buf,
            sourceFrames: raw,
            offsetFrames: r?.offset ?? off,
            muted: cd.muted,
            gain: cd.gain,
            originalBpm: cd.originalBpm,
            at: cd.at,
          ));
        } catch (_) {
          _engine.removeClip(info.id);
          rethrow;
        }
      }
    }
    // Group parents were saved by their document track id.
    state = state.copyWith(tracks: [
      for (final t in state.tracks) t.group == 0 ? t : t.copyWith(group: docIds[t.group] ?? 0),
    ]);
    return failed;
  }

  /// Adds [doc]'s pattern clips (after [loadFrom] and the patterns load).
  void loadPatternClips(ProjectDocument doc) {
    final pats = ref.read(patternsProvider.notifier);
    for (var i = 0; i < doc.tracks.length && i < state.tracks.length; i++) {
      for (final cd in doc.tracks[i].clips) {
        if (cd.isAutomation) {
          final e = ref.read(automationsProvider.notifier).engineIdOrNull(cd.automation);
          if (e == null) continue;
          addAutomationClip(state.tracks[i].id, cd.automation, e,
              (start: cd.start, length: cd.length, offset: cd.offset),
              muted: cd.muted);
          continue;
        }
        if (!cd.isPattern) continue;
        final e = pats.engineIdOrNull(cd.pattern);
        if (e == null) continue;
        addPatternClip(state.tracks[i].id, cd.pattern, e,
            (start: cd.start, length: cd.length, offset: cd.offset),
            muted: cd.muted);
      }
    }
  }

  /// Returns false (and keeps the current BPM) when the engine rejects it.
  bool setBpm(double bpm) {
    final from = state.bpm;
    if (!_engine.setBpm(bpm)) return false;
    final starts = {
      if (_mapped)
        for (final c in allClips)
          if (c.ticks == null) c.info.id: startTick(c),
    };
    state = state.copyWith(bpm: bpm);
    if (from != bpm) {
      _resendClips(starts);
      if (_mapped) {
        // The engine keeps the region and the playhead; only the grid changed.
        final real = _engine.position;
        state = state.copyWith(positionFrames: nominalFrame(real), positionReal: real);
      } else if (state.loopTicks case final l?) {
        _sendLoop(l);
      }
    }
    syncClipRegions(); // cached stretches are swapped in at once
    return true;
  }

  /// [setBpm] as an undo step (Configurações > Projeto).
  bool setBpmUndoable(double bpm) =>
      bpm != state.bpm && ref.read(historyProvider.notifier).run(SetBpmCommand(state.bpm, bpm));

  /// [at]: exact start tick of an audio clip, used under a tempo map.
  void moveClip(int clipId, int trackId, int startFrame, {double? at}) {
    if (!_mapped) at = null;
    if (at != null) startFrame = _gridFrame(at);
    if (startFrame < 0) startFrame = 0;
    final pc = clipById(clipId);
    if (pc != null && pc.ticks != null) {
      final t = pc.ticks!;
      setPatternTicks(clipId, (start: ticksOf(startFrame), length: t.length, offset: t.offset),
          trackId: trackId);
      return;
    }
    ClipModel? moving;
    for (final t in state.tracks) {
      for (final c in t.clips) {
        if (c.info.id == clipId) moving = c;
      }
    }
    if (moving == null || !state.tracks.any((t) => t.id == trackId)) return;
    _moveFrames(clipId, trackId, startFrame);
    final moved = moving.copyWith(at: at, info: moving.info.copyWith(trackId: trackId, startFrame: startFrame));
    state = state.copyWith(tracks: [
      for (final t in state.tracks)
        t.copyWith(clips: [
          for (final c in t.clips)
            if (c.info.id != clipId) c,
          if (t.id == trackId) moved,
        ]),
    ]);
  }

  ClipModel? clipById(int clipId) {
    for (final t in state.tracks) {
      for (final c in t.clips) {
        if (c.info.id == clipId) return c;
      }
    }
    return null;
  }

  // Clips re-created by undo/redo get new engine ids; history commands keep
  // the original ids and resolve them through this alias chain.
  final Map<int, int> _alias = {};

  int resolve(int id) {
    var r = id;
    for (var i = 0; i < 1000 && _alias.containsKey(r); i++) {
      r = _alias[r]!;
    }
    return r;
  }

  void alias(int from, int to) {
    if (from != to) _alias[from] = to;
  }

  void _replaceClip(ClipModel m) => state = state.copyWith(tracks: [
        for (final t in state.tracks)
          t.copyWith(clips: [for (final c in t.clips) c.info.id == m.info.id ? m : c]),
      ]);

  void _insertClip(ClipModel m) => _updateTrack(
      m.info.trackId, (t) => t.copyWith(clips: [...t.clips, m]));

  /// Changes start/offset/length; false (nothing changed) if the region is
  /// outside the buffer, shorter than 1 frame, or the start is negative.
  /// [measuredOn]: buffer length [newOffset]/[newLength] were taken on (undo
  /// data); when a stretch swap changed it since, they are rescaled.
  /// [at]: the exact start tick of an audio clip, used under a tempo map.
  bool trimClip(int clipId,
      {int? newStart, int? newOffset, int? newLength, int? measuredOn, double? at}) {
    pollStretch();
    final c = clipById(clipId);
    if (c == null) return false;
    if (c.ticks != null) {
      final t = c.ticks!;
      return setPatternTicks(clipId, (
        start: newStart == null ? t.start : ticksOf(newStart),
        offset: newOffset == null ? t.offset : ticksOf(newOffset),
        length: newLength == null ? t.length : math.max(1, ticksOf(newLength)),
      ));
    }
    if (!_mapped) at = null;
    final start = at != null ? _gridFrame(at) : newStart ?? c.info.startFrame;
    var off = newOffset ?? c.offsetFrames;
    var len = newLength ?? c.info.lengthFrames;
    if (measuredOn != null && measuredOn > 0 && measuredOn != c.bufferFrames) {
      final k = c.bufferFrames / measuredOn;
      if (newOffset != null) off = (newOffset * k).round().clamp(0, c.bufferFrames - 1);
      if (newLength != null) len = (newLength * k).round().clamp(1, c.bufferFrames - off);
    }
    if (start < 0 || off < 0 || len < 1 || off + len > c.bufferFrames) return false;
    if (off != c.offsetFrames || len != c.info.lengthFrames) {
      if (!_regionFrames(clipId, off, len)) return false;
    }
    if (start != c.info.startFrame) _moveFrames(clipId, c.info.trackId, start);
    _replaceClip(c.copyWith(
        at: at ?? (start == c.info.startFrame ? c.at : null),
        info: c.info.copyWith(startFrame: start, lengthFrames: len),
        offsetFrames: off));
    return true;
  }

  /// Creates an engine clip sharing [src]'s buffer with [m]'s region/gain/mute.
  ClipModel? _cloneAs(int srcId, ClipModel m, int trackId, int start, {double? at}) {
    final id = _engine.duplicateClip(srcId, trackId, at == null ? realFrame(start) : _engine.tickToFrame(at));
    if (id < 0) return null;
    return _applyProps(id, _fitted(id, m), trackId, start, at: at);
  }

  /// [m] with its region (frames of its own buffer) mapped onto the buffer
  /// engine clip [id] plays now.
  ClipModel _fitted(int id, ClipModel m) {
    final buf = _engine.clipRegion(id)?.bufferFrames ?? m.bufferFrames;
    if (buf == m.bufferFrames || buf <= 0 || m.bufferFrames <= 0) return m;
    final k = buf / m.bufferFrames;
    final off = (m.offsetFrames * k).round().clamp(0, buf - 1);
    final len = (m.info.lengthFrames * k).round().clamp(1, buf - off);
    return m.copyWith(offsetFrames: off, bufferFrames: buf, info: m.info.copyWith(lengthFrames: len));
  }

  ClipModel _applyProps(int id, ClipModel m, int trackId, int start, {double? at}) {
    _regionFrames(id, m.offsetFrames, m.info.lengthFrames);
    _engine.setClipGain(id, m.gain);
    _engine.setClipMute(id, m.muted);
    return m.copyWith(at: at, info: m.info.copyWith(id: id, trackId: trackId, startFrame: start));
  }

  /// Splits at [atFrame] (strictly inside the clip). Returns the new
  /// (right-hand) clip id, or -1 if rejected.
  /// [at]: the exact cut tick, used for audio under a tempo map.
  int sliceClip(int clipId, int atFrame, {int? atTicks, double? at}) {
    pollStretch();
    final c = clipById(clipId);
    if (c != null && c.ticks != null) return _slicePattern(c, atTicks ?? ticksOf(atFrame));
    if (c == null) return -1;
    if (_mapped) atFrame = _gridFrame(at ??= tickAt(atFrame));
    final cut = _mapped ? _engine.tickToFrame(at!) : atFrame; // whole engine frame
    final leftLen = cut - realStart(c);
    if (leftLen < 1 || leftLen >= c.info.lengthFrames) return -1;
    final right = c.copyWith(
        offsetFrames: c.offsetFrames + leftLen,
        info: c.info.copyWith(lengthFrames: c.info.lengthFrames - leftLen));
    final made = _cloneAs(clipId, right, c.info.trackId, atFrame,
        at: _mapped ? _engine.frameToTick(cut) : null);
    if (made == null) return -1;
    if (!trimClip(clipId, newLength: leftLen, measuredOn: c.bufferFrames)) {
      _engine.removeClip(made.info.id);
      return -1;
    }
    _insertClip(made);
    return made.info.id;
  }

  int _slicePattern(ClipModel c, int at) {
    final t = c.ticks!;
    final left = at - t.start;
    if (left <= 0 || left >= t.length) return -1;
    final id = _addTicked(
        c, c.info.trackId, (start: at, length: t.length - left, offset: t.offset + left),
        muted: c.muted);
    if (id < 0) return -1;
    setPatternTicks(c.info.id, (start: t.start, length: left, offset: t.offset));
    return id;
  }

  /// Removes the clip from the engine and the model; returns what was removed.
  ClipModel? deleteClip(int clipId) {
    final c = clipById(clipId);
    if (c == null) return null;
    _engine.removeClip(clipId);
    state = state.copyWith(tracks: [
      for (final t in state.tracks)
        t.copyWith(clips: [for (final x in t.clips) if (x.info.id != clipId) x]),
    ]);
    return c;
  }

  /// Re-creates a deleted clip on [trackId]. The engine cannot revive a
  /// removed clip, so this duplicates a live clip of the same file when one
  /// exists (no decode) and otherwise re-loads [ClipModel.path]; region, gain
  /// and mute are then re-applied. Returns the new id, or -1.
  /// [at]: its exact start tick when deleted, used under a tempo map.
  /// Throws [LoadAbandoned].
  Future<int> restoreClip(ClipModel m, int trackId, {double? at}) async {
    if (!state.tracks.any((t) => t.id == trackId)) return -1;
    if (m.ticks != null) return _addTicked(m, trackId, m.ticks!, muted: m.muted);
    at = _mapped ? at ?? startTick(m) : null;
    final start = at == null ? m.info.startFrame : _gridFrame(at);
    ClipModel? made;
    for (final t in state.tracks) {
      for (final c in t.clips) {
        if (made == null && c.path == m.path && m.path.isNotEmpty && c.bufferFrames == m.bufferFrames) {
          made = _cloneAs(c.info.id, m, trackId, start, at: at);
        }
      }
    }
    if (made == null) {
      try {
        final epoch = _loadEpoch;
        final info = await _engine.loadClip(trackId, m.path, at == null ? start : _engine.tickToFrame(at));
        if (epoch != _loadEpoch) {
          _engine.removeClip(info.id);
          throw const LoadAbandoned();
        }
        loadsDone++;
        // Fresh decode: re-apply the original BPM, then map m's region (frames
        // of m's buffer) onto whatever buffer the clip plays now.
        if (m.originalBpm > 0) {
          _engine.setOriginalBpm(info.id, isChannel: false, bpm: m.originalBpm);
        }
        made = _applyProps(info.id, _fitted(info.id, m), trackId, start, at: at);
      } on MusianLoadException {
        return -1;
      }
    }
    _insertClip(made);
    return made.info.id;
  }

  /// Points audio clip [clipId] at [path] (a fresh decode): same track,
  /// start, gain, mute and original BPM; the region of [region]
  /// (undo data; default: the clip's own, or from offset 0 when the file length
  /// changed), mapped onto the new buffer. Only this clip
  /// changes. Returns the new id (aliased from [clipId]), or -1 if the clip is
  /// gone or the project was reset meanwhile. Throws [MusianLoadException].
  Future<int> repointClip(int clipId, String path, {ClipModel? region}) async {
    final c0 = clipById(clipId);
    if (c0 == null || c0.isPattern || c0.isAutomation) return -1;
    final gen = generation;
    final info = await _engine.loadClip(c0.info.trackId, path, realStart(c0));
    final c = clipById(clipId);
    if (gen != generation || c == null) {
      _engine.removeClip(info.id);
      return -1;
    }
    if (c.originalBpm > 0) _engine.setOriginalBpm(info.id, isChannel: false, bpm: c.originalBpm);
    final buf = math.max(1, _engine.clipRegion(info.id)?.bufferFrames ?? info.lengthFrames);
    // A length-changing edit (Cortar/Apagar) moves the audio: the old region
    // no longer matches, so it restarts at 0 (length kept where it fits).
    final m = region ?? c;
    final reset = region == null && info.lengthFrames != c.sourceFrames;
    // Either buffer may still wait for its stretch: go through file frames.
    final k = (buf / math.max(1, info.lengthFrames)) / (m.bufferFrames / math.max(1, m.sourceFrames));
    final off = reset ? 0 : (m.offsetFrames * k).round().clamp(0, buf - 1);
    final len = (m.info.lengthFrames * k).round().clamp(1, buf - off);
    if (c.info.trackId != c0.info.trackId || c.info.startFrame != c0.info.startFrame) {
      _moveFrames(info.id, c.info.trackId, c.info.startFrame);
    }
    final made = _applyProps(
        info.id,
        c.copyWith(
            path: path,
            peaks: _engine.peaks(info.id, peakBins),
            bufferFrames: buf,
            sourceFrames: info.lengthFrames,
            offsetFrames: off,
            info: c.info.copyWith(lengthFrames: len)),
        c.info.trackId,
        c.info.startFrame,
        at: c.at);
    _engine.removeClip(clipId);
    state = state.copyWith(tracks: [
      for (final t in state.tracks)
        t.copyWith(clips: [for (final x in t.clips) x.info.id == clipId ? made : x]),
    ]);
    alias(clipId, info.id);
    return info.id;
  }

  bool setClipGain(int clipId, double gain) {
    final c = clipById(clipId);
    if (c == null || !_engine.setClipGain(clipId, gain)) return false;
    _replaceClip(c.copyWith(gain: gain));
    return true;
  }

  bool setClipMute(int clipId, bool muted) {
    final c = clipById(clipId);
    if (c == null || !_engine.setClipMute(clipId, muted)) return false;
    _replaceClip(c.copyWith(muted: muted));
    return true;
  }

  /// Copies each clip [deltaFrames] later on its own track; returns the new
  /// ids in the order of [clipIds].
  /// [deltaTicks]: pattern clips' shift (default: [deltaFrames] in ticks now);
  /// [deltaAt]: audio clips' exact shift under a tempo map.
  List<int> duplicateClips(Iterable<int> clipIds, int deltaFrames, {int? deltaTicks, double? deltaAt}) {
    final out = <int>[];
    final shift = deltaAt ?? tickAt(deltaFrames);
    for (final id in clipIds) {
      final c = clipById(id);
      if (c == null) continue;
      if (c.ticks != null) {
        final t = c.ticks!;
        final nid = _addTicked(c, c.info.trackId,
            (start: t.start + (deltaTicks ?? ticksOf(deltaFrames)), length: t.length, offset: t.offset),
            muted: c.muted);
        if (nid > 0) out.add(nid);
        continue;
      }
      final at = _mapped ? startTick(c) + shift : null;
      final made = _cloneAs(id, c, c.info.trackId,
          at == null ? c.info.startFrame + deltaFrames : _gridFrame(at),
          at: at);
      if (made == null) continue;
      _insertClip(made);
      out.add(made.info.id);
    }
    return out;
  }

  /// Routes the track to mixer insert [insert] (direct; see [setTrackInsert]).
  bool applyTrackInsert(int trackId, int insert) {
    if (!state.tracks.any((t) => t.id == trackId)) return false;
    if (!_engine.routeTrack(trackId, insert)) return false;
    _updateTrack(trackId, (t) => t.copyWith(insert: insert));
    return true;
  }

  /// Routes the track to [insert] (undoable).
  bool setTrackInsert(int trackId, int insert) {
    final i = state.tracks.indexWhere((t) => t.id == trackId);
    if (i < 0 || state.tracks[i].insert == insert) return false;
    return ref.read(historyProvider.notifier)
        .run(RouteTrackCommand(trackId, state.tracks[i].insert, insert));
  }

  void setVolume(int trackId, double v) {
    _engine.setTrackVolume(trackId, v);
    _updateTrack(trackId, (t) => t.copyWith(volume: v));
  }

  void toggleMute(int trackId) => _updateTrack(trackId, (t) {
        _engine.setTrackMute(trackId, !t.mute);
        return t.copyWith(mute: !t.mute);
      });

  /// Colour / lock / group / collapse of [trackId] (see [SetTrackPropsCommand]).
  bool applyTrackProps(int trackId, TrackProps p) {
    if (trackById(trackId) == null) return false;
    _updateTrack(trackId,
        (t) => t.copyWith(colorIndex: p.colorIndex, locked: p.locked, group: p.group, collapsed: p.collapsed));
    return true;
  }

  /// Every clip, track by track.
  Automations get automations => ref.read(automationsProvider.notifier);

  List<ClipModel> get allClips => [for (final t in state.tracks) ...t.clips];

  /// Whether clip [clipId] sits on a locked track.
  bool clipLocked(int clipId) {
    final c = clipById(clipId);
    return c != null && (trackById(c.info.trackId)?.locked ?? false);
  }

  /// Whether lane [lane] is a locked track.
  bool laneLocked(int lane) => lane >= 0 && lane < state.tracks.length && state.tracks[lane].locked;

  TrackModel? trackById(int id) => state.tracks.where((t) => t.id == id).firstOrNull;

  void renameTrack(int trackId, String name) =>
      _updateTrack(trackId, (t) => t.copyWith(name: name));

  void toggleSolo(int trackId) => _updateTrack(trackId, (t) {
        _engine.setTrackSolo(trackId, !t.solo);
        return t.copyWith(solo: !t.solo);
      });

  /// App backgrounded: stop transport and release the audio device.
  void onPaused() {
    if (state.isPlaying) togglePlay();
    _engine.suspendDevice();
  }

  /// App foregrounded: reopen the device; transport stays stopped.
  void onResumed() => retryAudio();

  /// (Re)opens the audio device and records whether it worked.
  bool retryAudio() {
    final ok = _engine.resumeDevice();
    state = state.copyWith(audioOk: ok);
    return ok;
  }

  /// The output works or not, as last seen.
  void audioIs(bool ok) {
    if (state.audioOk != ok) state = state.copyWith(audioOk: ok);
  }

  /// Pulls the transport position and device health from the engine (called by
  /// a Ticker). A dead device flips audioOk so the retry banner shows.
  void tick() {
    if (state.audioOk && !_engine.deviceHealthy) {
      ref.read(audioOutputProvider.notifier).poll(); // a substitute, without waiting for the next poll
    }
    final p = _engine.position;
    final n = nominalFrame(p);
    if (n != state.positionFrames || (_mapped && p != state.positionReal)) {
      state = state.copyWith(positionFrames: n, positionReal: _mapped ? p : null);
    }
    pollStretch();
  }

  void _updateTrack(int id, TrackModel Function(TrackModel) f) {
    state = state.copyWith(tracks: [for (final t in state.tracks) t.id == id ? f(t) : t]);
  }

  static String _baseName(String path) {
    final name = path.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }
}

/// A file dropped in the Playlist; [named]: the track made for it, its plain
/// name and the file's.
class _TrackClaim {
  _TrackClaim(this.lane, this.track);
  final int? lane;
  final int track;
  int users = 0;
}

class _AddFileCommand extends RecordTakesCommand {
  _AddFileCommand(int clip, this.named) : super([clip]);
  final (int, String, String)? named;

  void _rename(ProjectState s, {required bool back}) {
    if (named case (final track, final plain, final file)) {
      final (from, to) = back ? (file, plain) : (plain, file);
      if (s.trackById(track)?.name == from) s.renameTrack(track, to);
    }
  }

  @override
  bool apply(ProjectState s) {
    _rename(s, back: false);
    return super.apply(s);
  }

  @override
  void revert(ProjectState s) {
    super.revert(s);
    _rename(s, back: true);
  }

  @override
  String get label => 'Adicionar clipe de áudio';
}

final projectProvider = NotifierProvider<ProjectState, ProjectModel>(ProjectState.new);

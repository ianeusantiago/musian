import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../engine/engine_service.dart';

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
      );
      if (f == null) return null;
      return f.path ?? (throw MusianLoadException(-1, f.name));
    });

const peakBins = 512;

class ClipModel {
  const ClipModel({required this.info, required this.peaks});
  final ClipInfo info;

  /// Interleaved (min, max) pairs, [peakBins] of them.
  final Float32List peaks;

  ClipModel copyWith({ClipInfo? info}) => ClipModel(info: info ?? this.info, peaks: peaks);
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
  });

  final int id;
  final String name;
  final int colorIndex;
  final List<ClipModel> clips;
  final double volume;
  final bool mute;
  final bool solo;

  TrackModel copyWith({List<ClipModel>? clips, double? volume, bool? mute, bool? solo}) =>
      TrackModel(
        id: id,
        name: name,
        colorIndex: colorIndex,
        clips: clips ?? this.clips,
        volume: volume ?? this.volume,
        mute: mute ?? this.mute,
        solo: solo ?? this.solo,
      );
}

const Object _keep = Object();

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
    this.loop,
  });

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

  /// PAT/SONG transport mode (UI state for now).
  final bool songMode;

  /// Loop region in frames, or null when looping is off.
  final ({int start, int end})? loop;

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
    Object? loop = _keep,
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
        loop: identical(loop, _keep) ? this.loop : loop as ({int start, int end})?,
      );
}

class ProjectState extends Notifier<ProjectModel> {
  EngineApi get _engine => ref.read(engineProvider);

  @override
  ProjectModel build() => ProjectModel(audioOk: _engine.deviceOk);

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
      final trackId = _engine.addTrack();
      final info = await _engine.loadClip(trackId, path, state.positionFrames);
      final clip = ClipModel(info: info, peaks: _engine.peaks(info.id, peakBins));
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

  void togglePlay() {
    if (state.isPlaying) {
      _engine.stop();
    } else {
      _engine.play();
    }
    state = state.copyWith(isPlaying: !state.isPlaying, positionFrames: _engine.position);
  }

  /// Stops and keeps the playhead where it was.
  void pause() {
    if (!state.isPlaying) return;
    final at = _engine.position;
    _engine.stop();
    _engine.seek(at);
    state = state.copyWith(isPlaying: false, positionFrames: at);
  }

  /// Stops and returns the playhead to the start.
  void stopToStart() {
    _engine.stop();
    _engine.seek(0);
    state = state.copyWith(isPlaying: false, positionFrames: 0);
  }

  /// Moves the playhead (also while playing).
  void seek(int frame) {
    if (frame < 0) frame = 0;
    if (!_engine.seek(frame)) return;
    state = state.copyWith(positionFrames: frame);
  }

  void toggleMetronome() {
    final on = !state.metronome;
    _engine.setMetronome(on);
    state = state.copyWith(metronome: on);
  }

  void setMasterVolume(double v) {
    final c = v.clamp(0.0, 1.0);
    _engine.setMasterVolume(c);
    state = state.copyWith(masterVolume: c);
  }

  void toggleSongMode() => state = state.copyWith(songMode: !state.songMode);

  /// Returns false when the engine rejects the region.
  bool setLoop(int start, int end) {
    if (!_engine.setLoop(start, end, true)) return false;
    state = state.copyWith(loop: (start: start, end: end));
    return true;
  }

  void clearLoop() {
    _engine.setLoop(0, 1, false);
    state = state.copyWith(loop: null);
  }

  /// Returns false (and keeps the current BPM) when the engine rejects it.
  bool setBpm(double bpm) {
    if (!_engine.setBpm(bpm)) return false;
    state = state.copyWith(bpm: bpm);
    return true;
  }

  void moveClip(int clipId, int trackId, int startFrame) {
    if (startFrame < 0) startFrame = 0;
    ClipModel? moving;
    for (final t in state.tracks) {
      for (final c in t.clips) {
        if (c.info.id == clipId) moving = c;
      }
    }
    if (moving == null || !state.tracks.any((t) => t.id == trackId)) return;
    _engine.moveClip(clipId, trackId, startFrame);
    final moved = moving.copyWith(info: moving.info.copyWith(trackId: trackId, startFrame: startFrame));
    state = state.copyWith(tracks: [
      for (final t in state.tracks)
        t.copyWith(clips: [
          for (final c in t.clips)
            if (c.info.id != clipId) c,
          if (t.id == trackId) moved,
        ]),
    ]);
  }

  void setVolume(int trackId, double v) {
    _engine.setTrackVolume(trackId, v);
    _updateTrack(trackId, (t) => t.copyWith(volume: v));
  }

  void toggleMute(int trackId) => _updateTrack(trackId, (t) {
        _engine.setTrackMute(trackId, !t.mute);
        return t.copyWith(mute: !t.mute);
      });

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

  /// Pulls the transport position and device health from the engine (called by
  /// a Ticker). A dead device flips audioOk so the retry banner shows.
  void tick() {
    if (state.audioOk && !_engine.deviceHealthy) state = state.copyWith(audioOk: false);
    final p = _engine.position;
    if (p != state.positionFrames) state = state.copyWith(positionFrames: p);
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

final projectProvider = NotifierProvider<ProjectState, ProjectModel>(ProjectState.new);

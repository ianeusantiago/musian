import 'dart:typed_data';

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

  ClipInfo copyWith({int? trackId, int? startFrame}) => ClipInfo(
        id: id,
        trackId: trackId ?? this.trackId,
        startFrame: startFrame ?? this.startFrame,
        lengthFrames: lengthFrames,
      );
}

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

/// Engine surface used by the app. [EngineService] is the FFI implementation;
/// tests use a fake.
abstract interface class EngineApi {
  Future<void> init({int sampleRate = 48000});
  int addTrack();

  /// Decodes [path] onto [trackId]. Throws [MusianLoadException].
  Future<ClipInfo> loadClip(int trackId, String path, int startFrame);
  void moveClip(int clipId, int trackId, int startFrame);

  /// [bins] (min, max) pairs, interleaved: length == bins * 2.
  Float32List peaks(int clipId, int bins);
  void play();
  void stop();

  /// False if rejected (outside 20..999 or NaN).
  bool setBpm(double bpm);
  int get position;

  /// (left, right) peak since the last call.
  (double, double) masterPeak();
  void setTrackVolume(int trackId, double v);
  void setTrackMute(int trackId, bool m);
  void setTrackSolo(int trackId, bool s);
  /// Closes the audio device (app backgrounded).
  void suspendDevice();

  /// Reopens the audio device; returns false if it could not be opened.
  bool resumeDevice();
  void dispose();
}

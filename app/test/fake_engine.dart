import 'dart:typed_data';

import 'package:musian/engine/engine_api.dart';

class FakeEngine implements EngineApi {
  int _nextTrack = 1;
  int _nextClip = 1;
  bool playing = false;
  double bpm = 120;
  int pos = 0;
  /// Paths that make loadClip fail with this code.
  final Map<String, int> failures = {};
  final Map<int, ClipInfo> clips = {};

  @override
  Future<void> init({int sampleRate = 48000}) async {}

  @override
  int addTrack() => _nextTrack++;

  @override
  Future<ClipInfo> loadClip(int trackId, String path, int startFrame) async {
    final code = failures[path];
    if (code != null) throw MusianLoadException(code, path);
    final c = ClipInfo(
        id: _nextClip++, trackId: trackId, startFrame: startFrame, lengthFrames: 96000);
    clips[c.id] = c;
    return c;
  }

  @override
  void moveClip(int clipId, int trackId, int startFrame) {}

  @override
  Float32List peaks(int clipId, int bins) {
    final out = Float32List(bins * 2);
    for (var i = 0; i < bins; i++) {
      out[i * 2] = -0.5;
      out[i * 2 + 1] = 0.5;
    }
    return out;
  }

  @override
  void play() => playing = true;

  @override
  void stop() => playing = false;

  @override
  bool setBpm(double v) {
    if (v.isNaN || v < 20 || v > 999) return false;
    bpm = v;
    return true;
  }

  @override
  int get position => pos;

  @override
  (double, double) masterPeak() => (0.0, 0.0);

  @override
  void setTrackVolume(int trackId, double v) {}

  @override
  void setTrackMute(int trackId, bool m) {}

  @override
  void setTrackSolo(int trackId, bool s) {}

  bool deviceOn = true;

  /// When true, opening the device fails.
  bool deviceFails = false;
  int startAttempts = 0;

  @override
  bool get deviceOk => deviceOn;

  /// Simulates the device dying (unplug) while open.
  void killDevice() => deviceOn = false;

  @override
  bool get deviceHealthy => deviceOn;

  @override
  void suspendDevice() => deviceOn = false;

  @override
  bool resumeDevice() {
    startAttempts++;
    return deviceOn = !deviceFails;
  }

  @override
  void dispose() {}
}

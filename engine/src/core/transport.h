#pragma once
#include <cstdint>

namespace musian {

class Transport {
 public:
  explicit Transport(int sampleRate);
  void play();
  void stop();
  bool isPlaying() const;
  bool setBpm(double bpm);
  double bpm() const;
  bool setLoop(int64_t start, int64_t end, bool enabled);
  void setPosition(int64_t frame);
  // PAT mode: while on, the transport loops [0, frames) and ignores the user
  // loop (which is kept for SONG mode). frames < 1 is treated as 1.
  void setPatternLoop(bool on, int64_t frames);
  bool patternLoop() const { return patternLoop_; }
  int64_t position() const;
  bool loopEnabled() const { return loopEnabled_; }
  int64_t loopStart() const { return loopStart_; }
  int64_t loopEnd() const { return loopEnd_; }
  void setLoopEnabled(bool on) { loopEnabled_ = on && loopEnd_ > loopStart_; }
  struct Segment { int64_t timelineFrame; int bufferOffset; int length; };
  // Advances n frames, writing up to 2 contiguous segments (split at loop wrap).
  // Real-time safe: no allocation, locks or I/O. Returns segment count; 0 if
  // stopped or n <= 0. If n exceeds what 2 segments can cover (n > loop length
  // past the wrap), the call is capped: the transport stops advancing at the
  // end of the second segment, so the sum of lengths may be < n.
  int advance(int n, Segment out[2]);
  double framesPerBeat() const;

 private:
  int sampleRate_;
  double bpm_ = 120.0;
  bool playing_ = false;
  bool loopEnabled_ = false;
  int64_t loopStart_ = 0;
  int64_t loopEnd_ = 0;
  int64_t position_ = 0;
  bool patternLoop_ = false;
  int64_t patternFrames_ = 1;
};

}  // namespace musian

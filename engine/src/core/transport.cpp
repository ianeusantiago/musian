#include "core/transport.h"

#include <algorithm>
#include <cassert>

namespace musian {

Transport::Transport(int sampleRate) : sampleRate_(sampleRate) {
  assert(sampleRate > 0);
}

void Transport::play() { playing_ = true; }

void Transport::stop() {
  playing_ = false;
  position_ = (loopEnabled_ && !patternLoop_) ? loopStart_ : 0;
}

bool Transport::isPlaying() const { return playing_; }

bool Transport::setBpm(double bpm) {
  if (!(bpm >= 10.0 && bpm <= 522.0)) return false;  // also rejects NaN
  bpm_ = bpm;
  return true;
}

double Transport::bpm() const { return bpm_; }

bool Transport::setLoop(int64_t start, int64_t end, bool enabled) {
  if (start < 0 || end <= start) return false;
  loopStart_ = start;
  loopEnd_ = end;
  loopEnabled_ = enabled;
  return true;
}

void Transport::setPatternLoop(bool on, int64_t frames) {
  patternLoop_ = on;
  patternFrames_ = frames < 1 ? 1 : frames;
}

void Transport::setPosition(int64_t frame) { position_ = frame < 0 ? 0 : frame; }

int64_t Transport::position() const { return position_; }

double Transport::framesPerBeat() const { return sampleRate_ * 60.0 / bpm_; }

int Transport::advance(int n, Segment out[2]) {
  if (!playing_ || n <= 0) return 0;

  const bool looping = patternLoop_ || loopEnabled_;
  const int64_t loopStart = patternLoop_ ? 0 : loopStart_;
  const int64_t loopEnd = patternLoop_ ? patternFrames_ : loopEnd_;
  if (!looping) {
    out[0] = {position_, 0, n};
    position_ += n;
    return 1;
  }

  // At/past the loop end (incl. user-set position): jump to loop start.
  if (position_ >= loopEnd) position_ = loopStart;

  int count = 0;
  int offset = 0;
  int remaining = n;
  while (remaining > 0 && count < 2) {
    int64_t room = loopEnd - position_;
    int len = static_cast<int>(std::min<int64_t>(remaining, room));
    out[count++] = {position_, offset, len};
    position_ += len;
    offset += len;
    remaining -= len;
    if (position_ >= loopEnd && remaining > 0) position_ = loopStart;
  }
  return count;
}

}  // namespace musian

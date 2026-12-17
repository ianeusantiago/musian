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
  position_ = loopEnabled_ ? loopStart_ : 0;
}

bool Transport::isPlaying() const { return playing_; }

bool Transport::setBpm(double bpm) {
  if (!(bpm >= 20.0 && bpm <= 999.0)) return false;  // also rejects NaN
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

void Transport::setPosition(int64_t frame) { position_ = frame < 0 ? 0 : frame; }

int64_t Transport::position() const { return position_; }

double Transport::framesPerBeat() const { return sampleRate_ * 60.0 / bpm_; }

int Transport::advance(int n, Segment out[2]) {
  if (!playing_ || n <= 0) return 0;

  if (!loopEnabled_) {
    out[0] = {position_, 0, n};
    position_ += n;
    return 1;
  }

  // At/past the loop end (incl. user-set position): jump to loop start.
  if (position_ >= loopEnd_) position_ = loopStart_;

  int count = 0;
  int offset = 0;
  int remaining = n;
  while (remaining > 0 && count < 2) {
    int64_t room = loopEnd_ - position_;
    int len = static_cast<int>(std::min<int64_t>(remaining, room));
    out[count++] = {position_, offset, len};
    position_ += len;
    offset += len;
    remaining -= len;
    if (position_ >= loopEnd_ && remaining > 0) position_ = loopStart_;
  }
  return count;
}

}  // namespace musian

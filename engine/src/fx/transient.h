#pragma once

#include <cstdint>
#include <vector>

#include "fx/effect.h"

namespace musian {

// Transient shaper. Params: 0 attack -100..100 %, 1 sustain -100..100 %,
// 2 output gain -18..18 dB. Level-independent: a stereo-linked peak envelope
// is compared with a copy that rises slowly (30 ms: the difference is the
// attack) and one that falls slowly (800 ms: the difference is the tail).
// The envelope is a sliding maximum over 20 ms: constant on a steady sine from
// 25 Hz up. Known limit: a wave with one main crest per cycle (strong even
// harmonics) needs 50 Hz; below that the gain ripples with the cycle.
// 100 % applies each difference, at most 15 dB, as gain. Both at 0 % and 0 dB
// = bit-exact.
class TransientFx final : public Effect {
 public:
  TransientFx();
  int type() const override { return 10; }
  int paramCount() const override { return 3; }
  void onPrepare() override;
  void onReset() override;
  void process(float* l, float* r, int n) override;

 private:
  Smooth attack_, sustain_, out_;
  float windowMax(float x);

  // Candidates for the window maximum, newest last and smallest (a monotonic
  // queue in a ring sized by onPrepare()).
  struct Peak {
    float v = 0;
    int64_t at = 0;
  };
  std::vector<Peak> ring_;
  size_t head_ = 0, count_ = 0;
  int64_t now_ = 0;
  float peak_ = 0;  // window maximum with a 20 ms fall
  float slowRise_ = 0, slowFall_ = 0;
};

}  // namespace musian

#pragma once

#include "fx/effect.h"

namespace musian {

// Transient shaper. Params: 0 attack -100..100 %, 1 sustain -100..100 %,
// 2 output gain -18..18 dB. Level-independent: a stereo-linked peak envelope
// is compared with a copy that rises slowly (30 ms: the difference is the
// attack) and one that falls slowly (800 ms: the difference is the tail).
// 100 % applies each difference, at most 15 dB, as gain. Both at 0 % and 0 dB
// = bit-exact.
class TransientFx final : public Effect {
 public:
  TransientFx();
  int type() const override { return 10; }
  int paramCount() const override { return 3; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 private:
  Smooth attack_, sustain_, out_;
  float peak_ = 0;  // instant rise, held 10 ms, 20 ms fall
  int held_ = 0;
  float slowRise_ = 0, slowFall_ = 0;
};

}  // namespace musian

#pragma once

#include "fx/effect.h"

namespace musian {

// Gain and stereo tools. Params: 0 gain -24..24 dB, 1 pan -100..100 %
// (balance), 2 width 0..200 %, 3 mono, 4 invert L, 5 invert R, 6 swap L/R
// (switches: >= 0.5 on). Order: swap, width, invert, mono, pan, gain; so
// width 0 % + invert L + mono is silence. Defaults are bit-transparent.
class UtilityFx final : public Effect {
 public:
  UtilityFx();
  int type() const override { return 16; }
  int paramCount() const override { return 7; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 private:
  float target(int k) const;  // switches snap to 0/1
  Smooth s_[7];
};

}  // namespace musian

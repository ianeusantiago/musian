#pragma once

#include <cstdint>

#include "fx/effect.h"

namespace musian {

// Bit depth and sample rate reduction. Params: 0 bits 1 + round(v*15), 1 rate
// reduction 1..50x (log, sample and hold), 2 dither (>= 0.5 on: TPDF, +-1 step,
// muted on digital silence), 3 output -24..24 dB. The grid is symmetrical,
// k / 2^(bits-1) in [-1, 1], so silence stays silent (1 bit = -1, 0, 1).
class BitcrusherFx final : public Effect {
 public:
  BitcrusherFx();
  int type() const override { return 15; }
  int paramCount() const override { return 4; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 private:
  float random();  // 0..1
  float crush(float x, float scale, bool dither);
  Smooth rate_, out_;
  double count_ = 0;  // samples since the last hold
  float held_[2]{};
  uint32_t seed_ = 1;
};

}  // namespace musian

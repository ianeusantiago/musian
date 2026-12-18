#pragma once

#include "fx/effect.h"

namespace musian {

// Stereo-linked peak compressor. Params: 0 threshold -60..0 dB, 1 ratio
// 1..20, 2 attack 0.1..100 ms (log), 3 release 10..1000 ms (log), 4 makeup
// 0..24 dB.
class CompressorFx final : public Effect {
 public:
  CompressorFx();
  int type() const override { return 4; }
  int paramCount() const override { return 5; }
  void reset() override;
  void process(float* l, float* r, int n) override;

 private:
  float env_ = 0;
  Smooth thr_, ratio_, makeup_;
};

}  // namespace musian

#pragma once

#include "fx/effect.h"

namespace musian {

// tanh soft clipper. Params: 0 drive 0..36 dB, 1 tone 1..20 kHz (log,
// one-pole low-pass after the clipper), 2 output -24..0 dB.
class DistortionFx final : public Effect {
 public:
  DistortionFx();
  int type() const override { return 6; }
  int paramCount() const override { return 3; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 private:
  Smooth drive_, tone_, out_;
  float lp_[2]{};
};

}  // namespace musian

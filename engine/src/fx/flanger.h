#pragma once

#include "fx/effect.h"
#include "fx/modulation.h"

namespace musian {

// Flanger (dry + swept delay, 50/50). Params: 0 rate 0.05..8 Hz (log),
// 1 depth 0..100 % (sweeps up to 5 ms above the delay), 2 delay 0.1..10 ms
// (log), 3 feedback -95..95 % (soft-limited in the loop), 4 stereo phase
// 0..180 degrees (right LFO ahead).
class FlangerFx final : public Effect {
 public:
  FlangerFx();
  int type() const override { return 12; }
  int paramCount() const override { return 5; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 protected:
  void onPrepare() override;

 private:
  fxmod::DelayLine buf_[2];
  fxmod::Lfo lfo_;
  Smooth rate_, depth_, delay_, fb_, phase_;
};

}  // namespace musian

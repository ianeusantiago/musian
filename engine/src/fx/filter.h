#pragma once

#include "fx/effect.h"

namespace musian {

// State-variable (TPT/SVF) filter. Params: 0 type (LP <1/3, HP <2/3, BP),
// 1 cutoff 20 Hz..20 kHz (log), 2 resonance Q 0.5..10.
class FilterFx final : public Effect {
 public:
  FilterFx();
  int type() const override { return 1; }
  int paramCount() const override { return 3; }
  void onReset() override;
  float smoothedForTest(int k) const override { return k == 1 ? cut_.cur : k == 2 ? res_.cur : param(k); }
  void process(float* l, float* r, int n) override;

 private:
  void coeffs(float cutoff01, float q);
  Smooth cut_, res_;
  float lastCut_ = -1, lastRes_ = -1;
  float k_ = 1.414f, a1_ = 0, a2_ = 0, a3_ = 0;
  float ic1_[2]{}, ic2_[2]{};
};

}  // namespace musian

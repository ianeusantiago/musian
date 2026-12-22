#pragma once

#include <vector>

#include "fx/effect.h"

namespace musian {

// Freeverb-style reverb (own implementation): 8 damped combs + 4 allpasses
// per channel, dry + wet out. Params: 0 size, 1 damping, 2 pre-delay
// 0..200 ms, 3 width.
class ReverbFx final : public Effect {
 public:
  ReverbFx();
  int type() const override { return 3; }
  int paramCount() const override { return 4; }
  void onReset() override;
  void process(float* l, float* r, int n) override;
  int echoDue() const override;

 protected:
  void onPrepare() override;

 private:
  static constexpr int kCombs = 8, kAllpasses = 4;
  struct Comb {
    std::vector<float> b;
    int i = 0;
    float store = 0;
  };
  struct Allpass {
    std::vector<float> b;
    int i = 0;
  };
  int preDelay() const;
  Comb comb_[2][kCombs];
  Allpass ap_[2][kAllpasses];
  std::vector<float> pre_;
  int preW_ = 0;
  int sinceAudible_ = 0;  // frames since an audible input sample (at most the pre-delay buffer)
  Smooth size_, damp_, width_;
};

}  // namespace musian

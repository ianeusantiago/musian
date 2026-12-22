#pragma once

#include <vector>

#include "fx/effect.h"

namespace musian {

// Tempo-synced stereo delay (dry + echoes). Params: 0 time step
// {1/32,1/16,1/16.,1/8,1/8.,1/4,1/4.,1/2,1 bar} (round(v*8)), 1 feedback
// 0..95 %, 2 ping-pong (>= 0.5 on), 3 high-cut 1..20 kHz (log, in the loop).
class DelayFx final : public Effect {
 public:
  DelayFx();
  int type() const override { return 2; }
  int paramCount() const override { return 4; }
  void onReset() override;
  void process(float* l, float* r, int n) override;
  int echoDue() const override;

 protected:
  void onPrepare() override;

 private:
  float targetSamples() const;
  float read(const std::vector<float>& b, float d) const;
  std::vector<float> buf_[2];
  int w_ = 0;
  int sinceAudible_ = 0;  // frames since an audible sample was written (at most the buffer)
  Smooth time_, fb_, cut_;
  float lp_[2]{};
};

}  // namespace musian

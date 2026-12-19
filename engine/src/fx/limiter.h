#pragma once

#include <vector>

#include "fx/effect.h"

namespace musian {

// Lookahead (1 ms) brickwall limiter; the sample peak never exceeds the
// ceiling. Params: 0 ceiling -12..0 dB, 1 release 1..500 ms (log). Adds 1 ms
// of latency.
class LimiterFx final : public Effect {
 public:
  LimiterFx();
  int type() const override { return 5; }
  int paramCount() const override { return 2; }
  void onReset() override;
  void process(float* l, float* r, int n) override;
  long clampCount() const { return clamps_; }  // samples the safety clamp touched

 protected:
  void onPrepare() override;

 private:
  std::vector<float> dl_, dr_, req_, hold_;
  int w_ = 0, rw_ = 0, hw_ = 0;
  long clamps_ = 0;
  float g_ = 1;
};

}  // namespace musian

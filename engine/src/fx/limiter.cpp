#include "fx/limiter.h"

#include <algorithm>

namespace musian {

LimiterFx::LimiterFx() {
  setParam(0, 11.7f / 12.f);                       // -0.3 dB
  setParam(1, std::log(50.f) / std::log(500.f));   // 50 ms
}

// Delay D = len samples. Required gain -> sliding min over W = D + 1
// samples (+ release) -> moving average over W: the average only contains
// holds that cover the leaving sample, so its gain is fully reached when it
// leaves, with a slope of at most 1/W per sample (no step).
void LimiterFx::onPrepare() {
  const size_t len = static_cast<size_t>(std::max(1, (sr_ + 999) / 1000));  // 1 ms
  dl_.assign(len, 0.f);
  dr_.assign(len, 0.f);
  req_.assign(len + 1, 1.f);
  hold_.assign(len + 1, 1.f);
}

void LimiterFx::onReset() {
  std::fill(dl_.begin(), dl_.end(), 0.f);
  std::fill(dr_.begin(), dr_.end(), 0.f);
  std::fill(req_.begin(), req_.end(), 1.f);
  std::fill(hold_.begin(), hold_.end(), 1.f);
  w_ = rw_ = hw_ = 0;
  g_ = 1;
}

void LimiterFx::process(float* l, float* r, int n) {
  const float ceil = fxmap::dbToGain(fxmap::lin(param(0), -12.f, 0.f));
  const float rel = std::exp(-1.f / (0.001f * fxmap::expo(param(1), 1.f, 500.f) * static_cast<float>(sr_)));
  const int len = static_cast<int>(dl_.size()), win = static_cast<int>(req_.size());
  for (int f = 0; f < n; ++f) {
    const float pk = std::max(std::fabs(l[f]), std::fabs(r[f]));
    req_[rw_] = pk > ceil ? ceil / pk : 1.f;
    if (++rw_ == win) rw_ = 0;
    float m = 1.f;
    for (float q : req_) m = std::min(m, q);
    g_ = m < g_ ? m : m + (g_ - m) * rel;  // release stays below the hold
    hold_[hw_] = g_;
    if (++hw_ == win) hw_ = 0;
    double sum = 0;
    for (float h : hold_) sum += h;
    const float g = static_cast<float>(sum / win);
    const float ol = dl_[w_] * g, orr = dr_[w_] * g;
    dl_[w_] = l[f];
    dr_[w_] = r[f];
    if (++w_ == len) w_ = 0;
    if (std::fabs(ol) > ceil || std::fabs(orr) > ceil) ++clamps_;  // safety net only
    l[f] = std::clamp(ol, -ceil, ceil);
    r[f] = std::clamp(orr, -ceil, ceil);
  }
}

}  // namespace musian

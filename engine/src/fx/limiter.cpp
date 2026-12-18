#include "fx/limiter.h"

#include <algorithm>

namespace musian {

LimiterFx::LimiterFx() {
  setParam(0, 11.7f / 12.f);                       // -0.3 dB
  setParam(1, std::log(50.f) / std::log(500.f));   // 50 ms
}

void LimiterFx::onPrepare() {
  const size_t len = static_cast<size_t>(std::max(1, (sr_ + 999) / 1000)) + 1;  // lookahead + 1
  dl_.assign(len, 0.f);
  dr_.assign(len, 0.f);
  req_.assign(len, 1.f);
}

void LimiterFx::reset() {
  std::fill(dl_.begin(), dl_.end(), 0.f);
  std::fill(dr_.begin(), dr_.end(), 0.f);
  std::fill(req_.begin(), req_.end(), 1.f);
  w_ = 0;
  g_ = 1;
}

void LimiterFx::process(float* l, float* r, int n) {
  const float ceil = fxmap::dbToGain(fxmap::lin(param(0), -12.f, 0.f));
  const float rel = std::exp(-1.f / (0.001f * fxmap::expo(param(1), 1.f, 500.f) * static_cast<float>(sr_)));
  const int len = static_cast<int>(req_.size());
  for (int f = 0; f < n; ++f) {
    const float pk = std::max(std::fabs(l[f]), std::fabs(r[f]));
    // Slot w_ holds the oldest sample (the one leaving now); replace it.
    const float ol = dl_[w_], orr = dr_[w_];
    dl_[w_] = l[f];
    dr_[w_] = r[f];
    const float req = pk > ceil ? ceil / pk : 1.f;
    float m = req;  // window: the leaving sample (still in req_) .. the new one
    for (float q : req_) m = std::min(m, q);
    req_[w_] = req;
    if (++w_ == len) w_ = 0;
    g_ = m < g_ ? m : m + (g_ - m) * rel;
    l[f] = std::clamp(ol * g_, -ceil, ceil);
    r[f] = std::clamp(orr * g_, -ceil, ceil);
  }
}

}  // namespace musian

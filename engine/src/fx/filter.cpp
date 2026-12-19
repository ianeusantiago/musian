#include "fx/filter.h"

#include <algorithm>

namespace musian {

namespace {
constexpr float kPi = 3.14159265358979f;
}

FilterFx::FilterFx() {
  setParam(0, 0.f);
  setParam(1, 1.f);
  setParam(2, (0.707f - 0.5f) / 9.5f);
}

void FilterFx::onReset() {
  cut_.set(param(1));
  res_.set(param(2));
  lastCut_ = lastRes_ = -1;
  for (int c = 0; c < 2; ++c) ic1_[c] = ic2_[c] = 0;
}

void FilterFx::coeffs(float cutoff01, float res01) {
  if (cutoff01 == lastCut_ && res01 == lastRes_) return;
  lastCut_ = cutoff01;
  lastRes_ = res01;
  const float fc = std::min(fxmap::expo(cutoff01, 20.f, 20000.f), 0.49f * static_cast<float>(sr_));
  const float g = std::tan(kPi * fc / static_cast<float>(sr_));
  k_ = 1.f / fxmap::lin(res01, 0.5f, 10.f);
  a1_ = 1.f / (1.f + g * (g + k_));
  a2_ = g * a1_;
  a3_ = g * a2_;
}

void FilterFx::process(float* l, float* r, int n) {
  const float t = param(0);
  const int mode = t < 1.f / 3.f ? 0 : t < 2.f / 3.f ? 1 : 2;
  const float ct = param(1), rt = param(2);
  arm(cut_, 1, ct, n);
  arm(res_, 2, rt, n);
  float* ch[2] = {l, r};
  for (int f = 0; f < n; ++f) {
    float c = cut_.next(ct, smoothCoef_), q = res_.next(rt, smoothCoef_);
    if (std::fabs(c - ct) < 1e-6f) c = cut_.cur = ct;
    if (std::fabs(q - rt) < 1e-6f) q = res_.cur = rt;
    coeffs(c, q);
    for (int k = 0; k < 2; ++k) {
      const float x = ch[k][f];
      const float v3 = x - ic2_[k];
      const float v1 = a1_ * ic1_[k] + a2_ * v3;
      const float v2 = ic2_[k] + a2_ * ic1_[k] + a3_ * v3;
      ic1_[k] = 2 * v1 - ic1_[k];
      ic2_[k] = 2 * v2 - ic2_[k];
      ch[k][f] = mode == 0 ? v2 : mode == 1 ? x - k_ * v1 - v2 : k_ * v1;
    }
  }
}

}  // namespace musian

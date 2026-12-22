#include "fx/reverb.h"

#include <algorithm>

namespace musian {

namespace {
constexpr int kCombTuning[8] = {1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617};
constexpr int kAllpassTuning[4] = {556, 441, 341, 225};
constexpr int kStereoSpread = 23;
constexpr float kInputGain = 0.015f;
constexpr float kWet = 3.f;
}  // namespace

ReverbFx::ReverbFx() {
  setParam(0, 0.6f);
  setParam(1, 0.5f);
  setParam(2, 0.05f);  // 10 ms
  setParam(3, 1.f);
}

void ReverbFx::onPrepare() {
  const double s = sr_ / 44100.0;
  for (int c = 0; c < 2; ++c) {
    const int spread = c * kStereoSpread;
    for (int k = 0; k < kCombs; ++k)
      comb_[c][k].b.assign(static_cast<size_t>(std::max(1.0, (kCombTuning[k] + spread) * s)), 0.f);
    for (int k = 0; k < kAllpasses; ++k)
      ap_[c][k].b.assign(static_cast<size_t>(std::max(1.0, (kAllpassTuning[k] + spread) * s)), 0.f);
  }
  pre_.assign(static_cast<size_t>(sr_) / 5 + 2, 0.f);
}

void ReverbFx::onReset() {
  for (auto& ch : comb_)
    for (Comb& c : ch) {
      std::fill(c.b.begin(), c.b.end(), 0.f);
      c.i = 0;
      c.store = 0;
    }
  for (auto& ch : ap_)
    for (Allpass& a : ch) {
      std::fill(a.b.begin(), a.b.end(), 0.f);
      a.i = 0;
    }
  std::fill(pre_.begin(), pre_.end(), 0.f);
  preW_ = 0;
  sinceAudible_ = static_cast<int>(pre_.size());
  size_.set(param(0));
  damp_.set(param(1));
  width_.set(param(3));
}

int ReverbFx::preDelay() const {
  return std::clamp(static_cast<int>(param(2) * 0.2f * static_cast<float>(sr_)), 0, static_cast<int>(pre_.size()) - 1);
}

int ReverbFx::echoDue() const {
  const int d = preDelay();
  if (sinceAudible_ > d) return 0;
  return d + sr_ / 20;  // the shortest comb adds 25 ms
}

void ReverbFx::process(float* l, float* r, int n) {
  const float st = param(0), dt = param(1), wt = param(3);
  arm(size_, 0, st, n);
  arm(damp_, 1, dt, n);
  arm(width_, 3, wt, n);
  const int preSize = static_cast<int>(pre_.size());
  const int pd = preDelay();
  for (int f = 0; f < n; ++f) {
    const float room = 0.7f + 0.28f * size_.next(st, smoothCoef_);
    const float damp = 0.4f * damp_.next(dt, smoothCoef_);
    const float width = width_.next(wt, smoothCoef_);
    if (std::max(std::fabs(l[f]), std::fabs(r[f])) >= kAudible) sinceAudible_ = 0;
    else if (sinceAudible_ < preSize) ++sinceAudible_;
    pre_[preW_] = (l[f] + r[f]) * kInputGain;
    int ri = preW_ - pd;
    if (ri < 0) ri += preSize;
    const float in = pre_[ri];
    if (++preW_ == preSize) preW_ = 0;
    float out[2];
    for (int c = 0; c < 2; ++c) {
      float acc = 0;
      for (Comb& cb : comb_[c]) {
        const float y = cb.b[cb.i];
        cb.store = y * (1.f - damp) + cb.store * damp;
        cb.b[cb.i] = in + cb.store * room;
        if (++cb.i == static_cast<int>(cb.b.size())) cb.i = 0;
        acc += y;
      }
      for (Allpass& a : ap_[c]) {
        const float bo = a.b[a.i];
        a.b[a.i] = acc + bo * 0.5f;
        acc = bo - acc;
        if (++a.i == static_cast<int>(a.b.size())) a.i = 0;
      }
      out[c] = acc;
    }
    const float w1 = kWet * (width * 0.5f + 0.5f), w2 = kWet * ((1.f - width) * 0.5f);
    l[f] += out[0] * w1 + out[1] * w2;
    r[f] += out[1] * w1 + out[0] * w2;
  }
}

}  // namespace musian

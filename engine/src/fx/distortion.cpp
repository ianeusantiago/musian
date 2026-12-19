#include "fx/distortion.h"

namespace musian {

namespace {
constexpr float kTwoPi = 6.28318530718f;
}

DistortionFx::DistortionFx() {
  setParam(0, 1.f / 3.f);                         // 12 dB
  setParam(1, std::log(12.f) / std::log(20.f));   // 12 kHz
  setParam(2, 0.75f);                             // -6 dB
}

void DistortionFx::reset() {
  drive_.cur = fxmap::dbToGain(fxmap::lin(param(0), 0.f, 36.f));
  tone_.cur = param(1);
  out_.cur = fxmap::dbToGain(fxmap::lin(param(2), -24.f, 0.f));
  lp_[0] = lp_[1] = 0;
}

void DistortionFx::process(float* l, float* r, int n) {
  const float dt = fxmap::dbToGain(fxmap::lin(param(0), 0.f, 36.f));
  const float ot = fxmap::dbToGain(fxmap::lin(param(2), -24.f, 0.f));
  const float tt = param(1);
  arm(drive_, 0, dt, n);
  arm(tone_, 1, tt, n);
  arm(out_, 2, ot, n);
  float lastTone = -1, a = 1;
  for (int f = 0; f < n; ++f) {
    const float drive = drive_.next(dt, smoothCoef_), out = out_.next(ot, smoothCoef_);
    const float t = tone_.next(tt, smoothCoef_);
    if (t != lastTone) {
      lastTone = t;
      a = 1.f - std::exp(-kTwoPi * fxmap::expo(t, 1000.f, 20000.f) / static_cast<float>(sr_));
    }
    lp_[0] += a * (std::tanh(l[f] * drive) - lp_[0]);
    lp_[1] += a * (std::tanh(r[f] * drive) - lp_[1]);
    l[f] = lp_[0] * out;
    r[f] = lp_[1] * out;
  }
}

}  // namespace musian

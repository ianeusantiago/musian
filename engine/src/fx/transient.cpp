#include "fx/transient.h"

#include <algorithm>

namespace musian {

namespace {
constexpr float kHoldSec = 0.01f, kFallSec = 0.02f;
constexpr float kSlowRiseSec = 0.03f, kSlowFallSec = 0.8f;
constexpr float kMaxRatio = 5.6234133f;  // 15 dB
constexpr float kEps = 1e-6f;            // -120 dB: fades the action out on silence
}  // namespace

TransientFx::TransientFx() {
  for (int k = 0; k < 3; ++k) setParam(k, 0.5f);  // 0 %, 0 %, 0 dB
}

void TransientFx::onReset() {
  attack_.set(fxmap::lin(param(0), -1.f, 1.f));
  sustain_.set(fxmap::lin(param(1), -1.f, 1.f));
  out_.set(fxmap::dbToGain(fxmap::lin(param(2), -18.f, 18.f)));
  peak_ = slowRise_ = slowFall_ = 0;
  held_ = 0;
}

void TransientFx::process(float* l, float* r, int n) {
  const float sr = static_cast<float>(sr_);
  const int hold = static_cast<int>(kHoldSec * sr);
  const float fall = std::exp(-1.f / (kFallSec * sr));
  const float rise = 1.f - std::exp(-1.f / (kSlowRiseSec * sr));
  const float slowFall = std::exp(-1.f / (kSlowFallSec * sr));
  const float at = fxmap::lin(param(0), -1.f, 1.f), st = fxmap::lin(param(1), -1.f, 1.f);
  const float ot = fxmap::dbToGain(fxmap::lin(param(2), -18.f, 18.f));
  arm(attack_, 0, at, n);
  arm(sustain_, 1, st, n);
  arm(out_, 2, ot, n);
  for (int f = 0; f < n; ++f) {
    const float x = std::max(std::fabs(l[f]), std::fabs(r[f]));
    if (x >= peak_) {
      peak_ = x;
      held_ = hold;
    } else if (held_ > 0) {
      --held_;
    } else {
      peak_ = std::max(x, peak_ * fall);
    }
    // Both copies stay within 15 dB of the peak, so a hit after silence or
    // after a much louder one is shaped like any other.
    slowRise_ += (peak_ - slowRise_) * rise;
    slowRise_ = std::clamp(slowRise_, peak_ / kMaxRatio, peak_);
    slowFall_ = std::clamp(slowFall_ * slowFall, peak_, peak_ * kMaxRatio);
    const float a = attack_.settle(at, smoothCoef_, 1e-5f), s = sustain_.settle(st, smoothCoef_, 1e-5f);
    // The envelopes are continuous wherever the signal is, so the gain needs
    // no smoothing of its own (it would smear the tail's gain into the next hit).
    float gainDb = 0;
    if (a != 0.f) gainDb += a * 20.f * std::log10((peak_ + kEps) / (slowRise_ + kEps));
    if (s != 0.f) gainDb += s * 20.f * std::log10((slowFall_ + kEps) / (peak_ + kEps));
    const float g = fxmap::dbToGain(gainDb) * out_.settle(ot, smoothCoef_, 1e-6f);
    l[f] *= g;
    r[f] *= g;
  }
}

}  // namespace musian

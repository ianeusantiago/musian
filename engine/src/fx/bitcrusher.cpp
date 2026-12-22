#include "fx/bitcrusher.h"

#include <algorithm>

#include "fx/modulation.h"

namespace musian {

BitcrusherFx::BitcrusherFx() {
  setParam(0, 7.f / 15.f);                       // 8 bits
  setParam(1, std::log(4.f) / std::log(50.f));  // 4x
  setParam(2, 0.f);
  setParam(3, 0.5f);  // 0 dB
}

void BitcrusherFx::onReset() {
  rate_.set(param(1));
  out_.set(param(3));
  count_ = 1e9;  // the first sample is taken
  held_[0] = held_[1] = 0;
  hold_ = sr_ / 20;
  fade_ = sr_ / 100;
  quiet_[0] = quiet_[1] = hold_ + fade_;
  seed_ = 0x9E3779B9u;
}

float BitcrusherFx::random() {
  seed_ ^= seed_ << 13;
  seed_ ^= seed_ >> 17;
  seed_ ^= seed_ << 5;
  return static_cast<float>(seed_ >> 8) * (1.f / 16777216.f);
}

float BitcrusherFx::crush(float x, float scale, bool dither) {
  const float noise = dither ? random() - random() : 0.f;  // drawn for silent samples too
  if (x == 0.f) return 0.f;
  return std::clamp(std::round(x * scale + noise), -scale, scale) / scale;
}

float BitcrusherFx::gate(int c, float x) {
  int& q = quiet_[c];
  if (std::fabs(x) >= kAudible) q = 0;
  else if (q < hold_ + fade_) ++q;
  return q <= hold_ ? 1.f : static_cast<float>(hold_ + fade_ - q) / static_cast<float>(fade_);
}

void BitcrusherFx::process(float* l, float* r, int n) {
  const float rt = param(1), ot = param(3);
  const int bits = 1 + std::clamp(static_cast<int>(std::lround(param(0) * 15.f)), 0, 15);
  const float scale = static_cast<float>(1 << (bits - 1));
  const bool dither = param(2) >= 0.5f;
  arm(rate_, 1, rt, n);
  arm(out_, 3, ot, n);
  float lastRate = -1, factor = 1, lastOut = -1, out = 1;
  for (int f = 0; f < n; ++f) {
    const float rate = fxmod::nextSnap(rate_, rt, smoothCoef_);
    if (rate != lastRate) {
      lastRate = rate;
      factor = fxmap::expo(rate, 1.f, 50.f);
    }
    const float o = fxmod::nextSnap(out_, ot, smoothCoef_);
    if (o != lastOut) {
      lastOut = o;
      out = fxmap::dbToGain(fxmap::lin(o, -24.f, 24.f));
    }
    const float gl = gate(0, l[f]), gr = gate(1, r[f]);
    count_ += 1.0;
    if (count_ >= factor) {
      count_ -= factor;
      if (count_ >= 1.0) count_ = 0;  // first sample, or the factor just dropped
      held_[0] = crush(l[f], scale, dither);
      held_[1] = crush(r[f], scale, dither);
    }
    l[f] = held_[0] * out * (dither ? gl : 1.f);
    r[f] = held_[1] * out * (dither ? gr : 1.f);
  }
}

}  // namespace musian

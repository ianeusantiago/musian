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
  seed_ = 0x9E3779B9u;
}

float BitcrusherFx::random() {
  seed_ ^= seed_ << 13;
  seed_ ^= seed_ >> 17;
  seed_ ^= seed_ << 5;
  return static_cast<float>(seed_ >> 8) * (1.f / 16777216.f);
}

float BitcrusherFx::crush(float x, float scale, bool dither) {
  const float noise = dither ? random() - random() : 0.f;  // always drawn: L/R stay in step
  if (x == 0.f) return 0.f;
  return std::clamp(std::round(x * scale + noise), -scale, scale) / scale;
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
    count_ += 1.0;
    if (count_ >= factor) {
      count_ -= factor;
      if (count_ >= 1.0) count_ = 0;  // first sample, or the factor just dropped
      held_[0] = crush(l[f], scale, dither);
      held_[1] = crush(r[f], scale, dither);
    }
    l[f] = held_[0] * out;
    r[f] = held_[1] * out;
  }
}

}  // namespace musian

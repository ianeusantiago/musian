#include "fx/utility.h"

#include "fx/modulation.h"

namespace musian {

namespace {
enum { kGain, kPan, kWidth, kMono, kInvertL, kInvertR, kSwap, kCount };
}

UtilityFx::UtilityFx() {
  setParam(kGain, 0.5f);
  setParam(kPan, 0.5f);
  setParam(kWidth, 0.5f);
}

float UtilityFx::target(int k) const {
  const float v = param(k);
  return k < kMono ? v : (v >= 0.5f ? 1.f : 0.f);
}

void UtilityFx::onReset() {
  for (int k = 0; k < kCount; ++k) s_[k].set(target(k));
}

void UtilityFx::process(float* l, float* r, int n) {
  float t[kCount], v[kCount];
  for (int k = 0; k < kCount; ++k) {
    t[k] = target(k);
    arm(s_[k], k, t[k], n);
  }
  float lastGain = -1, gain = 1;
  for (int f = 0; f < n; ++f) {
    for (int k = 0; k < kCount; ++k) v[k] = fxmod::nextSnap(s_[k], t[k], smoothCoef_);
    if (v[kGain] != lastGain) {
      lastGain = v[kGain];
      gain = fxmap::dbToGain(fxmap::lin(lastGain, -24.f, 24.f));
    }
    float a = l[f], b = r[f];
    // Neutral stages are skipped: x * 1 + y * 0 would not keep every bit.
    if (const float s = v[kSwap]; s != 0.f) {
      const float a0 = a;
      a = a * (1.f - s) + b * s;
      b = b * (1.f - s) + a0 * s;
    }
    if (const float w = 2.f * v[kWidth]; w != 1.f) {
      const float mid = 0.5f * (a + b), side = 0.5f * (a - b) * w;
      a = mid + side;
      b = mid - side;
    }
    a *= 1.f - 2.f * v[kInvertL];
    b *= 1.f - 2.f * v[kInvertR];
    if (const float m = v[kMono]; m != 0.f) {
      const float mid = 0.5f * (a + b);
      a = a * (1.f - m) + mid * m;
      b = b * (1.f - m) + mid * m;
    }
    const float pan = fxmap::lin(v[kPan], -1.f, 1.f);
    if (pan > 0.f) a *= 1.f - pan;
    if (pan < 0.f) b *= 1.f + pan;
    l[f] = a * gain;
    r[f] = b * gain;
  }
}

}  // namespace musian

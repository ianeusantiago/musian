#include "fx/param_eq.h"

#include <algorithm>

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr float kMaxDb = 18.f;
constexpr double kMaxShelfQ = 2.0;
constexpr float kFadeSec = 0.005f;  // each half of a type change
constexpr float kDefaultHz[ParamEqFx::kBands] = {60.f, 150.f, 400.f, 1000.f, 2500.f, 6000.f, 12000.f};

int typeOf(float v01) { return std::clamp(static_cast<int>(std::lround(v01 * 7.f)), 0, 7); }
float gainDb(float v01) { return fxmap::lin(v01, -kMaxDb, kMaxDb); }
}  // namespace

ParamEqFx::ParamEqFx() {
  for (int b = 0; b < kBands; ++b) {
    const int type = b == 0 ? kLowShelf : b == kBands - 1 ? kHighShelf : kBell;
    setParam(b * 4 + 0, static_cast<float>(type) / 7.f);
    setParam(b * 4 + 1, std::log(kDefaultHz[b] / 20.f) / std::log(1000.f));
    setParam(b * 4 + 2, 0.5f);                                         // 0 dB
    setParam(b * 4 + 3, std::log(0.70710678f / 0.1f) / std::log(180.f));  // Q 0.707
  }
  setParam(kOutput, 0.5f);  // 0 dB
}

void ParamEqFx::onReset() {
  for (int i = 0; i < kBands; ++i) {
    Band& b = bands_[i];
    b.type = typeOf(param(i * 4));
    b.freq.set(param(i * 4 + 1));
    b.gain.set(gainDb(param(i * 4 + 2)));
    b.q.set(param(i * 4 + 3));
    b.wet = 1;
    b.lastType = -1;
    b.clear();
  }
  out_.set(fxmap::dbToGain(gainDb(param(kOutput))));
}

float ParamEqFx::smoothedForTest(int k) const {
  if (k == kOutput) return out_.cur;
  const Band& b = bands_[k / 4];
  switch (k % 4) {
    case 1: return b.freq.cur;
    case 2: return b.gain.cur;
    case 3: return b.q.cur;
    default: return param(k);
  }
}

void ParamEqFx::coeffs(Band& b, float freq01, float gain, float q01) const {
  if (b.type == b.lastType && freq01 == b.lastFreq && gain == b.lastGain && q01 == b.lastQ) return;
  b.lastType = b.type;
  b.lastFreq = freq01;
  b.lastGain = gain;
  b.lastQ = q01;
  const double sr = sr_;
  const double fc = std::min(static_cast<double>(fxmap::expo(freq01, 20.f, 20000.f)), 0.49 * sr);
  double g = std::tan(kPi * fc / sr);
  double q = static_cast<double>(fxmap::expo(q01, 0.1f, 18.f));
  if (b.type == kLowShelf || b.type == kHighShelf) q = std::min(q, kMaxShelfQ);
  double k = 1.0 / q;
  const double A = std::pow(10.0, static_cast<double>(gain) / 40.0);
  switch (b.type) {
    case kLowPass: b.m0 = 0; b.m1 = 0; b.m2 = 1; break;
    case kHighPass: b.m0 = 1; b.m1 = -k; b.m2 = -1; break;
    case kBandPass: b.m0 = 0; b.m1 = k; b.m2 = 0; break;
    case kNotch: b.m0 = 1; b.m1 = -k; b.m2 = 0; break;
    case kLowShelf:
      g /= std::sqrt(A);
      b.m0 = 1; b.m1 = k * (A - 1); b.m2 = A * A - 1;
      break;
    case kHighShelf:
      g *= std::sqrt(A);
      b.m0 = A * A; b.m1 = k * (1 - A) * A; b.m2 = 1 - A * A;
      break;
    default:  // bell
      k /= A;
      b.m0 = 1; b.m1 = k * (A * A - 1); b.m2 = 0;
      break;
  }
  b.a1 = 1.0 / (1.0 + g * (g + k));
  b.a2 = g * b.a1;
  b.a3 = g * b.a2;
}

void ParamEqFx::processBand(int index, float* l, float* r, int n) {
  Band& b = bands_[index];
  const int p = index * 4;
  const int want = typeOf(param(p));
  const float ft = param(p + 1), gt = gainDb(param(p + 2)), qt = param(p + 3);
  arm(b.freq, p + 1, ft, n);
  arm(b.gain, p + 2, gt, n);
  arm(b.q, p + 3, qt, n);
  auto still = [](const Smooth& s, float target) { return s.left == 0 && s.cur == target; };
  if (b.type == want && b.wet >= 1.f && still(b.freq, ft) && still(b.gain, gt) && still(b.q, qt) &&
      (want == kOff || (want >= kLowShelf && gt == 0.f))) {
    b.clear();
    return;  // settled and neutral
  }
  const float fade = 1.f / (kFadeSec * static_cast<float>(sr_));
  float* ch[2] = {l, r};
  for (int f = 0; f < n; ++f) {
    const float freq = b.freq.settle(ft, smoothCoef_, 1e-6f);
    const float gain = b.gain.settle(gt, smoothCoef_, 1e-4f);
    const float q = b.q.settle(qt, smoothCoef_, 1e-6f);
    const bool gainType = b.type >= kLowShelf;
    const bool idle = b.type == kOff || (gainType && gain == 0.f && gt == 0.f && b.gain.left == 0);
    if (b.type != want) {
      b.wet = idle ? 0.f : b.wet - fade;
      if (b.wet <= 0.f) {
        b.wet = 0;
        b.type = want;
        b.clear();
      }
    } else if (b.wet < 1.f) {
      b.wet = std::min(1.f, b.wet + fade);
    }
    if (idle) {
      b.clear();
      continue;
    }
    if (b.type == kOff) continue;
    coeffs(b, freq, gain, q);
    for (int c = 0; c < 2; ++c) {
      const double x = ch[c][f];
      const double v3 = x - b.ic2[c];
      const double v1 = b.a1 * b.ic1[c] + b.a2 * v3;
      const double v2 = b.ic2[c] + b.a2 * b.ic1[c] + b.a3 * v3;
      b.ic1[c] = 2 * v1 - b.ic1[c];
      b.ic2[c] = 2 * v2 - b.ic2[c];
      const double y = b.m0 * x + b.m1 * v1 + b.m2 * v2;
      ch[c][f] = static_cast<float>(b.wet < 1.f ? x + (y - x) * static_cast<double>(b.wet) : y);
    }
  }
}

void ParamEqFx::process(float* l, float* r, int n) {
  if (takeSettle())
    for (int b = 0; b < kBands; ++b) {
      bands_[b].type = typeOf(param(b * 4));
      bands_[b].wet = 1.f;
      bands_[b].clear();
    }
  for (int b = 0; b < kBands; ++b) processBand(b, l, r, n);
  const float ot = fxmap::dbToGain(gainDb(param(kOutput)));
  arm(out_, kOutput, ot, n);
  for (int f = 0; f < n; ++f) {
    const float g = out_.settle(ot, smoothCoef_, 1e-6f);
    l[f] *= g;
    r[f] *= g;
  }
}

}  // namespace musian

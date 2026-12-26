#include "fx/saturation.h"

#include <algorithm>

#include "fx/modulation.h"

namespace musian {

namespace {
// Half-band IIR: 69 dB rejection, pass band up to 0.48 of the base rate, about
// 1.1 samples of delay at low frequencies.
constexpr float kA[4] = {0.07711507983241622f, 0.4820706250610472f, 0.7968204713315797f, 0.9412514277740471f};
constexpr float kB[4] = {0.2659685265210946f, 0.6651041532634957f, 0.8841015085506159f, 0.9820054141886075f};

float allpass(const float (&c)[4], float (&x)[4], float (&y)[4], float v) {
  for (int k = 0; k < 4; ++k) {
    const float o = c[k] * (v - y[k]) + x[k];
    x[k] = v;
    y[k] = o;
    v = o;
  }
  return v;
}

// Ends a decaying state: under flush-to-zero it would stick near 1e-35.
float settle(float v) { return std::fabs(v) < 1e-20f ? 0.f : v; }

// All have unity gain for small signals.
float shapeSample(int type, float x) {
  switch (type) {
    case 0: return x / std::sqrt(1.f + x * x);  // tape: gentle, symmetrical
    case 1: {                                   // tube: biased, even harmonics
      constexpr float kBias = 0.4f, kTanhBias = 0.379948962f;
      return (std::tanh(x + kBias) - kTanhBias) / (1.f - kTanhBias * kTanhBias);
    }
    case 2: {  // soft clip: cubic up to 1.5, then flat
      const float c = std::clamp(x, -1.5f, 1.5f);
      return c - c * c * c * (4.f / 27.f);
    }
    default: return std::clamp(x, -1.f, 1.f);  // hard clip
  }
}
}  // namespace

SaturationFx::SaturationFx() {
  setParam(0, 1.f / 3.f);  // 12 dB
  setParam(1, 0.f);        // tape
  setParam(2, 0.5f);       // flat
  setParam(3, 0.375f);     // -6 dB
}

int SaturationFx::shape() const { return std::clamp(static_cast<int>(std::lround(param(1) * 3.f)), 0, 3); }

void SaturationFx::onReset() {
  for (auto& c : ch_) c = Channel{};
  for (auto& d : dry_) d = HalfBand{};
  drive_.set(param(0));
  tone_.set(param(2));
  out_.set(param(3));
  for (int k = 0; k < kTypes; ++k) weight_[k].set(k == shape() ? 1.f : 0.f);
}

void SaturationFx::process(float* l, float* r, int n) {
  const float dt = param(0), tt = param(2), ot = param(3);
  const int type = shape();
  arm(drive_, 0, dt, n);
  arm(tone_, 2, tt, n);
  arm(out_, 3, ot, n);
  if (takeSettle())
    for (int k = 0; k < kTypes; ++k) weight_[k].set(k == type ? 1.f : 0.f);
  const float dcCoef = fxmod::poleCoef(1.f / (6.28318531f * 5.f), sr_);  // 5 Hz
  float* const io[2] = {l, r};
  float lastDrive = -1, drive = 1, lastTone = -1, low = 1, high = 1, tiltCoef = 1, lastOut = -1, out = 1;
  float w[kTypes];
  const auto shaped = [&w](float x) {
    float y = 0;
    for (int k = 0; k < kTypes; ++k)
      if (w[k] != 0.f) y += w[k] * shapeSample(k, x);
    return y;
  };
  for (int f = 0; f < n; ++f) {
    const float d = fxmod::nextSnap(drive_, dt, smoothCoef_);
    if (d != lastDrive) {
      lastDrive = d;
      drive = fxmap::dbToGain(fxmap::lin(d, 0.f, 36.f));
    }
    const float t = fxmod::nextSnap(tone_, tt, smoothCoef_);
    if (t != lastTone) {
      lastTone = t;
      high = fxmap::dbToGain(fxmap::lin(t, -6.f, 6.f));
      low = 1.f / high;
      // Bilinear one-pole; its corner moves with the gain to keep 1 kHz at unity.
      const float g = std::tan(3.14159265f * 1000.f * high / static_cast<float>(sr_));
      tiltCoef = g / (1.f + g);
    }
    const float o = fxmod::nextSnap(out_, ot, smoothCoef_);
    if (o != lastOut) {
      lastOut = o;
      out = fxmap::dbToGain(fxmap::lin(o, -24.f, 24.f));
    }
    for (int k = 0; k < kTypes; ++k)  // changing the type crossfades the curves
      w[k] = fxmod::nextSnap(weight_[k], k == type ? 1.f : 0.f, smoothCoef_);
    for (int c = 0; c < 2; ++c) {
      Channel& s = ch_[c];
      const float x = io[c][f] * drive;
      const float y0 = shaped(allpass(kA, s.up.xa, s.up.ya, x));
      const float y1 = shaped(allpass(kB, s.up.xb, s.up.yb, x));
      const float y = 0.5f * (allpass(kA, s.down.xa, s.down.ya, y1) + allpass(kB, s.down.xb, s.down.yb, y0));
      s.dc = settle(s.dc + dcCoef * (y - s.dc));
      const float v = y - s.dc;
      const float step = tiltCoef * (v - s.lp), lp = s.lp + step;
      s.lp = settle(lp + step);
      io[c][f] = (lp * low + (v - lp) * high) * out;
    }
  }
}

// Up and down sampling in a row is, for a linear shaper, exactly the all-pass
// A(z)B(z) at the base rate.
void SaturationFx::alignDry(float* l, float* r, int n) {
  float* const io[2] = {l, r};
  for (int c = 0; c < 2; ++c) {
    HalfBand& s = dry_[c];
    for (int f = 0; f < n; ++f) io[c][f] = allpass(kA, s.xa, s.ya, allpass(kB, s.xb, s.yb, io[c][f]));
  }
}

}  // namespace musian

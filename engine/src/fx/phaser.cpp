#include "fx/phaser.h"

namespace musian {

namespace {
constexpr float kPi = 3.14159265358979f;
}

PhaserFx::PhaserFx() {
  setParam(0, std::log(10.f) / std::log(160.f));  // 0.5 Hz
  setParam(1, 0.5f);
  setParam(2, std::log(8.f) / std::log(40.f));  // 800 Hz
  setParam(3, 0.2f);                            // 4 stages
  setParam(4, 0.4f / 0.95f);
  setParam(5, 0.5f);  // 90 degrees
}

int PhaserFx::stageStep() const { return std::clamp(static_cast<int>(std::lround(param(3) * 5.f)), 0, 5); }

void PhaserFx::onReset() {
  for (auto& c : ch_) c = Channel{};
  lfo_.reset();
  rate_.set(param(0));
  depth_.set(param(1));
  centre_.set(param(2));
  fb_.set(param(4));
  phase_.set(param(5));
  for (int k = 0; k < kStages / 2; ++k) tap_[k].set(k == stageStep() ? 1.f : 0.f);
}

void PhaserFx::process(float* l, float* r, int n) {
  const float rt = param(0), dt = param(1), ct = param(2), ft = param(4), pt = param(5);
  const int step = stageStep();
  arm(rate_, 0, rt, n);
  arm(depth_, 1, dt, n);
  arm(centre_, 2, ct, n);
  arm(fb_, 4, ft, n);
  arm(phase_, 5, pt, n);
  if (takeSettle())
    for (int k = 0; k < kStages / 2; ++k) tap_[k].set(k == step ? 1.f : 0.f);
  float* const io[2] = {l, r};
  float lastRate = -1, hz = 0;
  float w[kStages / 2];
  for (int f = 0; f < n; ++f) {
    const float rate = fxmod::nextSnap(rate_, rt, smoothCoef_);
    if (rate != lastRate) {
      lastRate = rate;
      hz = fxmap::expo(rate, fxmod::kLfoLo, fxmod::kLfoHi);
    }
    const float octaves = 2.f * fxmod::nextSnap(depth_, dt, smoothCoef_);
    const float centre = fxmod::nextSnap(centre_, ct, smoothCoef_);
    const float fb = 0.95f * fxmod::nextSnap(fb_, ft, smoothCoef_);
    const float offset = 0.5f * fxmod::nextSnap(phase_, pt, smoothCoef_);
    // Resonant peaks reach 1/(1-fb); the drive into the loop makes up half of that in dB.
    const float in = std::sqrt(1.f - fb);
    // The whole chain always runs; changing the stage count crossfades its taps.
    for (int k = 0; k < kStages / 2; ++k)
      w[k] = fxmod::nextSnap(tap_[k], k == step ? 1.f : 0.f, smoothCoef_);
    // 100 * 40^centre Hz, shifted by the LFO in octaves (at most 16 kHz).
    const float log2Hz = std::log2(100.f) + centre * std::log2(40.f);
    for (int c = 0; c < 2; ++c) {
      Channel& s = ch_[c];
      const float fc = std::exp2(log2Hz + octaves * lfo_.at(c == 0 ? 0.f : offset));
      const float t = std::tan(kPi * fc / static_cast<float>(sr_));
      const float a = (t - 1.f) / (t + 1.f);
      const float u = in * io[c][f] + fxmod::softLimit(fb * s.out);
      float v = u, out = 0;
      for (int k = 0; k < kStages; ++k) {
        const float y = a * v + s.s[k];
        s.s[k] = v - a * y;
        v = y;
        if (k & 1) out += w[k >> 1] * v;
      }
      s.out = out;
      io[c][f] = 0.5f * (u + out);
    }
    lfo_.advance(hz, sr_);
  }
}

}  // namespace musian

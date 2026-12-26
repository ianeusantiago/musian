#include "fx/chorus.h"

namespace musian {

namespace {
// Per voice: LFO offset (cycles) and base delay ratio, so voices stay apart at rest.
constexpr float kPhase[4] = {0.f, 0.5f, 0.25f, 0.75f};
constexpr float kRatio[4] = {1.f, 1.21f, 0.9f, 1.1f};
constexpr float kDepthMs = 4.f;
}  // namespace

ChorusFx::ChorusFx() {
  setParam(0, std::log(16.f) / std::log(160.f));  // 0.8 Hz
  setParam(1, 0.5f);
  setParam(2, 10.f / 35.f);  // 15 ms
  setParam(3, 1.f / 3.f);    // 2 voices
  setParam(4, 1.f);
  setParam(5, 0.5f);
}

void ChorusFx::onPrepare() {
  for (auto& b : buf_) b.allocate(static_cast<int>(0.055f * static_cast<float>(sr_)));  // > 40 * 1.21 + 4 ms
}

int ChorusFx::voices() const { return 1 + std::clamp(static_cast<int>(std::lround(param(3) * 3.f)), 0, 3); }

void ChorusFx::onReset() {
  for (auto& b : buf_) b.clear();
  lfo_.reset();
  rate_.set(param(0));
  depth_.set(param(1));
  delay_.set(param(2));
  spread_.set(param(4));
  mix_.set(param(5));
  for (int v = 0; v < kVoices; ++v) gain_[v].set(v < voices() ? 1.f : 0.f);
}

void ChorusFx::process(float* l, float* r, int n) {
  const float rt = param(0), dt = param(1), tt = param(2), st = param(4), mt = param(5);
  const int count = voices();
  arm(rate_, 0, rt, n);
  arm(depth_, 1, dt, n);
  arm(delay_, 2, tt, n);
  arm(spread_, 4, st, n);
  arm(mix_, 5, mt, n);
  if (takeSettle())
    for (int v = 0; v < kVoices; ++v) gain_[v].set(v < count ? 1.f : 0.f);
  const float glide = fxmod::poleCoef(0.05f, sr_);  // anything that moves the taps
  const float ms = 0.001f * static_cast<float>(sr_);
  float lastRate = -1, hz = 0;
  for (int f = 0; f < n; ++f) {
    const float rate = fxmod::nextSnap(rate_, rt, smoothCoef_);
    if (rate != lastRate) {
      lastRate = rate;
      hz = fxmap::expo(rate, fxmod::kLfoLo, fxmod::kLfoHi);
    }
    const float depth = depth_.next(dt, glide) * kDepthMs * ms;
    const float base = fxmap::lin(delay_.next(tt, glide), 5.f, 40.f) * ms;
    const float offset = 0.25f * spread_.next(st, glide);
    const float mix = fxmod::nextSnap(mix_, mt, smoothCoef_);
    float wl = 0, wr = 0, sum = 0;
    for (int v = 0; v < kVoices; ++v) {
      const float g = fxmod::nextSnap(gain_[v], v < count ? 1.f : 0.f, smoothCoef_);
      if (g == 0.f) continue;
      sum += g;
      wl += g * buf_[0].read(base * kRatio[v] + depth * lfo_.at(kPhase[v]));
      wr += g * buf_[1].read(base * kRatio[v] + depth * lfo_.at(kPhase[v] + offset));
    }
    const float norm = mix / std::sqrt(sum);  // voice 0 always sounds: sum >= 1
    lfo_.advance(hz, sr_);
    buf_[0].push(l[f]);
    buf_[1].push(r[f]);
    l[f] = l[f] * (1.f - mix) + wl * norm;
    r[f] = r[f] * (1.f - mix) + wr * norm;
  }
}

}  // namespace musian

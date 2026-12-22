#include "fx/flanger.h"

namespace musian {

namespace {
constexpr float kDepthMs = 5.f;
}

FlangerFx::FlangerFx() {
  setParam(0, std::log(6.f) / std::log(160.f));  // 0.3 Hz
  setParam(1, 0.6f);
  setParam(2, 0.5f);          // 1 ms
  setParam(3, 1.45f / 1.9f);  // +50 %
  setParam(4, 0.5f);          // 90 degrees
}

void FlangerFx::onPrepare() {
  for (auto& b : buf_) b.allocate(static_cast<int>(0.016f * static_cast<float>(sr_)));  // > 10 + 5 ms
}

void FlangerFx::onReset() {
  for (auto& b : buf_) b.clear();
  lfo_.reset();
  rate_.set(param(0));
  depth_.set(param(1));
  delay_.set(param(2));
  fb_.set(param(3));
  phase_.set(param(4));
}

void FlangerFx::process(float* l, float* r, int n) {
  const float rt = param(0), dt = param(1), tt = param(2), ft = param(3), pt = param(4);
  arm(rate_, 0, rt, n);
  arm(depth_, 1, dt, n);
  arm(delay_, 2, tt, n);
  arm(fb_, 3, ft, n);
  arm(phase_, 4, pt, n);
  const float glide = fxmod::poleCoef(0.05f, sr_);  // anything that moves the tap
  const float ms = 0.001f * static_cast<float>(sr_);
  float lastRate = -1, hz = 0, lastDelay = -1, base = 0;
  for (int f = 0; f < n; ++f) {
    const float rate = fxmod::nextSnap(rate_, rt, smoothCoef_);
    if (rate != lastRate) {
      lastRate = rate;
      hz = fxmap::expo(rate, fxmod::kLfoLo, fxmod::kLfoHi);
    }
    const float delay = delay_.next(tt, glide);
    if (delay != lastDelay) {
      lastDelay = delay;
      base = fxmap::expo(delay, 0.1f, 10.f) * ms;
    }
    const float sweep = 0.5f * kDepthMs * ms * depth_.next(dt, glide);
    const float fb = fxmap::lin(fxmod::nextSnap(fb_, ft, smoothCoef_), -0.95f, 0.95f);
    const float offset = 0.5f * phase_.next(pt, glide);
    const float yl = buf_[0].read(base + sweep * (1.f + lfo_.at(0.f)));
    const float yr = buf_[1].read(base + sweep * (1.f + lfo_.at(offset)));
    lfo_.advance(hz, sr_);
    buf_[0].push(l[f] + fxmod::softLimit(fb * yl));
    buf_[1].push(r[f] + fxmod::softLimit(fb * yr));
    l[f] = 0.5f * (l[f] + yl);
    r[f] = 0.5f * (r[f] + yr);
  }
}

}  // namespace musian

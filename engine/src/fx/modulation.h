#pragma once

#include <algorithm>
#include <cmath>
#include <vector>

#include "fx/effect.h"

namespace musian::fxmod {

constexpr float kLfoLo = 0.05f, kLfoHi = 8.f;  // Hz, shared by the LFO effects

// Free-running sine LFO: phase in cycles, advances once per sample.
struct Lfo {
  double phase = 0;
  void reset() { phase = 0; }
  void advance(float hz, int sampleRate) {
    phase += static_cast<double>(hz) / sampleRate;
    if (phase >= 1.0) phase -= 1.0;
  }
  float at(float offsetCycles) const {
    return static_cast<float>(std::sin(6.283185307179586 * (phase + static_cast<double>(offsetCycles))));
  }
};

// Next smoothed value; lands exactly on the target once within 1e-4, so exact
// settings (unity gain, full mono...) are reached and not just approached.
template <class S>
float nextSnap(S& s, float target, float coef) {
  const float v = s.next(target, coef);
  if (s.left == 0 && std::fabs(target - v) < 1e-4f) s.cur = target;
  return s.cur;
}

// One-pole coefficient for a time constant in seconds.
inline float poleCoef(float seconds, int sampleRate) {
  return 1.f - std::exp(-1.f / (seconds * static_cast<float>(sampleRate)));
}

// Bounds a feedback signal to +-2; identity up to +-1.
inline float softLimit(float v) {
  const float a = std::fabs(v);
  return a <= 1.f ? v : std::copysign(1.f + std::tanh(a - 1.f), v);
}

// Delay line with 4-point Hermite interpolation. read(d) comes before push()
// in each sample: d samples behind the one about to be pushed, d >= 3.
class DelayLine {
 public:
  void allocate(int maxDelay) { b_.assign(static_cast<size_t>(maxDelay) + 4, 0.f); }
  void clear() {
    std::fill(b_.begin(), b_.end(), 0.f);
    w_ = 0;
  }
  void push(float v) {
    b_[static_cast<size_t>(w_)] = v;
    if (++w_ == size()) w_ = 0;
  }
  float read(float d) const {
    const int whole = static_cast<int>(d);
    const float t = d - static_cast<float>(whole);  // towards older samples
    const float a = tap(whole - 1), b = tap(whole), c = tap(whole + 1), e = tap(whole + 2);
    const float c1 = 0.5f * (c - a);
    const float c2 = a - 2.5f * b + 2.f * c - 0.5f * e;
    const float c3 = 0.5f * (e - a) + 1.5f * (b - c);
    return ((c3 * t + c2) * t + c1) * t + b;
  }

 private:
  int size() const { return static_cast<int>(b_.size()); }
  float tap(int d) const {
    const int i = w_ - d;
    return b_[static_cast<size_t>(i < 0 ? i + size() : i)];
  }
  std::vector<float> b_;
  int w_ = 0;
};

}  // namespace musian::fxmod

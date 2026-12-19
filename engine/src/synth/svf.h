#pragma once

#include <algorithm>
#include <cmath>

#include "synth/synth_params.h"

namespace musian::synth {

// Topology-preserving state-variable filter (trapezoidal), one channel.
// Stable for any cutoff below Nyquist and any Q > 0. BP is peak-normalised.
struct Svf {
  float ic1 = 0, ic2 = 0;
  float k = 2.f, a1 = 1.f, a2 = 0.f, a3 = 0.f;

  void set(float hz, float q, int sampleRate) {
    const float fc = std::clamp(hz, 10.f, 0.45f * static_cast<float>(sampleRate));
    const float g = std::tan(3.14159265f * fc / static_cast<float>(sampleRate));
    k = 1.f / std::max(0.1f, q);
    a1 = 1.f / (1.f + g * (g + k));
    a2 = g * a1;
    a3 = g * a2;
  }
  float process(float v0, int type) {
    const float v3 = v0 - ic2;
    const float v1 = a1 * ic1 + a2 * v3;
    const float v2 = ic2 + a2 * ic1 + a3 * v3;
    ic1 = 2.f * v1 - ic1;
    ic2 = 2.f * v2 - ic2;
    switch (type) {
      case kFilterHp: return v0 - k * v1 - v2;
      case kFilterBp: return k * v1;
      default: return v2;
    }
  }
  void reset() { ic1 = ic2 = 0.f; }
};

}  // namespace musian::synth

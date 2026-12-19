#pragma once

#include <array>
#include <cmath>
#include <cstdint>

#include "synth/synth_params.h"

namespace musian::synth {

// 4096-point sine table (+1 guard) for cheap linear-interpolated sines.
// Built on first use; SynthEngine's constructor touches it on the control thread.
inline const std::array<float, 4097>& sineTable() {
  static const std::array<float, 4097> t = [] {
    std::array<float, 4097> a{};
    for (int i = 0; i <= 4096; ++i) a[static_cast<size_t>(i)] = static_cast<float>(std::sin(2.0 * 3.14159265358979323846 * i / 4096.0));
    return a;
  }();
  return t;
}
inline float sineAt(double phase01) {
  const double x = phase01 * 4096.0;
  const int i = static_cast<int>(x);
  const float f = static_cast<float>(x - i);
  const auto& t = sineTable();
  return t[static_cast<size_t>(i)] + (t[static_cast<size_t>(i) + 1] - t[static_cast<size_t>(i)]) * f;
}

// PolyBLEP residual for a unit step at phase 0 (t in [0,1), dt = phase increment).
inline float polyBlep(double t, double dt) {
  if (t < dt) {
    const double x = t / dt;
    return static_cast<float>(x + x - x * x - 1.0);
  }
  if (t > 1.0 - dt) {
    const double x = (t - 1.0) / dt;
    return static_cast<float>(x * x + x + x + 1.0);
  }
  return 0.f;
}

struct OscState {
  double phase = 0;   // 0..1
  float tri = -1.f;   // triangle integrator (starts at its trough for phase 0)
};

// One sample of `wave` at increment dt (cycles per sample, < 0.5), then advances.
// Saw/square are PolyBLEP band-limited; the triangle integrates the
// band-limited square (slightly leaky, so it stays centred).
inline float oscStep(int wave, OscState& o, double dt, uint32_t& rng) {
  const double p = o.phase;
  float y;
  switch (wave) {
    case kWaveSine: y = sineAt(p); break;
    case kWaveSaw: y = static_cast<float>(2.0 * p - 1.0) - polyBlep(p, dt); break;
    case kWaveSquare:
    case kWaveTriangle: {
      double q = p + 0.5;
      if (q >= 1.0) q -= 1.0;
      float sq = (p < 0.5 ? 1.f : -1.f) + polyBlep(p, dt) - polyBlep(q, dt);
      if (wave == kWaveSquare) {
        y = sq;
      } else {
        o.tri = o.tri * 0.9995f + static_cast<float>(4.0 * dt) * sq;
        y = o.tri;
      }
      break;
    }
    default:  // noise (xorshift32)
      rng ^= rng << 13;
      rng ^= rng >> 17;
      rng ^= rng << 5;
      y = static_cast<float>(static_cast<int32_t>(rng)) * (1.f / 2147483648.f);
      break;
  }
  double n = p + dt;
  if (n >= 1.0) n -= 1.0;
  o.phase = n;
  return y;
}

}  // namespace musian::synth

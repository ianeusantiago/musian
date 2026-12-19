#pragma once

#include <algorithm>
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

// Above this increment (~1.5 kHz at 48 kHz) saw/square/triangle are built
// additively from their partials below Nyquist (Chebyshev recurrence on one
// table sine/cosine), so high notes are alias-free. Partials fade out between
// 0.40 and 0.46 of the sample rate so none pops in or out as the pitch moves.
constexpr double kAdditiveDt = 1.0 / 32.0;
inline float additiveWave(int wave, double p, double dt) {
  double q = p + 0.25;
  if (q >= 1.0) q -= 1.0;
  const float s1 = sineAt(p), c1 = sineAt(q), twoC = 2.f * c1;
  float sPrev = 0.f, sCur = s1, cPrev = 1.f, cCur = c1, sum = 0.f;
  const int kMax = std::min(32, static_cast<int>(0.46 / dt));  // dt > 1/32
  const int kFull = static_cast<int>(0.40 / dt);
  const bool saw = wave == kWaveSaw, square = wave == kWaveSquare;
  for (int k = 1; k <= kMax; ++k) {
    const float inv = 1.f / static_cast<float>(k);
    float t = saw ? sCur * inv : (k & 1) ? (square ? sCur * inv : cCur * inv * inv) : 0.f;
    if (k > kFull) t *= static_cast<float>((0.46 - k * dt) / 0.06);
    sum += t;
    const float sN = twoC * sCur - sPrev, cN = twoC * cCur - cPrev;
    sPrev = sCur;
    sCur = sN;
    cPrev = cCur;
    cCur = cN;
  }
  constexpr float kPiF = 3.14159265f;
  if (wave == kWaveSaw) return -2.f / kPiF * sum;
  if (wave == kWaveSquare) return 4.f / kPiF * sum;
  return -8.f / (kPiF * kPiF) * sum;  // triangle: -1 at phase 0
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
  if (dt > kAdditiveDt && (wave == kWaveSaw || wave == kWaveSquare || wave == kWaveTriangle)) {
    y = additiveWave(wave, p, dt);
    if (wave == kWaveTriangle) o.tri = y;  // integrator resumes from here below the threshold
    double n = p + dt;
    if (n >= 1.0) n -= 1.0;
    o.phase = n;
    return y;
  }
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

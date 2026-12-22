#pragma once

#include <algorithm>
#include <cmath>

namespace musian {

// RBJ "Audio EQ Cookbook" biquads (normalized a0 = 1). Coefficients are
// computed on the control thread; process() is real-time safe.
struct BiquadCoeffs {
  double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
};

struct BiquadState {
  double z1 = 0, z2 = 0;
  // Transposed direct form II, in double (stable near Nyquist / at 20 Hz).
  double process(const BiquadCoeffs& c, double x) {
    const double y = c.b0 * x + z1;
    z1 = c.b1 * x - c.a1 * y + z2;
    z2 = c.b2 * x - c.a2 * y;
    return y;
  }
};

namespace biquad {
constexpr double kPi = 3.14159265358979323846;

inline double clampFreq(double f, double rate) { return std::clamp(f, 10.0, 0.45 * rate); }

inline BiquadCoeffs normalize(double b0, double b1, double b2, double a0, double a1, double a2) {
  return {b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
}

// Shelves use slope S = 1 (Q 0.707), or the given Q when it is > 0.
inline double shelfAlpha(double w, double q) {
  return q > 0 ? std::sin(w) / (2 * q) : std::sin(w) / 2 * std::sqrt(2.0);
}

inline BiquadCoeffs lowShelf(double f, double gainDb, double rate, double q = 0) {
  const double A = std::pow(10.0, gainDb / 40.0);
  const double w = 2 * kPi * clampFreq(f, rate) / rate;
  const double cw = std::cos(w), alpha = shelfAlpha(w, q);
  const double sa = 2 * std::sqrt(A) * alpha;
  return normalize(A * ((A + 1) - (A - 1) * cw + sa), 2 * A * ((A - 1) - (A + 1) * cw),
                   A * ((A + 1) - (A - 1) * cw - sa), (A + 1) + (A - 1) * cw + sa,
                   -2 * ((A - 1) + (A + 1) * cw), (A + 1) + (A - 1) * cw - sa);
}

inline BiquadCoeffs highShelf(double f, double gainDb, double rate, double q = 0) {
  const double A = std::pow(10.0, gainDb / 40.0);
  const double w = 2 * kPi * clampFreq(f, rate) / rate;
  const double cw = std::cos(w), alpha = shelfAlpha(w, q);
  const double sa = 2 * std::sqrt(A) * alpha;
  return normalize(A * ((A + 1) + (A - 1) * cw + sa), -2 * A * ((A - 1) + (A + 1) * cw),
                   A * ((A + 1) + (A - 1) * cw - sa), (A + 1) - (A - 1) * cw + sa,
                   2 * ((A - 1) - (A + 1) * cw), (A + 1) - (A - 1) * cw - sa);
}

inline BiquadCoeffs peak(double f, double gainDb, double q, double rate) {
  const double A = std::pow(10.0, gainDb / 40.0);
  const double w = 2 * kPi * clampFreq(f, rate) / rate;
  const double cw = std::cos(w), alpha = std::sin(w) / (2 * q);
  return normalize(1 + alpha * A, -2 * cw, 1 - alpha * A, 1 + alpha / A, -2 * cw, 1 - alpha / A);
}
}  // namespace biquad

}  // namespace musian

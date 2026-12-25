#include "core/spectrum.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr int kPad = 2;  // zero padding: the curve between two bins is then close to a parabola in dB
}  // namespace

void SpectrumAnalyzer::plan(int size) {
  if (size == size_) return;
  size_ = size;
  const int m = size * kPad;
  window_.resize(static_cast<size_t>(size));
  for (int i = 0; i < size; ++i)  // a sine of amplitude 1 peaks at 1
    window_[static_cast<size_t>(i)] = static_cast<float>((1.0 - std::cos(2 * kPi * i / size)) * 2.0 / size);
  twiddle_.resize(static_cast<size_t>(m / 2));
  for (int i = 0; i < m / 2; ++i)
    twiddle_[static_cast<size_t>(i)] = {static_cast<float>(std::cos(2 * kPi * i / m)),
                                        static_cast<float>(-std::sin(2 * kPi * i / m))};
  reversed_.assign(static_cast<size_t>(m), 0);
  for (int i = 1; i < m; ++i)
    reversed_[static_cast<size_t>(i)] = (reversed_[static_cast<size_t>(i >> 1)] >> 1) | ((i & 1) ? m >> 1 : 0);
  x_.resize(static_cast<size_t>(m));
  power_.resize(static_cast<size_t>(m / 2 + 1));
}

void SpectrumAnalyzer::fft() {
  const int m = size_ * kPad;
  std::complex<float>* const x = x_.data();
  const std::complex<float>* const w = twiddle_.data();
  for (int len = 2; len <= m; len <<= 1) {
    const int half = len / 2, step = m / len;
    for (int i = 0; i < m; i += len)
      for (int k = 0; k < half; ++k) {
        const float wr = w[k * step].real(), wi = w[k * step].imag();
        const float br = x[i + k + half].real(), bi = x[i + k + half].imag();
        const float tr = br * wr - bi * wi, ti = br * wi + bi * wr;
        const float ar = x[i + k].real(), ai = x[i + k].imag();
        x[i + k] = {ar + tr, ai + ti};
        x[i + k + half] = {ar - tr, ai - ti};
      }
  }
}

bool SpectrumAnalyzer::compute(const float* lr, int size, int sampleRate, float* db, int bins) {
  if (!lr || !db || !validSize(size) || sampleRate <= 0 || bins < 2 || bins > 4096) return false;
  plan(size);
  const int m = size * kPad, top = m / 2;
  // Left in the real part, right in the imaginary one: one transform for both.
  std::fill(x_.begin(), x_.end(), std::complex<float>{});
  for (int i = 0; i < size; ++i) {
    const float w = window_[static_cast<size_t>(i)];
    x_[static_cast<size_t>(reversed_[static_cast<size_t>(i)])] = {lr[i * 2] * w, lr[i * 2 + 1] * w};
  }
  fft();
  for (int k = 0; k <= top; ++k) {
    const std::complex<float> a = x_[static_cast<size_t>(k)], b = std::conj(x_[static_cast<size_t>((m - k) % m)]);
    power_[static_cast<size_t>(k)] = 0.25f * std::max(std::norm(a + b), std::norm(a - b));
  }

  const auto level = [&](int k) {
    k = std::abs(k);
    if (k > top) k = 2 * top - k;
    return 10.f * std::log10(std::max(power_[static_cast<size_t>(k)], 1e-20f));
  };
  // The highest point of the curve through bin k and its neighbours, k within
  // half a bin, inside [lo, hi].
  const auto around = [&](int k, double lo, double hi) {
    const double a = level(k - 1), b = level(k), c = level(k + 1);
    const double curve = 0.5 * (a + c) - b, slope = 0.5 * (c - a);
    const double from = std::clamp(lo - k, -0.5, 0.5), to = std::clamp(hi - k, -0.5, 0.5);
    const auto at = [&](double t) { return b + t * (slope + t * curve); };
    double v = std::max(at(from), at(to));
    if (curve < 0.0)
      if (const double t = -slope / (2 * curve); t > from && t < to) v = std::max(v, at(t));
    return v;
  };
  const double perHz = static_cast<double>(m) / sampleRate;
  const double half = std::pow(kMaxHz / kMinHz, 0.5 / (bins - 1));
  for (int b = 0; b < bins; ++b) {
    const double centre = kMinHz * std::pow(kMaxHz / kMinHz, static_cast<double>(b) / (bins - 1)) * perHz;
    const double lo = centre / half, hi = std::min(centre * half, static_cast<double>(top));
    double v = kFloorDb;
    if (lo < top) {
      const int k0 = static_cast<int>(std::lround(lo)), k1 = static_cast<int>(std::lround(hi));
      if (k1 - k0 <= 3) {
        for (int k = k0; k <= k1; ++k) v = std::max(v, around(k, lo, hi));
      } else {
        const auto first = power_.begin() + k0;
        v = std::max(v, around(static_cast<int>(std::max_element(first, power_.begin() + k1 + 1) - power_.begin()), lo, hi));
      }
    }
    db[b] = static_cast<float>(v);
  }
  return true;
}

}  // namespace musian

#include "instruments/wavetables.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kFadeFrom = 0.87;  // of the limit: neighbouring levels are closer than this

// Sine amplitude of partial k: sine sin(2 pi p); triangle 0 up to 1 at 1/4;
// square +1 then -1; saw 2p - 1; rounded saw: the saw through a gentle low-pass.
double partial(int wave, int k) {
  const bool odd = (k & 1) != 0;
  switch (wave) {
    case WaveTables::kSine: return k == 1 ? 1.0 : 0.0;
    case WaveTables::kTriangle: return odd ? (k % 4 == 1 ? 8.0 : -8.0) / (kPi * kPi * k * k) : 0.0;
    case WaveTables::kSquare: return odd ? 4.0 / (kPi * k) : 0.0;
    case WaveTables::kSaw: return -2.0 / (kPi * k);
    default: return -2.0 / (kPi * k * std::sqrt(1.0 + (k / 5.0) * (k / 5.0)));
  }
}
}  // namespace

WaveTables::WaveTables() : silence_(kSize + 1, 0.f) {
  for (int h = 1; h < kMaxPartials; h = static_cast<int>(std::ceil(h / kFadeFrom))) partials_.push_back(h);
  partials_.push_back(kMaxPartials);
  std::vector<double> sine(kSize);
  for (int i = 0; i < kSize; ++i) sine[static_cast<size_t>(i)] = std::sin(2.0 * kPi * i / kSize);
  for (int w = 0; w < kTonal; ++w) {
    std::vector<double> sum(kSize, 0.0);
    int k = 1;
    for (const int h : partials_) {
      if (w == kSine && h > 1) break;
      for (; k <= h; ++k) {
        const double a = partial(w, k);
        if (a == 0.0) continue;
        for (int i = 0; i < kSize; ++i) sum[static_cast<size_t>(i)] += a * sine[static_cast<size_t>((i * k) % kSize)];
      }
      std::vector<float> t(kSize + 1);
      for (int i = 0; i <= kSize; ++i) t[static_cast<size_t>(i)] = static_cast<float>(sum[static_cast<size_t>(i % kSize)]);
      tables_[static_cast<size_t>(w)].push_back(std::move(t));
    }
  }
}

WaveTables::Pick WaveTables::pick(int wave, double dt, double limit) const {
  const auto& t = tables_[static_cast<size_t>(std::clamp(wave, 0, kTonal - 1))];
  const double most = limit / std::max(dt, 1e-9);
  // Levels whose partials all stay under the limit.
  const auto end = partials_.begin() + static_cast<std::ptrdiff_t>(t.size());
  const auto level = std::upper_bound(partials_.begin(), end, most, [](double m, int h) { return m < h; });
  if (level == partials_.begin()) return {silence_.data(), silence_.data(), 1.f};
  const size_t i = static_cast<size_t>(level - partials_.begin()) - 1;
  const double top = partials_[i] * dt / limit;
  Pick p;
  p.a = t[i].data();
  p.b = i > 0 ? t[i - 1].data() : silence_.data();
  p.w = top <= kFadeFrom ? 1.f : static_cast<float>((1.0 - top) / (1.0 - kFadeFrom));
  return p;
}

const WaveTables& waveTables() {
  static const WaveTables t;
  return t;
}

}  // namespace musian

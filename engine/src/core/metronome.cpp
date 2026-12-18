#include "core/metronome.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;

std::vector<float> makeClick(int sampleRate, double hz) {
  const int len = std::max(1, static_cast<int>(std::lround(sampleRate * 0.002)));  // 2 ms
  std::vector<float> c(static_cast<size_t>(len));
  double peak = 0.0;
  for (int i = 0; i < len; ++i) {
    const double t = (i + 0.5) / sampleRate;  // half-sample offset: first sample is nonzero
    const double env = std::exp(-4.0 * i / len);
    c[static_cast<size_t>(i)] = static_cast<float>(std::sin(2.0 * kPi * hz * t) * env);
    peak = std::max(peak, std::fabs(static_cast<double>(c[static_cast<size_t>(i)])));
  }
  const double k = peak > 0.0 ? std::pow(10.0, -12.0 / 20.0) / peak : 0.0;  // -12 dBFS
  for (float& v : c) v = static_cast<float>(v * k);
  return c;
}
}  // namespace

Metronome::Metronome(int sampleRate)
    : accent_(makeClick(sampleRate, 1500.0)), normal_(makeClick(sampleRate, 1000.0)) {}

void Metronome::render(int64_t frame, int n, double fpb, float* outL, float* outR) const {
  if (n <= 0 || !(fpb > 0.0)) return;
  const int64_t len = static_cast<int64_t>(accent_.size());
  // Last beat that could still be ringing at `frame`, then walk forward.
  int64_t beat = static_cast<int64_t>(std::floor(static_cast<double>(frame) / fpb));
  if (beat > 0) --beat;
  for (;; ++beat) {
    const int64_t start = static_cast<int64_t>(std::llround(static_cast<double>(beat) * fpb));
    if (start >= frame + n) break;
    if (start + len <= frame) continue;
    const std::vector<float>& click = (beat % 4 == 0) ? accent_ : normal_;
    const int64_t lo = std::max(frame, start);
    const int64_t hi = std::min(frame + n, start + len);
    for (int64_t f = lo; f < hi; ++f) {
      const float v = click[static_cast<size_t>(f - start)];
      outL[f - frame] += v;
      outR[f - frame] += v;
    }
  }
}

}  // namespace musian

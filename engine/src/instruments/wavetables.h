#pragma once

#include <array>
#include <vector>

namespace musian {

// Band-limited single-cycle waves, one table per number of partials. Built
// once, on the control thread (waveTables()), then read-only.
class WaveTables {
 public:
  enum Wave : int { kSine, kTriangle, kSquare, kSaw, kRoundedSaw, kTonal };  // kTonal = their count
  static constexpr int kSize = 4096;
  static constexpr int kMaxPartials = 1024;

  WaveTables();
  // The two tables to read at `dt` cycles per sample: out = b + (a - b) * w.
  // No partial reaches `limit` cycles per sample: the topmost ones fade out
  // just below it, so none pops while the pitch moves (above it: silence).
  struct Pick {
    const float* a = nullptr;
    const float* b = nullptr;
    float w = 1.f;
  };
  Pick pick(int wave, double dt, double limit = 0.46) const;
  // Value at phase 0..1 (kSize + 1 points, linear).
  static float read(const Pick& p, double phase) {
    const double x = phase * kSize;
    const int i = static_cast<int>(x);
    const float f = static_cast<float>(x - i);
    const float a = p.a[i] + (p.a[i + 1] - p.a[i]) * f;
    if (p.w == 1.f) return a;
    const float b = p.b[i] + (p.b[i + 1] - p.b[i]) * f;
    return b + (a - b) * p.w;
  }

 private:
  std::vector<int> partials_;  // of each level, rising
  std::array<std::vector<std::vector<float>>, kTonal> tables_;
  std::vector<float> silence_;
};

const WaveTables& waveTables();

}  // namespace musian

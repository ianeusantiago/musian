#pragma once

#include <array>
#include <cstdint>
#include <vector>

#include "core/biquad.h"
#include "core/spectrum.h"

namespace musian {

// Loudness of a stereo signal per ITU-R BS.1770-4 / EBU R 128 (K-weighting,
// 400 ms blocks every 100 ms, gates at -70 LUFS and -10 LU), true peak at 4x,
// sample peak and RMS. Runs on the reader's thread; memory does not grow.
class LoudnessMeter {
 public:
  struct Values {  // LUFS / dBTP / dBFS; kFloorDb = silence
    float momentary = kFloorDb;   // last 400 ms
    float shortTerm = kFloorDb;   // last 3 s
    float integrated = kFloorDb;  // since reset(), gated
    float truePeak = kFloorDb;    // highest since reset()
    std::array<float, 2> peak{kFloorDb, kFloorDb};  // highest sample of the last 400 ms
    std::array<float, 2> rms{kFloorDb, kFloorDb};   // last 400 ms (a full-scale sine reads -3)
  };
  explicit LoudnessMeter(int sampleRate);
  void process(const float* lr, int frames);  // interleaved
  Values values() const;
  // Starts the held values (integrated, true peak) over.
  void reset();
  // Audio was lost before the next process(): no window spans the hole.
  void gap();

 private:
  static constexpr int kShortHops = 30, kMomentaryHops = 4;
  static constexpr int kTaps = 12, kPhases = 4;
  // Gating blocks by loudness, kBinsPerLu bins per LU from -70 LUFS up.
  static constexpr int kBinsPerLu = 20, kGateBins = 100 * kBinsPerLu;
  struct Hop {  // 100 ms
    double weighted = 0.0;  // K-weighted energy of both sides
    std::array<double, 2> energy{};
    std::array<float, 2> peak{};
  };
  struct GateBin {
    int64_t count = 0;
    double energy = 0.0;
  };
  void endHop();
  double mean(int hops) const;  // K-weighted mean square of the last hops (those there are)
  const Hop& back(int k) const { return hops_[static_cast<size_t>((nextHop_ + kShortHops - 1 - k) % kShortHops)]; }

  int hopFrames_;
  std::array<BiquadCoeffs, 2> k_;  // shelf, high-pass
  std::array<std::array<BiquadState, 2>, 2> state_{};  // [side][stage]
  std::array<std::array<float, kTaps>, kPhases> fir_{};
  std::array<std::array<float, kTaps * 2>, 2> line_{};  // last kTaps samples, written twice
  int linePos_ = 0;
  int lineReal_ = 0;  // samples in it since it was emptied; interpolated only when it is full
  Hop cur_;
  int curFrames_ = 0;
  std::array<Hop, kShortHops> hops_{};
  int nextHop_ = 0;
  int sinceGap_ = 0, sinceReset_ = 0;  // whole hops since then
  std::vector<GateBin> gate_;
  float truePeak_ = 0.f;
};

}  // namespace musian

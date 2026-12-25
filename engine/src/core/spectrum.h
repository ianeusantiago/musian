#pragma once

#include <complex>
#include <vector>

namespace musian {

// What the meters and the spectrum read for silence.
constexpr float kFloorDb = -144.f;

// Spectrum of a stereo block on log-spaced bins (caller's thread; keeps its
// buffers between calls).
class SpectrumAnalyzer {
 public:
  static constexpr double kMinHz = 20.0, kMaxHz = 20000.0;
  static bool validSize(int size) { return size == 2048 || size == 4096 || size == 8192; }
  static int sizeIndex(int size) { return size == 2048 ? 0 : size == 4096 ? 1 : 2; }
  // `lr`: `size` interleaved frames (Hann window). db[b] = the highest level
  // around kMinHz * 1000^(b / (bins - 1)), the louder side of the two: a sine
  // of peak x dBFS reads x at its frequency. bins 2..4096. False on bad args.
  bool compute(const float* lr, int size, int sampleRate, float* db, int bins);

 private:
  void plan(int size);
  void fft();
  int size_ = 0;
  std::vector<float> window_;
  std::vector<std::complex<float>> twiddle_, x_;
  std::vector<int> reversed_;
  std::vector<float> power_;
};

}  // namespace musian

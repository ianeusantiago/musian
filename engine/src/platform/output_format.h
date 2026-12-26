#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

namespace musian {

enum class OutputSample { Float32, Int32, Int24, Int16 };

// What a device takes: `channels` interleaved samples.
struct OutputFormat {
  OutputSample sample = OutputSample::Float32;
  int channels = 2;
  int validBits = 32;  // Int32 may carry 24 (in the high bits)
  int bytesPerSample() const { return sample == OutputSample::Int16 ? 2 : sample == OutputSample::Int24 ? 3 : 4; }
};

// The engine's stereo in the device's format: integers saturate, channels past
// the first two are silent, a mono device gets the average. Audio thread.
inline void writeOutput(const OutputFormat& f, const float* stereo, int frames, unsigned char* out) {
  if (f.sample == OutputSample::Float32 && f.channels == 2) {
    std::memcpy(out, stereo, static_cast<size_t>(frames) * 2 * sizeof(float));
    return;
  }
  const int bytes = f.bytesPerSample();
  std::memset(out, 0, static_cast<size_t>(frames) * static_cast<size_t>(f.channels * bytes));
  const auto put = [&](unsigned char* p, float v) {
    if (f.sample == OutputSample::Float32) {
      std::memcpy(p, &v, 4);
      return;
    }
    const int bits = f.sample == OutputSample::Int32 ? f.validBits : bytes * 8;
    const double top = static_cast<double>(int64_t{1} << (bits - 1));
    const double x = std::isfinite(v) ? static_cast<double>(v) : 0.0;
    int64_t i = std::llround(std::clamp(x * top, -top, top - 1.0));
    if (f.sample == OutputSample::Int32) i *= int64_t{1} << (32 - bits);
    const uint32_t u = static_cast<uint32_t>(static_cast<int32_t>(i));
    for (int b = 0; b < bytes; ++b) p[b] = static_cast<unsigned char>(u >> (8 * b));  // little endian
  };
  for (int i = 0; i < frames; ++i, out += f.channels * bytes, stereo += 2) {
    if (f.channels == 1) {
      put(out, 0.5f * (stereo[0] + stereo[1]));
    } else {
      put(out, stereo[0]);
      put(out + bytes, stereo[1]);
    }
  }
}

}  // namespace musian

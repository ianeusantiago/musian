#pragma once
// Minimal WAV reader for export tests (canonical 44-byte header as written by WavWriter).
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <vector>

namespace wavtest {

struct Wav {
  bool ok = false;
  uint32_t riffSize = 0, fmtSize = 0, sampleRate = 0, byteRate = 0, dataSize = 0;
  uint16_t format = 0, channels = 0, blockAlign = 0, bits = 0;
  size_t fileSize = 0;
  std::vector<uint8_t> bytes;
  std::vector<int32_t> ints;    // PCM samples
  std::vector<float> floats;    // float samples, or PCM normalised by full scale
  uint64_t frames() const { return channels ? (dataSize / blockAlign) : 0; }
};

inline uint32_t u32(const uint8_t* p) { return p[0] | (p[1] << 8) | (p[2] << 16) | (uint32_t(p[3]) << 24); }
inline uint16_t u16(const uint8_t* p) { return static_cast<uint16_t>(p[0] | (p[1] << 8)); }

inline Wav read(const std::filesystem::path& path) {
  Wav w;
  std::ifstream f(path, std::ios::binary);
  if (!f) return w;
  w.bytes.assign(std::istreambuf_iterator<char>(f), {});
  w.fileSize = w.bytes.size();
  if (w.fileSize < 44) return w;
  const uint8_t* b = w.bytes.data();
  if (std::memcmp(b, "RIFF", 4) || std::memcmp(b + 8, "WAVEfmt ", 8) || std::memcmp(b + 36, "data", 4)) return w;
  w.riffSize = u32(b + 4);
  w.fmtSize = u32(b + 16);
  w.format = u16(b + 20);
  w.channels = u16(b + 22);
  w.sampleRate = u32(b + 24);
  w.byteRate = u32(b + 28);
  w.blockAlign = u16(b + 32);
  w.bits = u16(b + 34);
  w.dataSize = u32(b + 40);
  if (44 + static_cast<size_t>(w.dataSize) > w.fileSize) return w;
  const uint8_t* d = b + 44;
  const size_t n = w.dataSize / (w.bits / 8);
  for (size_t i = 0; i < n; ++i) {
    if (w.format == 3) {
      float v;
      std::memcpy(&v, d + i * 4, 4);
      w.floats.push_back(v);
    } else if (w.bits == 16) {
      const int32_t v = static_cast<int16_t>(u16(d + i * 2));
      w.ints.push_back(v);
      w.floats.push_back(v / 32767.f);
    } else {
      const uint8_t* p = d + i * 3;
      int32_t v = p[0] | (p[1] << 8) | (p[2] << 16);
      if (v & 0x800000) v -= 0x1000000;
      w.ints.push_back(v);
      w.floats.push_back(v / 8388607.f);
    }
  }
  w.ok = true;
  return w;
}

}  // namespace wavtest

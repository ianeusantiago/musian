#pragma once

#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <vector>

namespace musian {

// Streaming RIFF/WAVE writer (export worker thread only). Writes to
// `<path>.tmp`; finish() patches the header and renames it to `path`,
// abort() deletes the temporary file. Integer formats get TPDF dither from a
// fixed-seed generator (deterministic per writer); samples are clipped to
// full scale first (no wrap-around). 32-bit float is written as is.
class WavWriter {
 public:
  enum Format { kPcm16 = 0, kPcm24 = 1, kFloat32 = 2 };

  WavWriter() = default;
  ~WavWriter();  // aborts if still open
  WavWriter(const WavWriter&) = delete;
  WavWriter& operator=(const WavWriter&) = delete;

  bool open(const std::filesystem::path& path, int sampleRate, int channels, Format format,
            uint32_t ditherSeed = 0x2545F491u);
  // Stereo input (L, R planes, n frames); mono files get (L + R) / 2.
  bool write(const float* L, const float* R, int n);
  // False on I/O error: the temporary file is deleted. With `keep`, true if
  // the frames written before the error could be saved.
  bool finish(bool keep = false);
  void abort();
  // 32-bit RIFF sizes: a write that would push the data past this fails.
  void setMaxDataBytes(uint64_t n) { maxData_ = n; }  // tests
  bool isOpen() const { return f_ != nullptr; }
  uint64_t frames() const { return frames_; }
  size_t bufferBytes() const { return buf_.capacity(); }  // bounded by the largest block
  const std::filesystem::path& path() const { return path_; }

  static int bytesPerSample(Format f) { return f == kPcm16 ? 2 : f == kPcm24 ? 3 : 4; }

 private:
  bool writeHeader();
  bool salvage();
  int32_t quantize(float x, float scale, int32_t lo, int32_t hi);

  std::FILE* f_ = nullptr;
  std::filesystem::path path_, tmp_;
  int sampleRate_ = 0, channels_ = 2;
  Format format_ = kPcm16;
  uint64_t frames_ = 0;
  uint32_t rng_ = 1;
  bool failed_ = false;
  uint64_t maxData_ = 0xFFFFFFFFull - 36 - 1;
  std::vector<uint8_t> buf_;
};

}  // namespace musian

#include "io/wav_writer.h"

#include "io/audio_file.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <system_error>

namespace musian {

namespace {
std::FILE* openWrite(const std::filesystem::path& p) {
#ifdef _WIN32
  std::FILE* f = nullptr;
  return _wfopen_s(&f, osPath(p).c_str(), L"wb") == 0 ? f : nullptr;
#else
  return std::fopen(p.c_str(), "wb");
#endif
}
void put16(uint8_t* p, uint32_t v) {
  p[0] = static_cast<uint8_t>(v);
  p[1] = static_cast<uint8_t>(v >> 8);
}
void put32(uint8_t* p, uint32_t v) {
  put16(p, v);
  put16(p + 2, v >> 16);
}
}  // namespace

WavWriter::~WavWriter() { abort(); }

bool WavWriter::open(const std::filesystem::path& path, int sampleRate, int channels, Format format,
                     uint32_t ditherSeed) {
  abort();
  if (sampleRate <= 0 || (channels != 1 && channels != 2) || format < kPcm16 || format > kFloat32)
    return false;
  path_ = path;
  tmp_ = path;
  tmp_ += ".tmp";
  sampleRate_ = sampleRate;
  channels_ = channels;
  format_ = format;
  frames_ = 0;
  rng_ = ditherSeed ? ditherSeed : 1u;
  failed_ = false;
  f_ = openWrite(tmp_);
  if (!f_) return false;
  if (!writeHeader()) {
    abort();
    return false;
  }
  return true;
}

bool WavWriter::writeHeader() {
  // 44-byte canonical header; sizes patched in finish().
  uint8_t h[44] = {};
  const uint32_t bps = static_cast<uint32_t>(bytesPerSample(format_));
  const uint32_t align = bps * static_cast<uint32_t>(channels_);
  const uint64_t dataBytes = frames_ * align;
  std::memcpy(h, "RIFF", 4);
  put32(h + 4, static_cast<uint32_t>(36 + dataBytes + (dataBytes & 1)));  // odd data: pad byte
  std::memcpy(h + 8, "WAVEfmt ", 8);
  put32(h + 16, 16);
  put16(h + 20, format_ == kFloat32 ? 3u : 1u);
  put16(h + 22, static_cast<uint32_t>(channels_));
  put32(h + 24, static_cast<uint32_t>(sampleRate_));
  put32(h + 28, static_cast<uint32_t>(sampleRate_) * align);
  put16(h + 32, align);
  put16(h + 34, bps * 8);
  std::memcpy(h + 36, "data", 4);
  put32(h + 40, static_cast<uint32_t>(dataBytes));
  return std::fwrite(h, 1, sizeof h, f_) == sizeof h;
}

int32_t WavWriter::quantize(float x, float scale, int32_t lo, int32_t hi) {
  if (!std::isfinite(x)) x = 0.f;
  x = std::clamp(x, -1.f, 1.f);
  // TPDF: difference of two uniform [0, 1) values, +-1 LSB.
  auto uni = [this] {
    rng_ ^= rng_ << 13;
    rng_ ^= rng_ >> 17;
    rng_ ^= rng_ << 5;
    return static_cast<double>(rng_) / 4294967296.0;
  };
  const double d = uni() - uni();
  const double v = std::nearbyint(static_cast<double>(x) * scale + d);
  return static_cast<int32_t>(std::clamp(v, static_cast<double>(lo), static_cast<double>(hi)));
}

bool WavWriter::write(const float* L, const float* R, int n) {
  if (!f_ || failed_) return false;
  if (n <= 0) return true;
  const int bps = bytesPerSample(format_);
  if ((frames_ + static_cast<uint64_t>(n)) * static_cast<uint64_t>(channels_ * bps) > maxData_) {
    failed_ = true;  // finish() then deletes the temporary file
    return false;
  }
  buf_.resize(static_cast<size_t>(n) * static_cast<size_t>(channels_ * bps));
  uint8_t* p = buf_.data();
  for (int i = 0; i < n; ++i) {
    float s[2] = {L[i], R[i]};
    if (channels_ == 1) s[0] = 0.5f * (L[i] + R[i]);
    for (int c = 0; c < channels_; ++c) {
      switch (format_) {
        case kPcm16: {
          const int32_t v = quantize(s[c], 32767.f, -32768, 32767);
          put16(p, static_cast<uint32_t>(v));
          break;
        }
        case kPcm24: {
          const int32_t v = quantize(s[c], 8388607.f, -8388608, 8388607);
          const uint32_t u = static_cast<uint32_t>(v);
          p[0] = static_cast<uint8_t>(u);
          p[1] = static_cast<uint8_t>(u >> 8);
          p[2] = static_cast<uint8_t>(u >> 16);
          break;
        }
        case kFloat32: {
          uint32_t u;
          std::memcpy(&u, &s[c], 4);
          put32(p, u);
          break;
        }
      }
      p += bps;
    }
  }
  if (std::fwrite(buf_.data(), 1, buf_.size(), f_) != buf_.size()) {
    failed_ = true;
    return false;
  }
  frames_ += static_cast<uint64_t>(n);
  return true;
}

bool WavWriter::finish(bool keep) {
  if (!f_) return false;
  if (keep && failed_) return salvage();
  const uint64_t dataBytes = frames_ * static_cast<uint64_t>(bytesPerSample(format_) * channels_);
  bool ok = !failed_;
  if (ok && (dataBytes & 1)) ok = std::fputc(0, f_) != EOF;
  ok = ok && std::fseek(f_, 0, SEEK_SET) == 0 && writeHeader();
  ok = std::fclose(f_) == 0 && ok;
  f_ = nullptr;
  if (!ok && keep) return salvage();  // the disk filled at the last block
  std::error_code ec;
  if (ok) {
    std::filesystem::rename(osPath(tmp_), osPath(path_), ec);
    ok = !ec;
  }
  if (!ok) std::filesystem::remove(osPath(tmp_), ec);
  return ok;
}

// A write failed: what did reach the file becomes the take. Deletes nothing
// but a file without sound: the drive may be back later.
bool WavWriter::salvage() {
  if (f_) std::fclose(f_);
  f_ = nullptr;
  std::error_code ec;
  const uint64_t size = std::filesystem::file_size(osPath(tmp_), ec);
  if (ec) return false;
  const uint64_t align = static_cast<uint64_t>(bytesPerSample(format_) * channels_);
  frames_ = std::min(frames_, size > 44 ? (size - 44) / align : 0);
  if (frames_ == 0) {
    std::filesystem::remove(osPath(tmp_), ec);
    return false;
  }
  std::filesystem::resize_file(osPath(tmp_), 44 + frames_ * align, ec);
  if (ec) return false;
#ifdef _WIN32
  if (_wfopen_s(&f_, osPath(tmp_).c_str(), L"r+b") != 0) f_ = nullptr;
#else
  f_ = std::fopen(tmp_.c_str(), "r+b");
#endif
  if (!f_) return false;
  bool ok = writeHeader();
  ok = std::fclose(f_) == 0 && ok;
  f_ = nullptr;
  if (ok) std::filesystem::rename(osPath(tmp_), osPath(path_), ec);
  return ok && !ec;
}

void WavWriter::abort() {
  if (!f_) return;
  std::fclose(f_);
  f_ = nullptr;
  std::error_code ec;
  std::filesystem::remove(osPath(tmp_), ec);
}

}  // namespace musian

#include "io/audio_file.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>

#include "CDSPResampler.h"
#include "dr_flac.h"
#include "dr_mp3.h"
#include "dr_wav.h"

namespace musian {
namespace {

enum class Format { Wav, Flac, Mp3 };

struct Decoded {
  unsigned channels = 0;
  unsigned rate = 0;
  uint64_t frames = 0;
  float* interleaved = nullptr;  // owned by dr_libs allocator
};

std::string lowerExt(const std::string& path) {
  std::string e = std::filesystem::path(path).extension().string();
  std::transform(e.begin(), e.end(), e.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return e;
}

bool magicMatches(Format f, const unsigned char* h, size_t n) {
  switch (f) {
    case Format::Wav:
      return n >= 12 && std::memcmp(h, "RIFF", 4) == 0 && std::memcmp(h + 8, "WAVE", 4) == 0;
    case Format::Flac:
      return n >= 4 && std::memcmp(h, "fLaC", 4) == 0;
    case Format::Mp3:
      // MP3 files may carry junk/padding before the first frame (no fixed
      // magic), so the gate is left to dr_mp3: decode failure -> Corrupt.
      (void)h;
      (void)n;
      return true;
  }
  return false;
}

bool decode(Format f, const std::string& path, Decoded& d) {
  drwav_uint64 frames = 0;
  switch (f) {
    case Format::Wav:
      d.interleaved = drwav_open_file_and_read_pcm_frames_f32(path.c_str(), &d.channels, &d.rate,
                                                              &frames, nullptr);
      break;
    case Format::Flac:
      d.interleaved = drflac_open_file_and_read_pcm_frames_f32(path.c_str(), &d.channels, &d.rate,
                                                               &frames, nullptr);
      break;
    case Format::Mp3: {
      drmp3_config cfg{};
      d.interleaved = drmp3_open_file_and_read_pcm_frames_f32(path.c_str(), &cfg, &frames, nullptr);
      d.channels = cfg.channels;
      d.rate = cfg.sampleRate;
      break;
    }
  }
  d.frames = frames;
  return d.interleaved != nullptr && d.channels > 0 && d.rate > 0 && d.frames > 0;
}

void freeDecoded(Format f, Decoded& d) {
  if (!d.interleaved) return;
  switch (f) {
    case Format::Wav: drwav_free(d.interleaved, nullptr); break;
    case Format::Flac: drflac_free(d.interleaved, nullptr); break;
    case Format::Mp3: drmp3_free(d.interleaved, nullptr); break;
  }
  d.interleaved = nullptr;
}

// Resamples one channel with r8brain CDSPResampler24. Output length is
// round(in.size() * dst / src); the filter tail is flushed with zeros.
std::vector<float> resampleChannel(const std::vector<float>& in, int src, int dst) {
  const int64_t outLen = std::llround(static_cast<double>(in.size()) * dst / src);
  constexpr int kBlock = 4096;
  r8b::CDSPResampler24 rs(src, dst, kBlock);
  std::vector<float> out;
  out.reserve(static_cast<size_t>(outLen));
  std::vector<double> block(kBlock);
  size_t pos = 0;
  while (static_cast<int64_t>(out.size()) < outLen) {
    const size_t n = std::min<size_t>(kBlock, in.size() - std::min(pos, in.size()));
    for (size_t i = 0; i < static_cast<size_t>(kBlock); ++i)
      block[i] = i < n ? static_cast<double>(in[pos + i]) : 0.0;  // zero-pad flush
    pos += n;
    double* op = nullptr;
    const int got = rs.process(block.data(), kBlock, op);
    for (int i = 0; i < got && static_cast<int64_t>(out.size()) < outLen; ++i)
      out.push_back(static_cast<float>(op[i]));
  }
  return out;
}

}  // namespace

LoadResult loadAudioFile(const std::string& path, int targetRate) {
  std::error_code ec;
  if (!std::filesystem::is_regular_file(path, ec)) return {nullptr, LoadError::NotFound, 0};

  const std::string ext = lowerExt(path);
  Format fmt = Format::Wav;  // always set below; init silences gcc -Wmaybe-uninitialized
  if (ext == ".wav") fmt = Format::Wav;
  else if (ext == ".flac") fmt = Format::Flac;
  else if (ext == ".mp3") fmt = Format::Mp3;
  else return {nullptr, LoadError::Unsupported, 0};

  unsigned char header[12] = {};
  size_t headerLen = 0;
  {
    std::ifstream f(std::filesystem::path(path), std::ios::binary);
    if (!f) return {nullptr, LoadError::NotFound, 0};
    f.read(reinterpret_cast<char*>(header), sizeof(header));
    headerLen = static_cast<size_t>(f.gcount());
  }
  if (!magicMatches(fmt, header, headerLen)) return {nullptr, LoadError::Corrupt, 0};

  Decoded d;
  if (!decode(fmt, path, d)) {
    freeDecoded(fmt, d);
    return {nullptr, LoadError::Corrupt, 0};
  }

  // Deinterleave into exactly 2 channels: mono is duplicated at full level;
  // with >2 channels only the first two are kept.
  auto buf = std::make_shared<AudioBuffer>();
  buf->channels = 2;
  buf->data.assign(2, std::vector<float>(static_cast<size_t>(d.frames)));
  for (uint64_t i = 0; i < d.frames; ++i) {
    const float* fr = d.interleaved + i * d.channels;
    buf->data[0][i] = fr[0];
    buf->data[1][i] = d.channels > 1 ? fr[1] : fr[0];
  }
  const int srcRate = static_cast<int>(d.rate);
  freeDecoded(fmt, d);

  if (targetRate > 0 && srcRate != targetRate) {
    if (d.channels == 1) {
      buf->data[0] = resampleChannel(buf->data[0], srcRate, targetRate);
      buf->data[1] = buf->data[0];
    } else {
      for (auto& ch : buf->data) ch = resampleChannel(ch, srcRate, targetRate);
    }
  }
  buf->frames = static_cast<int64_t>(buf->data[0].size());
  return {std::move(buf), LoadError::None, srcRate};
}

}  // namespace musian

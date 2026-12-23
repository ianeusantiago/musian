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

using Format = AudioKind;
using Path = std::filesystem::path;

struct Decoded {
  unsigned channels = 0;
  unsigned rate = 0;
  uint64_t frames = 0;
  float* interleaved = nullptr;  // owned by dr_libs allocator
};

std::string lowerExt(const Path& path) {
  const auto u = path.extension().u8string();
  std::string e(u.begin(), u.end());
  std::transform(e.begin(), e.end(), e.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return e;
}

// dr_libs takes wide paths on Windows (its char functions use the system code page).
#ifdef _WIN32
#define MUSIAN_DR(fn) fn##_w
#else
#define MUSIAN_DR(fn) fn
#endif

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

#ifdef _WIN32
// dr_flac and dr_mp3 lack a wide variant of their read-it-all calls.
struct FileIn {
  std::FILE* f = nullptr;
  size_t read(void* out, size_t n) { return std::fread(out, 1, n, f); }
  bool seek(int64_t offset, int origin) { return _fseeki64(f, offset, origin) == 0; }  // SEEK_SET/CUR/END = 0/1/2
  template <class T>
  bool tell(T* at) {
    const int64_t p = _ftelli64(f);
    *at = p;
    return p >= 0;
  }
};
template <class F>
float* readAll(const Path& path, F&& fn) {
  FileIn in;
  if (_wfopen_s(&in.f, path.c_str(), L"rb") != 0 || !in.f) return nullptr;
  float* out = fn(in);
  std::fclose(in.f);
  return out;
}
#endif

bool decode(Format f, const Path& path, Decoded& d) {
  drwav_uint64 frames = 0;
  switch (f) {
    case Format::Wav:
      d.interleaved = MUSIAN_DR(drwav_open_file_and_read_pcm_frames_f32)(path.c_str(), &d.channels, &d.rate,
                                                              &frames, nullptr);
      break;
    case Format::Flac:
#ifdef _WIN32
      d.interleaved = readAll(path, [&](FileIn& in) {
        return drflac_open_and_read_pcm_frames_f32(
            [](void* u, void* out, size_t n) { return static_cast<FileIn*>(u)->read(out, n); },
            [](void* u, int o, drflac_seek_origin w) -> drflac_bool32 { return static_cast<FileIn*>(u)->seek(o, static_cast<int>(w)); },
            [](void* u, drflac_int64* at) -> drflac_bool32 { return static_cast<FileIn*>(u)->tell(at); },
            &in, &d.channels, &d.rate, &frames, nullptr);
      });
#else
      d.interleaved = drflac_open_file_and_read_pcm_frames_f32(path.c_str(), &d.channels, &d.rate,
                                                               &frames, nullptr);
#endif
      break;
    case Format::Mp3: {
      drmp3_config cfg{};
#ifdef _WIN32
      d.interleaved = readAll(path, [&](FileIn& in) {
        return drmp3_open_and_read_pcm_frames_f32(
            [](void* u, void* out, size_t n) { return static_cast<FileIn*>(u)->read(out, n); },
            [](void* u, int o, drmp3_seek_origin w) -> drmp3_bool32 { return static_cast<FileIn*>(u)->seek(o, static_cast<int>(w)); },
            [](void* u, drmp3_int64* at) -> drmp3_bool32 { return static_cast<FileIn*>(u)->tell(at); },
            &in, &cfg, &frames, nullptr);
      });
#else
      d.interleaved = drmp3_open_file_and_read_pcm_frames_f32(path.c_str(), &cfg, &frames, nullptr);
#endif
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

std::filesystem::path osPath(const Path& p) {
#ifdef _WIN32
  constexpr size_t kLimit = 240;  // folders stop at 248, files at 260
  const std::wstring& given = p.native();
  if (given.rfind(L"\\\\?\\", 0) == 0 || given.rfind(L"\\\\.\\", 0) == 0) return p;
  std::error_code ec;
  Path full = p.is_absolute() ? p : std::filesystem::absolute(p, ec);
  if (ec || full.native().size() < kLimit) return p;
  // The long form is taken literally: no '/', '.' or '..'.
  const std::wstring s = full.lexically_normal().make_preferred().native();
  if (s.rfind(L"\\\\", 0) == 0) return Path(L"\\\\?\\UNC\\" + s.substr(2));
  return Path(L"\\\\?\\" + s);
#else
  return p;
#endif
}

bool makeFolders(const Path& p) {
  // One by one: create_directories would try to make the prefix itself.
  std::error_code ec;
  if (std::filesystem::is_directory(osPath(p), ec)) return true;
  const Path up = p.parent_path();
  if (!up.empty() && up != p && !makeFolders(up)) return false;
  return std::filesystem::create_directory(osPath(p), ec) || std::filesystem::is_directory(osPath(p), ec);
}

LoadError probeAudioFile(const Path& given, AudioKind& fmt) {
  const Path path = osPath(given);
  std::error_code ec;
  if (!std::filesystem::is_regular_file(path, ec)) return LoadError::NotFound;

  const std::string ext = lowerExt(path);
  if (ext == ".wav") fmt = Format::Wav;
  else if (ext == ".flac") fmt = Format::Flac;
  else if (ext == ".mp3") fmt = Format::Mp3;
  else return LoadError::Unsupported;

  unsigned char header[12] = {};
  size_t headerLen = 0;
  {
    std::ifstream f(path, std::ios::binary);
    if (!f) return LoadError::NotFound;
    f.read(reinterpret_cast<char*>(header), sizeof(header));
    headerLen = static_cast<size_t>(f.gcount());
  }
  return magicMatches(fmt, header, headerLen) ? LoadError::None : LoadError::Corrupt;
}

namespace {

// Opens, validates and decodes `path` (interleaved float, file rate).
// maxSeconds > 0: longer files fail with TooLong (WAV/FLAC checked before decoding).
LoadError openAndDecode(const std::string& pathUtf8, double maxSeconds, Format& fmt, Decoded& d) {
  const Path path = osPath(utf8Path(pathUtf8));
  if (const LoadError e = probeAudioFile(path, fmt); e != LoadError::None) return e;

  auto tooLong = [&](uint64_t frames, unsigned rate) {
    return maxSeconds > 0 && rate > 0 && static_cast<double>(frames) > maxSeconds * rate;
  };
  if (maxSeconds > 0 && fmt == Format::Wav) {
    drwav w;
    if (MUSIAN_DR(drwav_init_file)(&w, path.c_str(), nullptr)) {
      const bool tl = tooLong(w.totalPCMFrameCount, w.sampleRate);
      drwav_uninit(&w);
      if (tl) return LoadError::TooLong;
    }
  } else if (maxSeconds > 0 && fmt == Format::Mp3) {
    // Frame scan without synthesis or a sample buffer (no memory spike).
    drmp3 m;
    if (MUSIAN_DR(drmp3_init_file)(&m, path.c_str(), nullptr)) {
      const bool tl = tooLong(drmp3_get_pcm_frame_count(&m), m.sampleRate);
      drmp3_uninit(&m);
      if (tl) return LoadError::TooLong;
    }
  } else if (maxSeconds > 0 && fmt == Format::Flac) {
    if (drflac* fl = MUSIAN_DR(drflac_open_file)(path.c_str(), nullptr)) {
      const bool tl = tooLong(fl->totalPCMFrameCount, fl->sampleRate);
      drflac_close(fl);
      if (tl) return LoadError::TooLong;
    }
  }

  if (!decode(fmt, path, d)) {
    freeDecoded(fmt, d);
    return LoadError::Corrupt;
  }
  if (tooLong(d.frames, d.rate)) {
    freeDecoded(fmt, d);
    return LoadError::TooLong;
  }
  return LoadError::None;
}

}  // namespace

LoadResult loadAudioFileNative(const std::string& path, double maxSeconds) {
  Format fmt = Format::Wav;
  Decoded d;
  const LoadError err = openAndDecode(path, maxSeconds, fmt, d);
  if (err != LoadError::None) return {nullptr, err, 0};
  const int ch = d.channels > 1 ? 2 : 1;
  auto buf = std::make_shared<AudioBuffer>();
  buf->channels = ch;
  buf->frames = static_cast<int64_t>(d.frames);
  buf->data.assign(static_cast<size_t>(ch), std::vector<float>(static_cast<size_t>(d.frames)));
  for (uint64_t i = 0; i < d.frames; ++i) {
    const float* fr = d.interleaved + i * d.channels;
    for (int c = 0; c < ch; ++c) buf->data[static_cast<size_t>(c)][i] = fr[c];
  }
  const int rate = static_cast<int>(d.rate);
  freeDecoded(fmt, d);
  return {std::move(buf), LoadError::None, rate};
}

LoadResult loadAudioFile(const std::string& path, int targetRate) {
  Format fmt = Format::Wav;  // always set by openAndDecode; init silences gcc -Wmaybe-uninitialized
  Decoded d;
  const LoadError err = openAndDecode(path, 0, fmt, d);
  if (err != LoadError::None) return {nullptr, err, 0};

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

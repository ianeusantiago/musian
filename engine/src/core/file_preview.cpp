#include "core/file_preview.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <limits>
#include <system_error>
#include <utility>

#include "CDSPResampler.h"
#include "dr_flac.h"
#include "dr_mp3.h"
#include "dr_wav.h"
#include "io/audio_file.h"

namespace musian {
namespace {

constexpr int kChunk = 2048;  // source frames decoded at a time
constexpr size_t kRingFrames = size_t{1} << 17;
std::atomic<int> decodeDelayMs{0};  // tests

int code(LoadError e) {
  switch (e) {
    case LoadError::NotFound: return -2;
    case LoadError::Unsupported: return -3;
    default: return -4;
  }
}

// A WAV/FLAC/MP3 file read piece by piece.
class Source {
 public:
  Source() = default;
  ~Source() { close(); }
  Source(const Source&) = delete;
  Source& operator=(const Source&) = delete;

  LoadError open(const std::filesystem::path& p) {
    close();
    LoadError err = probeAudioFile(p, kind_);
    if (err != LoadError::None) return err;
    switch (kind_) {
      case AudioKind::Wav:
        wav_ = std::make_unique<drwav>();
#ifdef _WIN32
        open_ = drwav_init_file_w(wav_.get(), p.c_str(), nullptr);
#else
        open_ = drwav_init_file(wav_.get(), p.c_str(), nullptr);
#endif
        if (open_) set(wav_->channels, wav_->sampleRate, wav_->totalPCMFrameCount);
        break;
      case AudioKind::Flac:
#ifdef _WIN32
        flac_ = drflac_open_file_w(p.c_str(), nullptr);
#else
        flac_ = drflac_open_file(p.c_str(), nullptr);
#endif
        open_ = flac_ != nullptr;
        if (open_) set(flac_->channels, flac_->sampleRate, flac_->totalPCMFrameCount);
        break;
      case AudioKind::Mp3:
        mp3_ = std::make_unique<drmp3>();
#ifdef _WIN32
        open_ = drmp3_init_file_w(mp3_.get(), p.c_str(), nullptr);
#else
        open_ = drmp3_init_file(mp3_.get(), p.c_str(), nullptr);
#endif
        if (open_) set(mp3_->channels, mp3_->sampleRate, 0);
        break;
    }
    return open_ && channels > 0 && rate > 0 ? LoadError::None : LoadError::Corrupt;
  }

  // Interleaved, `channels` wide. Fewer than n: the end.
  int64_t read(float* out, int64_t n) {
    const auto want = static_cast<uint64_t>(n);
    uint64_t got = 0;
    if (kind_ == AudioKind::Wav) got = drwav_read_pcm_frames_f32(wav_.get(), want, out);
    else if (kind_ == AudioKind::Flac) got = drflac_read_pcm_frames_f32(flac_, want, out);
    else got = drmp3_read_pcm_frames_f32(mp3_.get(), want, out);
    const size_t samples = static_cast<size_t>(got) * channels;
    for (size_t i = 0; i < samples; ++i)
      if (!std::isfinite(out[i])) out[i] = 0.f;
    return static_cast<int64_t>(got);
  }

  bool seekable() const { return kind_ == AudioKind::Wav; }  // at no cost
  bool seek(int64_t frame) { return drwav_seek_to_pcm_frame(wav_.get(), static_cast<uint64_t>(frame)) != 0; }

  unsigned channels = 0;
  int rate = 0;
  int64_t frames = 0;  // 0 unknown

 private:
  void set(unsigned ch, unsigned r, uint64_t n) {
    channels = ch;
    rate = static_cast<int>(std::min(r, 1u << 24));
    frames = static_cast<int64_t>(n);
  }
  void close() {
    if (open_) {
      if (kind_ == AudioKind::Wav) drwav_uninit(wav_.get());
      else if (kind_ == AudioKind::Flac) drflac_close(flac_);
      else drmp3_uninit(mp3_.get());
    }
    open_ = false;
    flac_ = nullptr;
  }

  AudioKind kind_ = AudioKind::Wav;
  bool open_ = false;
  std::unique_ptr<drwav> wav_;
  std::unique_ptr<drmp3> mp3_;
  drflac* flac_ = nullptr;
};

}  // namespace

void FilePreview::setDecodeDelayForTest(int ms) { decodeDelayMs.store(ms); }

struct FilePreview::Voice {
  std::string path;
  std::atomic<float> gain{1.f};
  std::atomic<bool> stop{false};      // control: fade out
  std::atomic<bool> done{false};      // the renderer let go of it (its last touch)
  std::atomic<bool> finished{false};  // the worker is over (its last touch)
  std::atomic<bool> eof{false};       // nothing more will be written
  std::atomic<int> error{0};
  std::atomic<uint64_t> w{0}, r{0};  // frames written / read
  std::atomic<size_t> frames{0};     // ring size, set once before the first write
  std::vector<float> ring;           // interleaved stereo
  // Renderer only.
  bool started = false, starved = false;
  float env = 1.f, level = -1.f;
  int64_t rebuffer = 0;  // frames to have again after an underrun; grows with each

  bool over() const { return stop.load(std::memory_order_acquire) || done.load(std::memory_order_acquire); }
};

FilePreview::FilePreview(int sampleRate) : rate_(sampleRate), fade_(std::max(1, sampleRate / 200)) {}

FilePreview::~FilePreview() { shutdown(); }

void FilePreview::shutdown() {
  std::lock_guard lk(mu_);
  retireLocked();
  for (Item& i : items_) i.voice->done.store(true, std::memory_order_release);
  slots_.fill(nullptr);
  const auto until = std::chrono::steady_clock::now() + std::chrono::seconds(1);
  for (Item& i : items_) {
    while (!i.voice->finished.load(std::memory_order_acquire) && std::chrono::steady_clock::now() < until)
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    if (i.voice->finished.load(std::memory_order_acquire)) i.worker.join();
    else i.worker.detach();  // stuck in a file call; it holds only its voice
  }
  items_.clear();
  last_.reset();
}

void FilePreview::collectLocked() {
  std::erase_if(items_, [](Item& i) {
    if (!i.voice->done.load(std::memory_order_acquire) || !i.voice->finished.load(std::memory_order_acquire))
      return false;
    i.worker.join();
    return true;
  });
  if (!waiting_) return;
  size_t busy = 0;
  for (const Item& i : items_) busy += i.voice->finished.load(std::memory_order_acquire) ? 0 : 1;
  if (busy < kMaxWorkers) startLocked(std::exchange(waiting_, nullptr));
}

void FilePreview::startLocked(std::shared_ptr<Voice> v) {
  items_.reserve(items_.size() + 1);
  std::thread t([v, rate = rate_] {
    try {
      work(*v, rate);
    } catch (...) {
      v->error.store(-4);
    }
    v->eof.store(true, std::memory_order_release);
    v->finished.store(true, std::memory_order_release);
  });
  next_.store(v.get(), std::memory_order_release);
  items_.push_back({std::move(v), std::move(t)});
}

// Every voice fades out; one the renderer has not taken yet is over now.
void FilePreview::retireLocked() {
  waiting_.reset();
  for (Item& i : items_) i.voice->stop.store(true, std::memory_order_release);
  if (Voice* v = next_.exchange(nullptr, std::memory_order_acq_rel)) v->done.store(true, std::memory_order_release);
}

int FilePreview::play(const std::string& pathUtf8, float gain) {
  if (pathUtf8.empty() || !std::isfinite(gain)) return -1;
  std::lock_guard lk(mu_);
  retireLocked();
  last_.reset();
  auto v = std::make_shared<Voice>();
  v->path = pathUtf8;
  v->gain.store(std::clamp(gain, 0.f, 2.f));
  waiting_ = v;
  collectLocked();  // starts it unless too many cancelled files are still being opened
  last_ = std::move(v);
  return 0;
}

void FilePreview::stop() {
  std::lock_guard lk(mu_);
  retireLocked();
  last_.reset();
  collectLocked();
}

void FilePreview::fadeOut() {
  stop();
  const auto until = std::chrono::steady_clock::now() + std::chrono::milliseconds(100);
  const auto sounding = [&] {
    std::lock_guard lk(mu_);
    return std::any_of(items_.begin(), items_.end(),
                       [](const Item& i) { return !i.voice->done.load(std::memory_order_acquire); });
  };
  while (sounding() && std::chrono::steady_clock::now() < until)
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
}

int FilePreview::setGain(float gain) {
  if (!std::isfinite(gain)) return -1;
  std::lock_guard lk(mu_);
  if (last_) last_->gain.store(std::clamp(gain, 0.f, 2.f), std::memory_order_release);
  return 0;
}

double FilePreview::pos() {
  std::lock_guard lk(mu_);
  collectLocked();
  if (!last_) return -1.0;
  if (const int err = last_->error.load(std::memory_order_acquire)) return err;
  if (last_->over()) return -1.0;
  return static_cast<double>(last_->r.load(std::memory_order_acquire)) / rate_;
}

size_t FilePreview::heldForTest() {
  std::lock_guard lk(mu_);
  return items_.size();
}

size_t FilePreview::bytesForTest() {
  std::lock_guard lk(mu_);
  size_t n = 0;
  for (const Item& i : items_) n += i.voice->frames.load(std::memory_order_acquire) * 2 * sizeof(float);
  return n;
}

void FilePreview::work(Voice& v, int rate) {
  std::filesystem::path path;
  Source src;
  LoadError err = LoadError::NotFound;
  try {
    path = osPath(utf8Path(v.path));
    if (!v.over()) err = src.open(path);
  } catch (const std::system_error&) {  // not a valid name
  }
  if (v.over()) return;
  if (err != LoadError::None) {
    v.error.store(code(err), std::memory_order_release);
    return;
  }
  const bool stereo = src.channels > 1, convert = src.rate != rate;
  const double ratio = static_cast<double>(rate) / src.rate;
  size_t size = kRingFrames;
  if (src.frames > 0)
    while (size > size_t{1} << 14 && static_cast<double>(size / 2) >= static_cast<double>(src.frames) * ratio + 1) size /= 2;
  v.ring.assign(size * 2, 0.f);
  v.frames.store(size, std::memory_order_release);

  std::unique_ptr<r8b::CDSPResampler24> rs[2];
  if (convert)
    for (int c = 0; c < (stereo ? 2 : 1); ++c)
      rs[c] = std::make_unique<r8b::CDSPResampler24>(src.rate, rate, kChunk);

  uint64_t w = 0;
  // Waits for room; false once the voice is over.
  const auto put = [&](const auto* l, const auto* r, int64_t n) {
    for (int64_t i = 0; i < n;) {
      if (v.over()) return false;
      const uint64_t room = size - (w - v.r.load(std::memory_order_acquire));
      if (room == 0) {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
        continue;
      }
      const int64_t m = std::min(n - i, static_cast<int64_t>(room));
      for (int64_t k = 0; k < m; ++k) {
        const size_t at = static_cast<size_t>((w + static_cast<uint64_t>(k)) & (size - 1)) * 2;
        v.ring[at] = static_cast<float>(l[i + k]);
        v.ring[at + 1] = static_cast<float>(r[i + k]);
      }
      w += static_cast<uint64_t>(m);
      v.w.store(w, std::memory_order_release);
      i += m;
    }
    return !v.over();
  };

  std::vector<float> in(static_cast<size_t>(kChunk) * src.channels);
  std::vector<double> ch[2] = {std::vector<double>(kChunk), std::vector<double>(kChunk)};
  int64_t total = 0, made = 0;
  bool end = false;
  while (!end || (convert && made < std::llround(static_cast<double>(total) * ratio))) {
    int64_t got = 0;
    if (const int ms = decodeDelayMs.load(); ms > 0) std::this_thread::sleep_for(std::chrono::milliseconds(ms));
    if (!end) {
      got = src.read(in.data(), kChunk);
      total += got;
      end = got < kChunk;
      if (total == 0) {
        v.error.store(-4, std::memory_order_release);
        return;
      }
    }
    for (int64_t i = 0; i < kChunk; ++i) {  // zeros past the end flush the resampler
      const float* f = in.data() + static_cast<size_t>(i) * src.channels;
      ch[0][static_cast<size_t>(i)] = i < got ? f[0] : 0.0;
      ch[1][static_cast<size_t>(i)] = i < got ? f[stereo ? 1 : 0] : 0.0;
    }
    double* l = ch[0].data();
    double* r = ch[1].data();
    int64_t n = got;
    if (convert) {
      n = rs[0]->process(ch[0].data(), kChunk, l);
      if (stereo) rs[1]->process(ch[1].data(), kChunk, r);
      else r = l;
      if (end) n = std::min<int64_t>(n, std::llround(static_cast<double>(total) * ratio) - made);
      n = std::max<int64_t>(n, 0);
    }
    made += n;
    if (!put(l, r, n)) return;
  }
}

void FilePreview::render(float* out, int n, float masterLevel) {
  const int pre = rate_ / 20;
  const float inc = 1.f / static_cast<float>(fade_);
  for (Voice*& slot : slots_) {
    if (!slot) slot = next_.exchange(nullptr, std::memory_order_acq_rel);
    if (!slot) continue;
    Voice& v = *slot;
    const bool stop = v.stop.load(std::memory_order_acquire);
    const bool eof = v.eof.load(std::memory_order_acquire);  // before w: then w is final
    const uint64_t r = v.r.load(std::memory_order_relaxed);
    const auto have = static_cast<int64_t>(v.w.load(std::memory_order_acquire) - r);
    bool over = false;
    if (!v.started) {
      if (stop || (eof && have == 0)) over = true;
      else if (eof || have >= std::max(pre, n + fade_)) v.started = true;
    }
    if (v.started && !over) {
      // Too little left for this block and a fade: fade out, wait for more.
      const int64_t room = static_cast<int64_t>(v.frames.load(std::memory_order_acquire));
      if (!eof && have < n + fade_) {
        if (!v.starved) v.rebuffer = std::min(std::max<int64_t>(rate_ / 2, v.rebuffer * 2), room / 2);
        v.starved = true;
      } else if (eof || have >= std::max<int64_t>(v.rebuffer, n + fade_)) {
        v.starved = false;
      }
      const float target = stop || v.starved ? 0.f : 1.f;
      const float level = v.gain.load(std::memory_order_acquire) * masterLevel;
      if (v.level < 0.f) v.level = level;
      const float dl = (level - v.level) / static_cast<float>(n);
      const size_t mask = static_cast<size_t>(room) - 1;
      const int m = static_cast<int>(std::min<int64_t>(n, have));
      int used = 0;
      for (; used < m; ++used) {
        if (v.env < target) v.env = std::min(target, v.env + inc);
        else if (v.env > target) v.env = std::max(target, v.env - inc);
        if (v.env == 0.f) break;
        const size_t at = static_cast<size_t>((r + static_cast<uint64_t>(used)) & mask) * 2;
        const float g = v.env * (v.level + dl * static_cast<float>(used + 1));
        out[used * 2] += v.ring[at] * g;
        out[used * 2 + 1] += v.ring[at + 1] * g;
      }
      v.level = level;
      v.r.store(r + static_cast<uint64_t>(used), std::memory_order_release);
      over = (stop && v.env == 0.f) || (eof && used == have) || (stop && have == 0);
    }
    if (over) {
      slot = nullptr;
      v.done.store(true, std::memory_order_release);
    }
  }
}

void FilePreview::dropStopped() {
  for (Voice*& slot : slots_) {
    if (!slot || !slot->stop.load(std::memory_order_acquire)) continue;
    slot->done.store(true, std::memory_order_release);
    slot = nullptr;
  }
}

void FilePreview::drop() {
  for (Voice*& slot : slots_) {
    if (slot) slot->done.store(true, std::memory_order_release);
    slot = nullptr;
  }
  if (Voice* v = next_.exchange(nullptr, std::memory_order_acq_rel)) v->done.store(true, std::memory_order_release);
}

int fileOverview(const std::string& pathUtf8, float* out, int bins, int* rate, int* channels, int64_t* frames,
                 const int32_t* cancel) {
  if (pathUtf8.empty() || !out || bins <= 0 || bins > 1 << 16) return -1;
  const auto cancelled = [&] { return cancel && *static_cast<const volatile int32_t*>(cancel) != 0; };
  std::filesystem::path path;
  try {
    path = osPath(utf8Path(pathUtf8));
  } catch (const std::system_error&) {
    return -2;
  }
  if (cancelled()) return -5;
  Source src;
  LoadError err = src.open(path);
  if (err != LoadError::None) return code(err);
  std::vector<float> buf(static_cast<size_t>(kChunk) * src.channels);
  int64_t total = src.frames;
  if (total <= 0) {  // MP3 (or a FLAC that does not say): count first
    total = 0;
    for (int64_t got = kChunk; got == kChunk; total += got) {
      if (cancelled()) return -5;
      got = src.read(buf.data(), kChunk);
    }
    err = src.open(path);
    if (err != LoadError::None) return code(err);
  }
  if (total <= 0) return -4;
  if (rate) *rate = src.rate;
  if (channels) *channels = static_cast<int>(src.channels);
  if (frames) *frames = total;
  std::fill_n(out, static_cast<size_t>(bins) * 2, 0.f);
  constexpr int64_t kMaxRead = int64_t{1} << 22;
  const bool sparse = src.seekable() && total > kMaxRead;
  int64_t at = 0;
  for (int b = 0; b < bins; ++b) {
    const int64_t from = total * b / bins;
    const int64_t to = std::max(from + 1, total * (b + 1) / bins);
    if (to <= at) {  // narrower than a frame: the frame under it
      out[2 * b] = out[2 * b - 2];
      out[2 * b + 1] = out[2 * b - 1];
      continue;
    }
    if (sparse) {
      if (!src.seek(from)) break;
      at = from;
    }
    const int64_t end = sparse ? std::min(to, from + std::max<int64_t>(1, kMaxRead / bins)) : to;
    float lo = std::numeric_limits<float>::max(), hi = std::numeric_limits<float>::lowest();
    while (at < end) {
      if (cancelled()) return -5;
      const int64_t got = src.read(buf.data(), std::min<int64_t>(kChunk, end - at));
      if (got <= 0) {  // cut short: the rest stays silent
        if (lo <= hi) {
          out[2 * b] = lo;
          out[2 * b + 1] = hi;
        }
        return bins;
      }
      for (size_t i = 0; i < static_cast<size_t>(got); ++i)
        for (unsigned c = 0; c < std::min(src.channels, 2u); ++c) {
          lo = std::min(lo, buf[i * src.channels + c]);
          hi = std::max(hi, buf[i * src.channels + c]);
        }
      at += got;
    }
    out[2 * b] = lo;
    out[2 * b + 1] = hi;
  }
  return bins;
}

}  // namespace musian

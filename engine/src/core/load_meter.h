#pragma once

#include <array>
#include <atomic>
#include <cstdint>

namespace musian {

// How much of the time of a block rendering it takes: for the whole engine
// always (two clock reads per device block), and per channel, insert and
// effect while someone asks for the detail. Loads are fractions of the block
// time (1 = all of it), averaged over windows of half a second of sound.
class LoadMeter {
 public:
  using Clock = int64_t (*)();  // monotonic ns
  static constexpr int kInserts = 65;  // Mixer::kInserts
  static int64_t steadyNow();
  explicit LoadMeter(int sampleRate);

  // Control thread.
  void setClockForTest(Clock c) { clock_ = c; }  // before the first render
  int64_t now() const { return clock_(); }
  void setDetail(bool on) { detail_.store(on, std::memory_order_release); }
  struct Cpu {
    float average = 0.f, peak = 0.f;  // peak: the worst block of the last two windows
    int64_t late = 0;                 // blocks that took longer than they last, ever
  };
  Cpu cpu() const;  // average and peak 0 at rest
  // The detail is on and blocks are being rendered.
  bool detailed() const { return detail_.load(std::memory_order_acquire) && running(); }
  // A block was rendered in the last quarter of a second (exports do not count).
  bool running() const {
    const int64_t at = lastEnd_.load(std::memory_order_acquire);
    return at != kNever && now() - at < kRestNs;
  }
  float channel(int id) const;  // 0 = none
  float insert(int i) const { return insertOut_[static_cast<size_t>(i)].load(std::memory_order_relaxed); }

  // Renderer, around each device block. begin(): true when the detail starts
  // or ends here; end(): ns of sound in the window it closes, else 0.
  bool begin();
  double end(int frames);
  void pause() { on_ = false; }  // an export: not measured, begin() starts over
  LoadMeter* detail() { return on_ ? this : nullptr; }  // null = do not measure
  void addChannel(int id, int64_t ns);
  void addInsert(int i, int64_t ns) { insertNs_[static_cast<size_t>(i)] += ns; }

 private:
  static constexpr int64_t kRestNs = 250'000'000;
  static constexpr int kChannels = 512;  // more than that are not listed
  void publish(double windowNs);  // 0 = clear

  static constexpr int64_t kNever = INT64_MIN;
  Clock clock_ = steadyNow;
  double nsPerFrame_;
  int64_t windowFrames_;
  std::atomic<bool> detail_{false};
  // Renderer.
  bool on_ = false;
  int64_t start_ = 0, frames_ = 0, busy_ = 0;
  float peak_ = 0.f, lastPeak_ = 0.f;
  struct ChannelNs {
    int id = 0;
    int64_t ns = 0;
  };
  std::array<ChannelNs, kChannels> channelNs_{};
  int nChannels_ = 0, lastChannel_ = 0;
  std::array<int64_t, kInserts> insertNs_{};
  // Published.
  std::atomic<float> average_{0.f}, peakOut_{0.f};
  std::atomic<int64_t> late_{0}, lastEnd_{kNever};
  std::array<std::atomic<uint64_t>, kChannels> channelOut_{};  // id << 32 | load
  std::atomic<int> nChannelsOut_{0};
  std::array<std::atomic<float>, kInserts> insertOut_{};
};

// Times its scope for a channel; `m` null = nothing.
class ChannelTimer {
 public:
  ChannelTimer(LoadMeter* m, int id) : m_(m), id_(id), t0_(m ? m->now() : 0) {}
  ~ChannelTimer() {
    if (m_) m_->addChannel(id_, m_->now() - t0_);
  }
  ChannelTimer(const ChannelTimer&) = delete;
  ChannelTimer& operator=(const ChannelTimer&) = delete;

 private:
  LoadMeter* m_;
  int id_;
  int64_t t0_;
};

}  // namespace musian

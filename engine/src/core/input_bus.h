#pragma once

#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "platform/wasapi_capture.h"

namespace r8b {
class CDSPResampler24;
}

namespace musian {

// Lock-free SPSC ring of floats, preallocated (capacity = power of two).
// The producer stages floats with put() and makes them visible together with
// publish(); the consumer reads with get() what available() reports.
class FloatRing {
 public:
  explicit FloatRing(size_t capacityPow2);
  // Producer.
  size_t freeSpace() const {
    return mask_ - (staged_ - tail_.load(std::memory_order_acquire));
  }
  void put(float v) { buf_[staged_++ & mask_] = v; }
  void publish() { head_.store(staged_, std::memory_order_release); }
  // Consumer.
  size_t available() const { return head_.load(std::memory_order_acquire) - tail_.load(std::memory_order_relaxed); }
  float get() {
    const size_t t = tail_.load(std::memory_order_relaxed);
    const float v = buf_[t & mask_];
    tail_.store(t + 1, std::memory_order_release);
    return v;
  }
  size_t capacityBytes() const { return buf_.size() * sizeof(float); }

 private:
  std::vector<float> buf_;
  size_t mask_;
  size_t staged_ = 0;  // producer-local
  alignas(64) std::atomic<size_t> head_{0};
  alignas(64) std::atomic<size_t> tail_{0};
};

// Audio inputs: capture streams (one per device, shared by the inserts that
// use it) and per-insert routing, arm and monitor state. Control methods run
// on the engine's control thread (one at a time); `quiesce` must return only
// once no render that could have seen the previous routing is in flight.
// Capture threads resample to the engine rate and push stereo frames into a
// per-stream ring; the audio thread pulls one block per stream.
class InputBus {
 public:
  static constexpr int kInserts = 33;
  static constexpr int kStreams = 4;
  static constexpr size_t kRingFrames = size_t{1} << 17;  // ~2.7 s at 48 kHz
  using Quiesce = std::function<void()>;

  InputBus(int engineRate, int maxBlock);
  ~InputBus();  // closes every stream (no callbacks after)
  InputBus(const InputBus&) = delete;
  InputBus& operator=(const InputBus&) = delete;

  // Control thread.
  void setBackend(std::unique_ptr<CaptureBackend> b, const Quiesce& q);
  std::vector<InputDeviceInfo> devices();
  // 0 ok; -1 bad insert (incl. Master) or mode; -2 device missing; -3 access denied; -4 failed.
  int setInput(int insert, const std::string* id, int mode, const Quiesce& q);
  int setArmed(int insert, bool on);
  int setMonitor(int insert, bool on);
  bool hasInput(int insert) const { return valid(insert) && route_[insert].load(std::memory_order_acquire) >= 0; }
  int recordChannels(int insert) const;  // 1 | 2 (0 none)
  int latencyFrames(int insert) const;   // source input latency at the engine rate (0 none)

  // Any thread.
  bool armed(int i) const { return valid(i) && armed_[i].load(std::memory_order_acquire); }
  bool monitor(int i) const { return valid(i) && monitor_[i].load(std::memory_order_acquire); }
  int64_t drops() const { return drops_.load(std::memory_order_acquire); }
  void resetDrops() { drops_.store(0, std::memory_order_release); }

  // Audio thread.
  void setCountDrops(bool on) { countDrops_.store(on, std::memory_order_release); }
  size_t available(int insert) const;  // frames waiting in the insert's stream ring
  void pull(int n);                    // one block per active stream (zero-padded on underrun)
  bool signal(int insert, const float** L, const float** R) const;  // after pull()
  bool failed(int insert) const;  // stream lost (unplugged)

 private:
  struct RsDelete {
    void operator()(r8b::CDSPResampler24* p) const;  // defined where the type is complete
  };
  struct Stream {
    Stream() : ring(kRingFrames * 2) {}
    std::unique_ptr<CaptureSource> src;  // control-owned
    std::string id;
    int refs = 0;
    int channels = 0, latency = 0;  // engine-rate latency
    std::atomic<bool> active{false};
    FloatRing ring;
    std::vector<float> L, R;  // audio thread: last pulled block
    // Capture thread.
    std::unique_ptr<r8b::CDSPResampler24, RsDelete> rs[2];
    int rsRate = 0;
    std::vector<double> in[2];
    std::vector<float> out[2];
  };
  static bool valid(int i) { return i >= 1 && i < kInserts; }
  void onCapture(Stream& s, const float* data, int frames, int ch, int rate);  // capture thread
  void release(int stream, const Quiesce& q);  // control: drop one reference

  int rate_, maxBlock_;
  std::unique_ptr<CaptureBackend> backend_;
  std::array<Stream, kStreams> streams_;
  std::array<std::atomic<int>, kInserts> route_{};  // stream index or -1
  std::array<std::atomic<int>, kInserts> mode_{};
  std::array<std::atomic<bool>, kInserts> armed_{}, monitor_{};
  std::vector<float> scratch_;  // audio thread: interleaved pull
  std::atomic<bool> countDrops_{false};
  std::atomic<int64_t> drops_{0};
};

}  // namespace musian

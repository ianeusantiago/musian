#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>

namespace musian {

// Lock-free ring of stereo frames: one writer (the renderer), any readers.
// The writer never waits; a reader that falls behind skips to what is left.
// Positions count frames written since the tap was made.
class ScopeTap {
 public:
  // Keeps at least 2 s for a reader, plus room for the writer to go on.
  explicit ScopeTap(int sampleRate);

  // Renderer, before each write: `clock` counts every frame it renders. One
  // that does not follow the last write is a splice: what comes next never
  // followed what is there (the effect was bypassed, an export ran).
  void at(int64_t clock, int n) {
    if (clock != clock_.load(std::memory_order_relaxed)) {
      const uint64_t count = (splice_.load(std::memory_order_relaxed) + 1) & 0xffff;
      splice_.store(static_cast<uint64_t>(head_.load(std::memory_order_relaxed)) << 16 | count,
                    std::memory_order_release);
    }
    clock_.store(clock + n, std::memory_order_relaxed);
  }

  // Renderer: no allocation or lock. n <= Mixer::kMaxBlock.
  void write(const float* l, const float* r, int n) {
    put(n, [&](int f) { return pack(l[f], r[f]); });
  }
  void writeInterleaved(const float* lr, int n) {
    put(n, [&](int f) { return pack(lr[f * 2], lr[f * 2 + 1]); });
  }
  void writeSilence(int n) {
    put(n, [](int) { return uint64_t{0}; });
  }

  // Any thread. Up to `frames` interleaved frames from *pos on; *pos becomes
  // the one after the last returned. *pos < 0 (or past the end: from another
  // tap) = the newest `frames`. Frames already overwritten are skipped:
  // *pos - (returned) is where the block starts. Returns the frames read.
  int read(int64_t* pos, float* lr, int frames) const;
  int64_t head() const { return head_.load(std::memory_order_acquire); }
  // Tests: runs in read() between the copy and the check for a lap.
  std::function<void()> afterCopyForTest;
  // Renderer clock after the last write.
  int64_t clock() const { return clock_.load(std::memory_order_relaxed); }

  // Any thread: the head, the last splice up to it (the frame after it) and
  // how many there were, as of one moment. The count wraps at 65536.
  struct State {
    int64_t head, splice;
    uint16_t splices;
  };
  State state() const;
  // Tests: runs in state() after the head was read.
  std::function<void()> afterHeadForTest;

 private:
  static uint64_t pack(float l, float r);
  template <class F>
  void put(int n, F&& frame) {
    const int64_t h = head_.load(std::memory_order_relaxed);
    // Announced first: a reader that sees any new frame sees this too.
    claimed_.store(h + n, std::memory_order_relaxed);
    std::atomic_thread_fence(std::memory_order_release);
    for (int f = 0; f < n; ++f)
      buf_[static_cast<size_t>((h + f) & mask_)].store(frame(f), std::memory_order_relaxed);
    head_.store(h + n, std::memory_order_release);
  }

  int64_t cap_, mask_;
  std::unique_ptr<std::atomic<uint64_t>[]> buf_;  // both sides in one word: a frame never tears
  std::atomic<int64_t> claimed_{0}, head_{0};
  std::atomic<int64_t> clock_{0};
  std::atomic<uint64_t> splice_{0};  // frame << 16 | count
};

}  // namespace musian

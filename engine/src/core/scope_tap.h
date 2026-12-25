#pragma once

#include <atomic>
#include <cstdint>
#include <memory>

namespace musian {

// Lock-free ring of stereo frames: one writer (the renderer), any readers.
// The writer never waits; a reader that falls behind skips to what is left.
// Positions count frames written since the tap was made.
class ScopeTap {
 public:
  // Keeps at least 2 s for a reader, plus room for the writer to go on.
  explicit ScopeTap(int sampleRate);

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
};

}  // namespace musian

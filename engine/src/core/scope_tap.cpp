#include "core/scope_tap.h"

#include <algorithm>
#include <bit>
#include <cmath>

namespace musian {

namespace {
struct Frame {
  float l, r;
};
int64_t capacityFor(int sampleRate) {
  const int64_t want = std::max<int64_t>(16384, static_cast<int64_t>(sampleRate) * 5 / 2);
  return static_cast<int64_t>(std::bit_ceil(static_cast<uint64_t>(want)));
}
}  // namespace

ScopeTap::ScopeTap(int sampleRate)
    : cap_(capacityFor(sampleRate)),
      mask_(cap_ - 1),
      buf_(std::make_unique<std::atomic<uint64_t>[]>(static_cast<size_t>(cap_))) {}

uint64_t ScopeTap::pack(float l, float r) { return std::bit_cast<uint64_t>(Frame{l, r}); }

int ScopeTap::read(int64_t* pos, float* lr, int frames) const {
  if (!pos) return 0;
  const int64_t room = cap_ - cap_ / 8;  // the writer has the rest to go on meanwhile
  for (int attempt = 0; attempt < 8 && lr && frames > 0; ++attempt) {
    const int64_t end = head();
    int64_t from = *pos;
    if (from < 0 || from > end) from = end - frames;
    from = std::max({from, end - room, int64_t{0}});
    const int n = static_cast<int>(std::min<int64_t>(frames, end - from));
    for (int f = 0; f < n; ++f) {
      const Frame x = std::bit_cast<Frame>(buf_[static_cast<size_t>((from + f) & mask_)].load(std::memory_order_relaxed));
      lr[f * 2] = std::isfinite(x.l) ? x.l : 0.f;
      lr[f * 2 + 1] = std::isfinite(x.r) ? x.r : 0.f;
    }
    if (afterCopyForTest) afterCopyForTest();
    std::atomic_thread_fence(std::memory_order_acquire);
    if (claimed_.load(std::memory_order_relaxed) - cap_ <= from) {  // nothing was written over
      *pos = from + n;
      return n;
    }
  }
  if (*pos < 0) *pos = head();
  return 0;
}

ScopeTap::State ScopeTap::state() const {
  // Again only when one more splice came in between.
  for (uint64_t s = splice_.load(std::memory_order_acquire);;) {
    const int64_t h = head();
    if (afterHeadForTest) afterHeadForTest();
    const uint64_t now = splice_.load(std::memory_order_acquire);
    if (now == s) return {h, static_cast<int64_t>(s >> 16), static_cast<uint16_t>(s)};
    s = now;
  }
}

}  // namespace musian

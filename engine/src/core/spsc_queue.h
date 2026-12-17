#pragma once

#include <atomic>
#include <cstddef>

// gcc 15 reports a false -Wstringop-overflow on buf_[i] when push() is inlined
// into callers (it loses the i < N bound through the atomic load). The index is
// always masked with kMask, so the write is in bounds.
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wstringop-overflow"
#endif

namespace musian {

// Lock-free single-producer/single-consumer ring buffer. Never allocates or
// locks after construction. N must be a power of two; capacity is N - 1.
template <class T, size_t N>
class SpscQueue {
  static_assert(N >= 2 && (N & (N - 1)) == 0, "N must be a power of 2");

 public:
  // Producer thread only.
  bool push(const T& v) {
    const size_t head = head_.load(std::memory_order_relaxed);
    const size_t next = (head + 1) & kMask;
    if (next == tail_.load(std::memory_order_acquire)) return false;  // full
    buf_[head & kMask] = v;  // explicit mask lets gcc prove the bound
    head_.store(next, std::memory_order_release);
    return true;
  }

  // Consumer thread only.
  bool pop(T& out) {
    const size_t tail = tail_.load(std::memory_order_relaxed);
    if (tail == head_.load(std::memory_order_acquire)) return false;  // empty
    out = buf_[tail & kMask];
    tail_.store((tail + 1) & kMask, std::memory_order_release);
    return true;
  }

 private:
  static constexpr size_t kMask = N - 1;
  alignas(64) std::atomic<size_t> head_{0};
  alignas(64) std::atomic<size_t> tail_{0};
  alignas(64) T buf_[N]{};
};

}  // namespace musian

#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic pop
#endif

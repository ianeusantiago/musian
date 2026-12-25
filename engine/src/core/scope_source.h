#pragma once

#include <atomic>
#include <cstdint>
#include <memory>

#include "core/loudness.h"
#include "core/scope_tap.h"

namespace musian {

// A watched signal: the tap the renderer writes, and what its readers keep
// between calls (control thread).
struct ScopeSource {
  explicit ScopeSource(int sampleRate) : tap(sampleRate), loudness(sampleRate) {}
  ScopeTap tap;
  int watchers = 0;
  LoudnessMeter loudness;
  int64_t loudnessPos = 0;
  int64_t seenHead = 0, seenAt = 0;  // last time the signal was seen to go on

  // False once nothing new came for kRestNs: device stopped, an export runs,
  // or the effect is bypassed. Views then rest instead of holding a frame.
  static constexpr int64_t kRestNs = 250'000'000;
  bool live(int64_t nowNs) {
    if (const int64_t h = tap.head(); h != seenHead) {
      seenHead = h;
      seenAt = nowNs;
    }
    return seenHead > 0 && nowNs - seenAt < kRestNs;
  }
};

// Where a signal can be watched: null tap = not watched, costs nothing.
struct ScopePoint {
  std::unique_ptr<ScopeSource> source;   // control thread
  std::atomic<ScopeTap*> tap{nullptr};   // read by the renderer
};

}  // namespace musian

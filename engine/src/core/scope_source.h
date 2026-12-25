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
  int64_t loudnessPos = 0;  // measured so far
  uint16_t splices = 0;
};

// Where a signal can be watched: null tap = not watched, costs nothing.
struct ScopePoint {
  std::unique_ptr<ScopeSource> source;   // control thread
  std::atomic<ScopeTap*> tap{nullptr};   // read by the renderer
};

}  // namespace musian

#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

#include "core/sampler.h"

namespace musian {

// Step = 1/16 note.
inline double framesPerStep(double framesPerBeat) { return framesPerBeat / 4.0; }

// Loop length of the pattern in frames (>= 1).
int64_t patternFrames(const PatternSnapshot& snap, double framesPerBeat);

// Onset frame (pattern-relative) of step i: every second step (odd index) is
// delayed by swing * 0.5 * step length.
int64_t stepOnset(int step, double framesPerStep, float swing);

// Calls f(channelId, offset) for every enabled step whose onset lies in the
// pattern-relative range [t0, t0 + len); offset = onset - t0. Real-time safe.
template <class F>
void forEachOnset(const PatternSnapshot& snap, double framesPerBeat, int64_t t0, int len, F&& f) {
  if (len <= 0 || snap.channels.empty()) return;
  const double fps = framesPerStep(framesPerBeat);
  if (!(fps > 0.0)) return;
  const int length = std::clamp(snap.length, 1, Channel::kMaxSteps);
  const int64_t t1 = t0 + len;
  // Swing only delays, so step i can start in range only if i*fps < t1.
  const int lo = std::clamp(static_cast<int>(std::floor(static_cast<double>(t0) / fps)) - 1, 0, length);
  const int hi = std::clamp(static_cast<int>(std::ceil(static_cast<double>(t1) / fps)) + 1, 0, length);
  for (int i = lo; i < hi; ++i) {
    const int64_t on = stepOnset(i, fps, snap.swing);
    if (on < t0 || on >= t1) continue;
    for (const Channel& c : snap.channels)
      if (c.steps.size() > static_cast<size_t>(i) && c.steps[static_cast<size_t>(i)])
        f(c.id, static_cast<int>(on - t0));
  }
}

// Frames from pattern start to tick t (PPQ 96), floored like stepOnset.
inline int64_t tickOnset(int64_t tick, double framesPerBeat) {
  return static_cast<int64_t>(std::floor(static_cast<double>(tick) * framesPerBeat / Note::kPpq + 1e-9));
}

// Sample-rate ratio for a MIDI pitch relative to Note::kRootPitch.
inline double pitchRatio(int pitch) { return std::exp2((pitch - Note::kRootPitch) / 12.0); }

// Calls f(channelId, offset, pitch, velocity, lengthFrames) for every unmuted
// note starting inside the pattern whose onset lies in [t0, t0 + len). Swing
// does not apply to notes (FL swings steps only). Real-time safe.
template <class F>
void forEachNoteOnset(const PatternSnapshot& snap, double framesPerBeat, int64_t t0, int len, F&& f) {
  if (len <= 0 || !(framesPerBeat > 0.0)) return;
  const int64_t endTick = static_cast<int64_t>(std::clamp(snap.length, 1, Channel::kMaxSteps)) * 24;
  const int64_t t1 = t0 + len;
  for (const Channel& c : snap.channels)
    for (const Note& n : c.notes) {
      if (n.muted || n.start < 0 || n.start >= endTick) continue;
      const int64_t on = tickOnset(n.start, framesPerBeat);
      if (on < t0 || on >= t1) continue;
      const int64_t lenFrames =
          std::max<int64_t>(1, tickOnset(static_cast<int64_t>(n.start) + n.length, framesPerBeat) - on);
      f(c.id, static_cast<int>(on - t0), static_cast<int>(n.pitch), n.velocity, lenFrames);
    }
}

}  // namespace musian

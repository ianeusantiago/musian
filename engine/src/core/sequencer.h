#pragma once

#include <algorithm>
#include <type_traits>
#include <cmath>
#include <cstdint>

#include "core/sampler.h"
#include "core/timeline.h"

namespace musian {

// Step = 1/16 note.
inline double framesPerStep(double framesPerBeat) { return framesPerBeat / 4.0; }

// Loop length of the pattern in frames (>= 1).
int64_t patternFrames(const PatternSnapshot& snap, double framesPerBeat);
int64_t patternFrames(const Pattern& p, double framesPerBeat);

// Onset frame (pattern-relative) of step i: every second step (odd index) is
// delayed by swing * 0.5 * step length.
int64_t stepOnset(int step, double framesPerStep, float swing);

namespace detail {
inline int chanId(const Channel& c) { return c.id; }
inline int chanId(const PatternChannel& c) { return c.channel; }

// swingOf(channelId, patternSwing) -> the swing that channel's steps use.
struct PatternSwing {
  float operator()(int, float swing) const { return swing; }
};

template <class Chans, class F, class S = PatternSwing>
void forEachOnsetIn(const Chans& chans, int patLength, float swing, double framesPerBeat, int64_t t0,
                    int64_t len, F&& f, S&& swingOf = S{}) {
  if (len <= 0 || chans.empty()) return;
  const double fps = framesPerStep(framesPerBeat);
  if (!(fps > 0.0)) return;
  const int length = std::clamp(patLength, 1, Channel::kMaxSteps);
  const int64_t t1 = t0 + len;
  // Swing only delays, so step i can start in range only if i*fps < t1.
  const int lo = std::clamp(static_cast<int>(std::floor(static_cast<double>(t0) / fps)) - 1, 0, length);
  const int hi = std::clamp(static_cast<int>(std::ceil(static_cast<double>(t1) / fps)) + 1, 0, length);
  for (int i = lo; i < hi; ++i) {
    const int64_t base = stepOnset(i, fps, swing);
    for (const auto& c : chans) {
      if (c.steps.size() <= static_cast<size_t>(i) || !c.steps[static_cast<size_t>(i)]) continue;
      const float sw = swingOf(chanId(c), swing);  // channel swing only delays more (max)
      const int64_t on = sw == swing ? base : stepOnset(i, fps, sw);
      if (on < t0 || on >= t1) continue;
      f(chanId(c), static_cast<int>(on - t0));
    }
  }
}
}  // namespace detail

// Calls f(channelId, offset) for every enabled step whose onset lies in the
// pattern-relative range [t0, t0 + len); offset = onset - t0. Real-time safe.
template <class F>
void forEachOnset(const PatternSnapshot& snap, double framesPerBeat, int64_t t0, int len, F&& f) {
  detail::forEachOnsetIn(snap.channels, snap.length, snap.swing, framesPerBeat, t0, len, f);
}
// Same for one pattern of the set (pattern clips).
template <class F, class S = detail::PatternSwing>
void forEachOnset(const Pattern& p, float swing, double framesPerBeat, int64_t t0, int64_t len, F&& f,
                  S&& swingOf = S{}) {
  detail::forEachOnsetIn(p.channels, p.length, swing, framesPerBeat, t0, len, f, swingOf);
}

// Frames from pattern start to tick t (PPQ 96), floored like stepOnset.
inline int64_t tickOnset(int64_t tick, double framesPerBeat) {
  return static_cast<int64_t>(std::floor(static_cast<double>(tick) * framesPerBeat / Note::kPpq + 1e-9));
}

// Sample-rate ratio for a MIDI pitch relative to Note::kRootPitch.
inline double pitchRatio(int pitch) { return std::exp2((pitch - Note::kRootPitch) / 12.0); }

namespace detail {
template <class Chans, class F>
void forEachNoteOnsetIn(const Chans& chans, int patLength, double framesPerBeat, int64_t t0, int64_t len,
                        F&& f) {
  if (len <= 0 || !(framesPerBeat > 0.0)) return;
  const int64_t endTick = static_cast<int64_t>(std::clamp(patLength, 1, Channel::kMaxSteps)) * 24;
  const int64_t t1 = t0 + len;
  for (const auto& c : chans)
    for (const Note& n : c.notes) {
      if (n.muted || n.start < 0 || n.start >= endTick) continue;
      const int64_t on = tickOnset(n.start, framesPerBeat);
      if (on < t0 || on >= t1) continue;
      const int64_t lenFrames =
          std::max<int64_t>(1, tickOnset(static_cast<int64_t>(n.start) + n.length, framesPerBeat) - on);
      if constexpr (std::is_invocable_v<F&, int, int, int, float, int64_t, const Note*>)
        f(chanId(c), static_cast<int>(on - t0), static_cast<int>(n.pitch), n.velocity, lenFrames, &n);
      else
        f(chanId(c), static_cast<int>(on - t0), static_cast<int>(n.pitch), n.velocity, lenFrames);
    }
}
}  // namespace detail

// Calls f(channelId, offset, pitch, velocity, lengthFrames[, const Note*]) for every unmuted
// note starting inside the pattern whose onset lies in [t0, t0 + len). Swing
// does not apply to notes (FL swings steps only). Real-time safe.
template <class F>
void forEachNoteOnset(const PatternSnapshot& snap, double framesPerBeat, int64_t t0, int len, F&& f) {
  detail::forEachNoteOnsetIn(snap.channels, snap.length, framesPerBeat, t0, len, f);
}
template <class F>
void forEachNoteOnset(const Pattern& p, double framesPerBeat, int64_t t0, int64_t len, F&& f) {
  detail::forEachNoteOnsetIn(p.channels, p.length, framesPerBeat, t0, len, f);
}

// Calls f(channelId, timelineFrame, pitch, velocity, lengthFrames, isStep[,
// const Note* (null for steps)]) for
// every step/note of pattern clip `c` (start/offset/length in timeline frames;
// the pattern loops inside the clip) whose onset lies in [t0, t0 + len). Note
// lengths are cut at the clip end; steps get lengthFrames = min(1 step, frames
// to the clip end). Real-time safe.
template <class F, class S = detail::PatternSwing>
void forEachClipEvent(const Clip& c, const Pattern& p, float swing, double framesPerBeat, int64_t t0,
                      int64_t len, F&& f, S&& swingOf = S{}) {
  const int64_t clipEnd = c.start + c.length;
  const int64_t lo = std::max(t0, c.start);
  const int64_t hi = std::min(t0 + len, clipEnd);
  if (lo >= hi || c.offset < 0) return;
  const int64_t P = patternFrames(p, framesPerBeat);
  const int64_t stepLen = static_cast<int64_t>(framesPerStep(framesPerBeat));
  // Pattern-local time u = offset + (t - start), looping with period P.
  const int64_t u0 = c.offset + (lo - c.start);
  const int64_t u1 = u0 + (hi - lo);
  for (int64_t k = u0 / P; k * P < u1; ++k) {
    const int64_t a = std::max(u0, k * P);
    const int64_t b = std::min(u1, (k + 1) * P);
    const int64_t base = lo + (a - u0);  // timeline frame of local a
    const int64_t ca = a - k * P;        // cycle-relative
    constexpr bool kProps = std::is_invocable_v<F&, int, int64_t, int, float, int64_t, bool, const Note*>;
    forEachOnset(p, swing, framesPerBeat, ca, b - a, [&](int ch, int o) {
      const int64_t t = base + o;
      if constexpr (kProps)
        f(ch, t, static_cast<int>(Note::kRootPitch), 0.f, std::min(stepLen, clipEnd - t), true,
          static_cast<const Note*>(nullptr));
      else
        f(ch, t, static_cast<int>(Note::kRootPitch), 0.f, std::min(stepLen, clipEnd - t), true);
    }, swingOf);
    forEachNoteOnset(p, framesPerBeat, ca, b - a, [&](int ch, int o, int pitch, float vel, int64_t lf, const Note* np) {
      const int64_t t = base + o;
      (void)np;
      if constexpr (kProps)
        f(ch, t, pitch, vel, std::min(lf, clipEnd - t), false, np);
      else
        f(ch, t, pitch, vel, std::min(lf, clipEnd - t), false);
    });
  }
}

}  // namespace musian

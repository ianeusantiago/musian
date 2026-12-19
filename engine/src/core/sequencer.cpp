#include "core/sequencer.h"

namespace musian {

int64_t patternFrames(const PatternSnapshot& snap, double framesPerBeat) {
  Pattern p;
  p.length = snap.length;
  return patternFrames(p, framesPerBeat);
}

int64_t patternFrames(const Pattern& snap, double framesPerBeat) {
  const int length = std::clamp(snap.length, 1, Channel::kMaxSteps);
  const int64_t f = std::llround(length * framesPerStep(framesPerBeat));
  return std::max<int64_t>(1, f);
}

int64_t stepOnset(int step, double fps, float swing) {
  double t = step * fps;
  if (step % 2 == 1) t += static_cast<double>(std::clamp(swing, 0.0f, 1.0f)) * 0.5 * fps;
  return static_cast<int64_t>(std::floor(t + 1e-9));
}

}  // namespace musian

#pragma once

#include <cstdint>
#include <vector>

namespace musian {

// 4/4 click generator. Clicks are precomputed at construction; render() is
// stateless (derives the beat from the timeline frame) and real-time safe.
class Metronome {
 public:
  explicit Metronome(int sampleRate);
  // Adds the click signal for timeline frames [frame, frame+n) to outL/outR.
  void render(int64_t frame, int n, double framesPerBeat, float* outL, float* outR) const;

 private:
  std::vector<float> accent_;  // 1500 Hz, bar downbeat
  std::vector<float> normal_;  // 1000 Hz
};

}  // namespace musian

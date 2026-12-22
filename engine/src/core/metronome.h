#pragma once

#include <cstdint>
#include <vector>

#include "core/tempo_map.h"

namespace musian {

// Click generator. Clicks are precomputed at construction; render() is
// stateless (derives the beat from the timeline frame) and real-time safe.
class Metronome {
 public:
  explicit Metronome(int sampleRate);
  // Adds the click signal for timeline frames [frame, frame+n) to outL/outR.
  // The first beat of every `beatsPerBar` is accented.
  void render(int64_t frame, int n, double framesPerBeat, float* outL, float* outR, int beatsPerBar = 4) const;
  // Beats placed through the tempo map; the signature map sets the beat unit
  // (1/den) and accents each bar's first beat. Stateless, real-time safe.
  void render(int64_t frame, int n, const TempoMap& tempo, const TimeSigMap& sigs, float* outL,
              float* outR) const;

 private:
  std::vector<float> accent_;  // 1500 Hz, bar downbeat
  std::vector<float> normal_;  // 1000 Hz
};

}  // namespace musian

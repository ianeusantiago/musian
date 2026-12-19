#pragma once

#include "synth/oscillator.h"
#include "synth/synth_params.h"

namespace musian::synth {

// Free-running low-frequency oscillator; value() in -1..1.
struct Lfo {
  double phase = 0;  // 0..1

  void advance(double hz, int frames, int sampleRate) {
    phase += hz * frames / sampleRate;
    phase -= static_cast<double>(static_cast<long long>(phase));
  }
  float value(int shape) const {
    switch (shape) {
      case kLfoTriangle: return static_cast<float>(phase < 0.5 ? 4.0 * phase - 1.0 : 3.0 - 4.0 * phase);
      case kLfoSquare: return phase < 0.5 ? 1.f : -1.f;
      default: return sineAt(phase);
    }
  }
};

// LFO rate in Hz: free (lfoHz) or tempo-synced to framesPerBeat.
inline double lfoRateHz(bool tempo, float freeNorm, int syncIndex, double framesPerBeat, int sampleRate) {
  if (!tempo) return lfoHz(freeNorm);
  if (!(framesPerBeat > 0.0)) return 0.0;
  return sampleRate / (syncBeats(syncIndex) * framesPerBeat);
}

}  // namespace musian::synth

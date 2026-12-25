#pragma once

#include "core/scope_source.h"
#include "fx/effect.h"

namespace musian {

// Shows the signal at its point of the chain; the sound passes untouched, bit
// for bit (the mixer skips it: Effect::transparent()). The params only hold
// the panel's options, so they are saved like any effect's. Choices are
// index / (count - 1); switches are on at >= 0.5.
//   0 view: Onda, Espectro, Espectrograma, Estéreo, Níveis (0)
//   1 time on screen, 5 ms * 400^v = 5 ms..2 s (20 ms)
//   2 trigger on rising zero (on)
//   3 FFT size: 2048, 4096, 8192 (4096)
//   4 slope: 0, 3, 4.5 dB per octave (0)
//   5 peak hold (on)
//   6 bottom of the spectrum and spectrogram, -120..-60 dB (-90)
//   7 zoom of the wave and the stereo scope, 0..24 dB (0)
class VisualizerFx final : public Effect {
 public:
  VisualizerFx();
  int type() const override { return 17; }
  int paramCount() const override { return 8; }
  void onReset() override {}
  void process(float*, float*, int) override {}
  bool transparent() const override { return true; }
  ScopePoint* scopePoint() override { return &point_; }

 private:
  ScopePoint point_;
};

}  // namespace musian

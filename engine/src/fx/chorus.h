#pragma once

#include "fx/effect.h"
#include "fx/modulation.h"

namespace musian {

// Chorus, 1..4 modulated voices. Params: 0 rate 0.05..8 Hz (log), 1 depth
// 0..100 % (+-4 ms at 100 %), 2 delay 5..40 ms, 3 voices 1 + round(v*3),
// 4 stereo spread 0..100 % (right LFO up to 90 degrees ahead), 5 mix 0..100 %.
class ChorusFx final : public Effect {
 public:
  ChorusFx();
  int type() const override { return 11; }
  int paramCount() const override { return 6; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 protected:
  void onPrepare() override;

 private:
  static constexpr int kVoices = 4;
  int voices() const;
  fxmod::DelayLine buf_[2];
  fxmod::Lfo lfo_;
  Smooth rate_, depth_, delay_, spread_, mix_, gain_[kVoices];
};

}  // namespace musian

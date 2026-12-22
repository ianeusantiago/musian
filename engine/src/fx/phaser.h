#pragma once

#include "fx/effect.h"
#include "fx/modulation.h"

namespace musian {

// Phaser: first-order all-pass chain summed 50/50 with its input; N stages
// give N/2 notches. Params: 0 rate 0.05..8 Hz (log), 1 depth 0..100 % (+-2
// octaves), 2 centre 100..4000 Hz (log), 3 stages 2 + 2*round(v*5), 4 feedback
// 0..95 % (soft-limited in the loop), 5 stereo phase 0..180 degrees.
class PhaserFx final : public Effect {
 public:
  PhaserFx();
  int type() const override { return 13; }
  int paramCount() const override { return 6; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 private:
  static constexpr int kStages = 12;
  struct Channel {
    float s[kStages];  // all-pass states
    float out;         // last chain output (feedback)
  };
  int stageStep() const;  // 0..5
  Channel ch_[2]{};
  fxmod::Lfo lfo_;
  Smooth rate_, depth_, centre_, fb_, phase_, tap_[kStages / 2];
};

}  // namespace musian
